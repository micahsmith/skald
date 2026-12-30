use std::ffi::OsString;
use std::fmt::Display;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::Error;

/// Runs the Rust tests in `root`, and then the Bash tests against the Python scripts and against the
/// skald binary. Every part runs, even after an earlier part
/// fails. The error names each failed part.
pub fn test(root: &Path) -> Result<(), Error> {
    let steps = vec![
        step("cargo test", || {
            passes(cargo_command(root, &["test", "--workspace"]))
        }),
        step("bash tests", || passes(bash_tests(root))),
        step("bash tests against skald", || {
            let built = passes(cargo_command(root, &["build", "--package", "skald"]));
            let mut bash = bash_tests(root);
            bash.env("SKALD_BIN", skald_binary(root));
            built && passes(bash)
        }),
    ];
    let failed = run_all(steps);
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

fn bash_tests(root: &Path) -> Command {
    let mut bash = Command::new("bash");
    bash.arg("scripts/test.sh")
        .current_dir(root)
        .env_remove("SKALD_BIN");
    bash
}

/// Returns the path where `cargo build` in `root` puts the debug build of skald.
fn skald_binary(root: &Path) -> PathBuf {
    let target = std::env::var_os("CARGO_TARGET_DIR").unwrap_or_else(|| OsString::from("target"));
    let name = format!("skald{}", std::env::consts::EXE_SUFFIX);
    root.join(target).join("debug").join(name)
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
