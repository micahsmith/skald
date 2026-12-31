use std::ffi::OsString;
use std::fmt::Display;
use std::io::{Read, Write};
use std::path::Path;
use std::process::Command;

use crate::Error;

/// Runs the Rust tests in `root`, and then, at the same time, the Bash tests against the Python
/// scripts and against the skald binary. Every part runs, even after an earlier part fails. The
/// error names each failed part.
pub fn test(root: &Path) -> Result<(), Error> {
    let mut failed = run_all(vec![step("cargo test", || {
        passes(cargo_command(root, &["test", "--workspace"]))
    })]);
    failed.extend(run_bash_suites(
        bash_tests(root),
        skald_bash_tests_build(root),
        skald_bash_tests(root),
    ));
    if failed.is_empty() {
        Ok(())
    } else {
        Err(Error::new(format!("failed: {}", failed.join(", "))))
    }
}

/// Checks the format, runs clippy, and then runs the `test` task in `root`. Stops at the first
/// step that fails, and the error names that step.
pub fn ci(root: &Path) -> Result<(), Error> {
    let fmt = ["fmt", "--all", "--check"];
    let clippy = [
        "clippy",
        "--workspace",
        "--all-targets",
        "--",
        "-D",
        "warnings",
    ];
    let steps = vec![
        step("cargo fmt", || passes(cargo_command(root, &fmt))),
        step("cargo clippy", || passes(cargo_command(root, &clippy))),
        step("test", || report(test(root))),
    ];
    match run_until_failure(steps) {
        None => Ok(()),
        Some(failed) => Err(Error::new(format!("failed: {failed}"))),
    }
}

/// Runs `build`, and then runs `python` and `skald` at the same time. A failed `build` skips
/// `skald`. The output of `skald` is printed after both end, so that the two outputs do not mix.
/// Returns the names of the suites that failed.
fn run_bash_suites(python: Command, build: Command, skald: Command) -> Vec<&'static str> {
    let built = passes(build);
    std::thread::scope(|scope| {
        // The thread drains the pipe while `python` runs, so a full pipe cannot stall `skald`.
        let skald = built.then(|| scope.spawn(|| captured(skald)));
        run_all(vec![
            step("bash tests", || passes(python)),
            step("bash tests against skald", || {
                skald.is_some_and(|thread| {
                    match thread.join().expect("the capture thread panicked") {
                        Ok((passed, output)) => {
                            std::io::stdout().write_all(&output).is_ok() && passed
                        }
                        Err(err) => fail(format!("cannot run the skald tests: {err}")),
                    }
                })
            }),
        ])
    })
}

/// Runs `command`, and returns whether it exits 0, with its stdout and stderr in the order written.
fn captured(mut command: Command) -> std::io::Result<(bool, Vec<u8>)> {
    let (mut reader, writer) = std::io::pipe()?;
    command.stdout(writer.try_clone()?).stderr(writer);
    let mut child = command.spawn()?;
    // `command` holds write ends of the pipe, and the read ends only after every write end closes.
    drop(command);
    let mut output = Vec::new();
    reader.read_to_end(&mut output)?;
    Ok((child.wait()?.success(), output))
}

// This call and `bash_tests_pass_against_skald` in crates/skald/tests/bash.rs MUST differ only in
// SKALD_BIN. Put shared setup in scripts/test.sh.
fn bash_tests(root: &Path) -> Command {
    let mut bash = Command::new("bash");
    bash.arg("scripts/test.sh")
        .current_dir(root)
        .env_remove("SKALD_BIN");
    bash
}

const SKALD_BASH_TESTS: [&str; 5] = ["test", "--package", "skald", "--test", "bash"];

fn skald_bash_tests_build(root: &Path) -> Command {
    let mut cargo = cargo_command(root, &SKALD_BASH_TESTS);
    cargo.arg("--no-run");
    cargo
}

fn skald_bash_tests(root: &Path) -> Command {
    let mut cargo = cargo_command(root, &SKALD_BASH_TESTS);
    cargo.args(["--", "--include-ignored", "--nocapture"]);
    cargo
}

/// Returns a command that runs the cargo named by `CARGO`, or `cargo` when `CARGO` is unset.
fn cargo_command(root: &Path, args: &[&str]) -> Command {
    let cargo = std::env::var_os("CARGO").unwrap_or_else(|| OsString::from("cargo"));
    let mut command = Command::new(cargo);
    command.args(args).current_dir(root);
    command
}

/// Runs `command` with inherited stdio, and returns true when it exits 0.
fn passes(mut command: Command) -> bool {
    match command.status() {
        Ok(status) => status.success(),
        Err(err) => fail(format!(
            "cannot start {}: {err}",
            command.get_program().display()
        )),
    }
}

/// Prints the error of a failed step to stderr, and returns true when `result` is `Ok`.
fn report(result: Result<(), Error>) -> bool {
    match result {
        Ok(()) => true,
        Err(err) => fail(err),
    }
}

/// Prints `err` to stderr with the `xtask:` prefix, and returns false.
fn fail(err: impl Display) -> bool {
    eprintln!("xtask: {err}");
    false
}

/// A named part of a task. `run` returns true when the part passes.
struct Step<'a> {
    name: &'static str,
    run: Box<dyn FnOnce() -> bool + 'a>,
}

fn step<'a>(name: &'static str, run: impl FnOnce() -> bool + 'a) -> Step<'a> {
    Step {
        name,
        run: Box::new(run),
    }
}

/// Runs every step in order, and returns the names of the steps that failed.
fn run_all(steps: Vec<Step>) -> Vec<&'static str> {
    steps
        .into_iter()
        .filter_map(|step| (!(step.run)()).then_some(step.name))
        .collect()
}

/// Runs the steps in order until one fails, and returns the name of that step.
fn run_until_failure(steps: Vec<Step>) -> Option<&'static str> {
    steps
        .into_iter()
        .find_map(|step| (!(step.run)()).then_some(step.name))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn three_steps(last_ran: &Cell<bool>) -> Vec<Step<'_>> {
        vec![
            step("ok", || true),
            step("bad", || false),
            step("last", || {
                last_ran.set(true);
                true
            }),
        ]
    }

    #[test]
    fn skald_bash_tests_run_a_test_that_is_not_ignored() {
        let root = tempfile::tempdir().unwrap();
        let write = |path: &str, text: &str| {
            let path = root.path().join(path);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        };
        write(
            "Cargo.toml",
            "[package]\nname = \"skald\"\nedition = \"2024\"\n[workspace]\n",
        );
        write("src/lib.rs", "");
        write("tests/bash.rs", "#[test]\nfn fails() {\n    panic!();\n}\n");

        let mut command = skald_bash_tests(root.path());
        command.env("CARGO_TARGET_DIR", root.path().join("target"));

        let output = command.output().unwrap();

        let stdout = String::from_utf8_lossy(&output.stdout);
        assert!(stdout.contains("test fails ... FAILED"), "{stdout}");
        assert!(!output.status.success());
    }

    fn bash_in(dir: &Path, script: &str) -> Command {
        let mut bash = Command::new("bash");
        bash.args(["-c", script]).current_dir(dir);
        bash
    }

    #[test]
    fn bash_suites_run_at_the_same_time() {
        let dir = tempfile::tempdir().unwrap();
        // Each script passes only if the other one starts while it is still running.
        let meet = |own: &str, other: &str| {
            let script = format!(
                "touch {own}; for _ in {{1..100}}; do [ -e {other} ] && exit; sleep 0.1; done; exit 1"
            );
            bash_in(dir.path(), &script)
        };

        let failed = run_bash_suites(
            meet("python", "skald"),
            bash_in(dir.path(), "true"),
            meet("skald", "python"),
        );

        assert_eq!(failed, Vec::<&str>::new());
    }

    #[test]
    fn python_suite_runs_when_the_skald_build_fails() {
        let dir = tempfile::tempdir().unwrap();

        let failed = run_bash_suites(
            bash_in(dir.path(), "touch python"),
            bash_in(dir.path(), "false"),
            bash_in(dir.path(), "touch skald"),
        );

        assert_eq!(failed, vec!["bash tests against skald"]);
        assert!(dir.path().join("python").exists());
        assert!(!dir.path().join("skald").exists());
    }

    #[test]
    fn run_all_continues_after_a_failure() {
        let last_ran = Cell::new(false);
        assert_eq!(run_all(three_steps(&last_ran)), vec!["bad"]);
        assert!(last_ran.get());
    }

    #[test]
    fn run_until_failure_stops_at_the_first_failure() {
        let last_ran = Cell::new(false);
        assert_eq!(run_until_failure(three_steps(&last_ran)), Some("bad"));
        assert!(!last_ran.get());
    }
}
