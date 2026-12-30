mod check_plan;
mod flow;
mod implement_flow;
mod json;
mod output;
mod paths;
mod plan;
mod probe_check;
mod review_flow;
mod sha256;
mod text;
mod triage;

use std::env;
use std::process::ExitCode;

use output::{Exit, capture};

const USAGE: &str = "Usage:
  skald check-plan <plan>
  skald implement-flow <command> [<argument>...]
  skald probe-check <log> <child-status> <worktree>
  skald run-review-flow <command> [<argument>...]
  skald triage <command> <review-dir> [<argument>...]";

fn main() -> ExitCode {
    let args: Vec<String> = env::args_os()
        .skip(1)
        .map(|arg| text::from_os(&arg))
        .collect();
    let finished = capture(|output| match args.split_first() {
        Some((command, rest)) => match command.as_str() {
            "check-plan" => check_plan::run(rest, output),
            "implement-flow" => implement_flow::run(rest, output),
            "probe-check" => probe_check::run(rest, output),
            "run-review-flow" => review_flow::run(rest, output),
            "triage" => triage::run(rest, output),
            _ => Err(Exit::error(
                2,
                format!("skald has no command {command}.\n{USAGE}"),
            )),
        },
        None => Err(Exit::error(2, format!("skald needs a command.\n{USAGE}"))),
    });
    finished.output.flush();
    ExitCode::from(finished.code as u8)
}
