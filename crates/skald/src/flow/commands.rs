//! The commands that both flows share.

use std::io::Read;

use super::log::{BATCH_HEADING, detail_pair, detail_pairs};
use super::review_files::child_cost;
use super::steps::{current, verify};
use super::{
    Flow, Found, Halt, Log, Row, Skill, Step, StepKind, Stop, Walk, fail, git, git_or_fail,
    is_safe_word, refused, skill_name, unsafe_word_message,
};
use crate::output::{Exit, Output};
use crate::paths;
use crate::text::{ascii, decode};

/// Appends the row of the stop, sets the Status line, and writes the log. Returns the row's index.
pub fn record_stop<F: Flow>(run: &mut F, stop: &Stop, attempt: usize) -> Walk<usize> {
    let detail = [
        format!("REASON: {}", stop.reason),
        format!("DETAIL: {}", stop.detail),
        format!(
            "NEXT: {}. Then run {}.",
            stop.what_next,
            run.resume_command()
        ),
        format!("CAUSE: {}", stop.cause),
    ];
    let log = &mut run.core_mut().log;
    log.rows
        .push(Row::new(&stop.step, attempt, "stop").with_detail(detail.join("\n")));
    log.set_header("Status", format!("stopped at `{}`", stop.step));
    log.write()?;
    Ok(log.rows.len() - 1)
}

pub fn print_stop(row: &Row, output: &mut Output) {
    output.print("STEP=stopped");
    for key in ["REASON", "DETAIL", "NEXT"] {
        output.print(format!("{key}={}", row.value(key)));
    }
}

fn next<F: Flow>(log_path: &str, output: &mut Output) -> Walk<i32> {
    let mut run = F::open(log_path)?;
    if run.core().complete() {
        output.print("STEP=done");
        return Ok(0);
    }
    if let Some(stop) = run.core().stop_index().filter(|_| run.core().stopped()) {
        print_stop(&run.core().log.rows[stop], output);
        return Ok(0);
    }
    let count = run.core().log.rows.len();
    let step = match current(&mut run, true)? {
        Some(Found::Stop(stop)) => {
            let attempt = run.core().tries(&stop.step).len().max(1);
            let row = record_stop(&mut run, &stop, attempt)?;
            print_stop(&run.core().log.rows[row], output);
            return Ok(0);
        }
        None => {
            run.finish()?;
            let batch = run.final_batch()?;
            let log = &mut run.core_mut().log;
            log.batch = batch;
            log.set_header("Status", "complete");
            log.write()?;
            output.print("STEP=done");
            return Ok(0);
        }
        Some(Found::Step(step)) => step,
    };
    if run.core().log.rows.len() > count {
        run.core().log.write()?;
    }
    let spec = run.spec().unwrap_or_else(|| "none".to_string());
    let subset = run.core().ok_value("test-commands", "SUBSET");
    output.print(format!("STEP={}", step.ident));
    output.print(format!("KIND={}", step.kind.as_str()));
    output.print(format!("ATTEMPT={}", step.attempt));
    output.print(format!("WORK_DIR={}", run.work_dir()));
    output.print(format!("WORKTREE={}", run.tree()));
    output.print(format!("SPEC={spec}"));
    output.print(format!("SUBSET={subset}"));
    for (key, value) in &step.keys {
        output.print(format!("{key}={value}"));
    }
    Ok(0)
}

/// Returns the current step when it is `ident`.
fn check_step<F: Flow>(run: &mut F, ident: &str) -> Walk<Step> {
    if run.core().complete() {
        return refused("the run is complete");
    }
    if let Some(stop) = run.core().stop_index().filter(|_| run.core().stopped()) {
        return refused(format!(
            "the run is stopped at {}. Run {} first",
            run.core().log.rows[stop].step,
            run.resume_command()
        ));
    }
    match current(run, false)? {
        None => refused("no step is left. Run next"),
        Some(Found::Stop(stop)) => refused(format!(
            "the run stops at {}. Run next to record the stop",
            stop.step
        )),
        Some(Found::Step(step)) if step.ident != ident => {
            refused(format!("the current step is {}", step.ident))
        }
        Some(Found::Step(step)) if step.perform.is_some() => {
            refused(format!("next does {ident} itself. Run next"))
        }
        Some(Found::Step(step)) => Ok(step),
    }
}

/// Returns the skill names that the SKILL lines of `detail` give, in the order of `Skill::ALL`.
fn probed_skills(detail: &str) -> [Option<String>; Skill::ALL.len()] {
    let pairs = detail_pairs(detail).into_iter();
    let values: Vec<String> = pairs
        .filter(|(key, _)| *key == "SKILL")
        .map(|(_, value)| value.to_string())
        .collect();
    Skill::ALL.map(|skill| skill_name(&values, skill.name()))
}

/// Returns the current step when `record` takes the result.
fn check_record<F: Flow>(run: &mut F, ident: &str, result: &str, detail: &str) -> Walk<Step> {
    let step = check_step(run, ident)?;
    if step.kind == StepKind::Commit {
        return refused(format!(
            "a commit step takes no result. Run {} commit",
            F::COMMAND
        ));
    }
    let results = step.kind.results();
    let Some((_, wanted)) = results.iter().find(|(name, _)| *name == result) else {
        let names: Vec<&str> = results.iter().map(|(name, _)| *name).collect();
        return refused(format!(
            "a {} step takes {}",
            step.kind.as_str(),
            names.join(" or ")
        ));
    };
    let pairs = detail_pairs(detail);
    let mut missing: Vec<String> = wanted
        .iter()
        .filter(|key| !pairs.iter().any(|(name, _)| name == *key))
        .map(|key| format!("a {key} line"))
        .collect();
    let probed = step.kind == StepKind::Probe && result == "ok";
    let names = probed_skills(detail);
    if probed {
        let unnamed = Skill::ALL
            .iter()
            .zip(&names)
            .filter(|(_, name)| name.is_none());
        missing.extend(unnamed.map(|(skill, _)| format!("a SKILL line for {}", skill.name())));
    }
    if !missing.is_empty() {
        return refused(format!("the details lack {}", missing.join(", ")));
    }
    if probed && let Some(name) = names.iter().flatten().find(|name| !is_safe_word(name)) {
        let shown: String = ascii(name).chars().take(80).collect();
        let remedy = "Disable the plugin that provides this skill";
        return refused(unsafe_word_message("skill name", &shown, remedy));
    }
    Ok(step)
}

fn record<F: Flow>(log_path: &str, ident: &str, result: &str, output: &mut Output) -> Walk<i32> {
    let mut input = Vec::new();
    std::io::stdin()
        .read_to_end(&mut input)
        .map_err(|err| fail(format!("cannot read stdin: {}.", paths::reason(&err))))?;
    let input = decode(&input);
    let lines = input
        .split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line));
    let mut lines: Vec<String> = lines
        .filter(|line| detail_pair(line).is_some())
        .map(str::to_string)
        .collect();
    let detail = lines.join("\n");
    let mut run = F::open(log_path)?;
    let step = match check_record(&mut run, ident, result, &detail) {
        Err(Halt::Refused(cause)) => {
            output.print(format!(
                "record refuses {result} for {ident}, because {cause}."
            ));
            return Ok(1);
        }
        step => step?,
    };
    let mut recorded = result;
    if result == "done" {
        let added = verify(&run, &step)?;
        recorded = if added.is_some() { "ok" } else { "failed" };
        lines.extend(added.unwrap_or_default());
        if step.kind == StepKind::Child {
            // The next attempt of a child overwrites its log, so the row keeps the cost.
            lines.push(format!("COST: {}", child_cost(step.key("LOG"))));
        }
    }
    let row = Row::new(ident, step.attempt, recorded).with_detail(lines.join("\n"));
    let log = &mut run.core_mut().log;
    if ident == "probe" && result == "ok" {
        let names = probed_skills(&detail);
        let names: Vec<String> = names.iter().flatten().map(|n| format!("`{n}`")).collect();
        log.set_header("Skills", names.join(", "));
    }
    if ident == "test-commands" && result == "ok" {
        let (suite, subset) = (row.value("SUITE"), row.value("SUBSET"));
        log.set_header("Tests", format!("suite `{suite}`; subset `{subset}`"));
    }
    log.rows.push(row);
    log.write()?;
    output.print(format!("RESULT={recorded}"));
    Ok(0)
}

/// Returns the tree's HEAD when it descends from the last recorded commit and differs from it, as
/// after a commit that the user made.
fn head_is_newer<F: Flow>(run: &F) -> Walk<Option<String>> {
    let head = git_or_fail(run.tree(), &["rev-parse", "HEAD"])?;
    let last = format!("{}^{{commit}}", run.last_commit());
    let last = git_or_fail(run.tree(), &["rev-parse", &last])?;
    let descends = ["merge-base", "--is-ancestor", &last, &head];
    let newer = head != last && git(run.tree(), &descends)?.ok();
    Ok(newer.then_some(head))
}

fn commit<F: Flow>(log_path: &str, ident: &str, output: &mut Output) -> Walk<i32> {
    let mut run = F::open(log_path)?;
    let step = check_step(&mut run, ident).and_then(|step| {
        if step.kind == StepKind::Commit {
            return Ok(step);
        }
        refused(format!(
            "it is a {} step. Report its result with {} record",
            step.kind.as_str(),
            F::COMMAND
        ))
    });
    let step = match step {
        Err(Halt::Refused(cause)) => {
            output.print(format!("commit refuses {ident}, because {cause}."));
            return Ok(1);
        }
        step => step?,
    };
    let tree = run.tree().to_string();
    git_or_fail(&tree, &["add", "-A"])?;
    let staged = git(&tree, &["diff", "--cached", "--quiet"])?;
    let mut row = Row::new(ident, step.attempt, "ok");
    match staged.code {
        Some(1) => {
            git_or_fail(&tree, &["commit", "-q", "-m", step.key("MESSAGE")])?;
            row.commit = git_or_fail(&tree, &["rev-parse", "HEAD"])?;
        }
        Some(0) => match head_is_newer(&run)? {
            Some(head) => row.commit = head,
            None => row.result = "empty".to_string(),
        },
        _ => {
            return Err(fail(format!(
                "git diff failed in {tree}: {}",
                staged.error()
            )));
        }
    }
    let mut lines = vec![format!("RESULT={}", row.result)];
    if !row.commit.is_empty() {
        lines.push(format!("COMMIT={}", row.commit));
    }
    let log = &mut run.core_mut().log;
    log.rows.push(row);
    log.write()?;
    for line in lines {
        output.print(line);
    }
    Ok(0)
}

fn batch<F: Flow>(log_path: &str, output: &mut Output) -> Walk<i32> {
    let log = Log::read(log_path, F::TITLE, F::HEADER_ORDER, F::COMMAND)?;
    if log.header("Status") != Some("complete") {
        output.print(format!(
            "batch refuses {log_path}, because the run is not complete. Run next until it prints \
             STEP=done."
        ));
        return Ok(1);
    }
    output.print(BATCH_HEADING);
    output.stdout.push_str(&log.batch);
    Ok(0)
}

/// A command that only one flow has.
pub struct Command {
    pub name: &'static str,
    /// The number of arguments and their names, or `None` for a command that checks its
    /// arguments itself.
    pub arguments: Option<(usize, &'static str)>,
    pub run: fn(&[String], &mut Output) -> Walk<i32>,
}

/// Runs the command that `args` names, and returns its exit code: 0 done, or 1 refused with the
/// reason on stdout.
pub fn main<F: Flow>(
    own: &[Command],
    usage: &str,
    args: &[String],
    output: &mut Output,
) -> Result<i32, Exit> {
    let shared = [
        Command {
            name: "next",
            arguments: Some((1, "the run log")),
            run: |args, output| next::<F>(&args[0], output),
        },
        Command {
            name: "record",
            arguments: Some((3, "the run log, the step, and the result")),
            run: |args, output| record::<F>(&args[0], &args[1], &args[2], output),
        },
        Command {
            name: "commit",
            arguments: Some((2, "the run log and the step")),
            run: |args, output| commit::<F>(&args[0], &args[1], output),
        },
        Command {
            name: "batch",
            arguments: Some((1, "the run log")),
            run: |args, output| batch::<F>(&args[0], output),
        },
    ];
    let Some((name, args)) = args.split_first() else {
        let message = format!("{} needs a command.\n{usage}", F::COMMAND);
        return Err(Exit::error(2, message));
    };
    let Some(command) = own.iter().chain(&shared).find(|known| known.name == name) else {
        let message = format!("{} has no command {name}.\n{usage}", F::COMMAND);
        return Err(Exit::error(2, message));
    };
    let mismatch = command
        .arguments
        .filter(|(wanted, _)| *wanted != args.len());
    if let Some((wanted, names)) = mismatch {
        let plural = if wanted == 1 { "" } else { "s" };
        return Err(Exit::error(
            2,
            format!(
                "{} {name} takes {wanted} argument{plural}, {names}, but got {}.\n{usage}",
                F::COMMAND,
                args.len()
            ),
        ));
    }
    match (command.run)(args, output) {
        Ok(code) => Ok(code),
        Err(Halt::Exit(exit)) => Err(exit),
        Err(Halt::Refused(cause)) => {
            output.print(format!("{name} refuses, because {cause}."));
            Ok(1)
        }
        Err(Halt::Found(_)) => Err(Exit::error(2, "the walk over the steps did not end.")),
    }
}

#[cfg(test)]
mod tests {
    use crate::output::{Exit, Output, capture};
    use crate::{check_plan, implement_flow, probe_check, review_flow};

    #[test]
    fn messages_name_the_skald_commands() {
        type Run = fn(&[String], &mut Output) -> Result<i32, Exit>;
        let cases: [(Run, &[&str], &str); 6] = [
            (
                implement_flow::run,
                &[],
                "skald implement-flow needs a command",
            ),
            (
                implement_flow::run,
                &["next", "no-such-folder/run.md"],
                "the RUN_LOG path that skald implement-flow printed",
            ),
            (
                review_flow::run,
                &[],
                "skald run-review-flow needs a command",
            ),
            (
                review_flow::run,
                &["start", "--fix"],
                "skald run-review-flow start needs exactly one",
            ),
            (check_plan::run, &[], "Usage: skald check-plan <plan>"),
            (probe_check::run, &[], "Usage: skald probe-check <log>"),
        ];
        for (run, args, wanted) in cases {
            let args: Vec<String> = args.iter().map(|arg| arg.to_string()).collect();
            let stderr = capture(|output| run(&args, output)).output.stderr;
            assert!(stderr.contains(wanted), "{stderr}");
            assert!(!stderr.contains(".py"), "{stderr}");
        }
    }
}
