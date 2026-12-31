//! The steps, the replay, and the commands that the implement-flow and run-review-flow runs share.
//! The rows of the run log are the only state, so each command replays them.

mod batch;
mod commands;
mod log;
mod review_files;
mod steps;

use crate::output::Exit;
use crate::paths;
use crate::text::{decode, number, re, squash, to_os};

pub use batch::{
    commit_lines, costs_section, declined_section, final_check_issues, issues_section,
    last_suite_section, review_tables, reviews_section, rows_below_major, section,
};
pub use commands::{Command, main, print_stop, record_stop};
pub use log::{Log, Row};
pub use review_files::review_lines;
pub use steps::{
    Checkpoint, attempt, checkpoint, commit_step, current, review_loop, review_step, validate_step,
};

pub const FINAL_ROUNDS: usize = 3;
/// The `--focus` value of every review except two: the first round of the loop, and the one review
/// of review-only mode. Those two reviews cover the whole branch, and only they review style and
/// performance.
pub const FOCUS: &str = "LOG+SEC+COM+DES";
/// The punctuation that reaches a child step's prompt without shell expansion or splitting, beside
/// letters and digits.
const SAFE_PUNCTUATION: &str = "./_@+-";
/// A prompt word may also carry a plugin prefix, as in code-skillset:deep-review.
const WORD_PUNCTUATION: &str = "./_@+-:";

/// A skill that a child session runs.
#[derive(Clone, Copy)]
pub enum Skill {
    Review,
    Validate,
    Fix,
}

impl Skill {
    pub const ALL: [Skill; 3] = [Skill::Review, Skill::Validate, Skill::Fix];

    pub fn name(self) -> &'static str {
        match self {
            Skill::Review => "deep-review",
            Skill::Validate => "validate-review",
            Skill::Fix => "fix-review",
        }
    }
}

/// Why a command ends before its normal end.
pub enum Halt {
    /// The walk over the steps found the step or the stop that it looked for.
    Found(Box<Found>),
    /// A check failed. Holds the cause.
    Refused(String),
    Exit(Exit),
}

pub type Walk<T> = Result<T, Halt>;

impl From<Exit> for Halt {
    fn from(exit: Exit) -> Halt {
        Halt::Exit(exit)
    }
}

/// Ends the command with exit code 2, because it cannot run.
pub fn fail(message: impl AsRef<str>) -> Halt {
    Halt::Exit(Exit::error(2, message))
}

pub fn refused<T>(message: impl Into<String>) -> Walk<T> {
    Err(Halt::Refused(message.into()))
}

pub enum Found {
    Step(Step),
    Stop(Stop),
}

/// A check of a step that a child or an agent did.
pub enum Verify {
    /// A new review directory of the label holds report.md.
    Review(String),
    /// The review directory has no open issue.
    Validated(String),
    /// The review directory has no queued or in-progress row. With `complete`, no issue is ready
    /// to fix either.
    Fixed { folder: String, complete: bool },
    /// The file exists.
    File(String),
}

/// A step that `next` does itself.
pub enum Perform {
    /// Passes, because the fixes name no test command.
    NoTests,
    Gate(Gate),
}

pub struct Gate {
    pub prefix: String,
    /// The review directory.
    pub folder: String,
    /// Whether an awaiting-decision issue of any severity stops the gate.
    pub stop_undecided: bool,
}

/// The results that `record` takes for a kind of step, with the keys that each result's details
/// MUST hold.
pub type Results = &'static [(&'static str, &'static [&'static str])];

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum StepKind {
    Probe,
    FindTests,
    RunTests,
    Triage,
    Child,
    Commit,
    Gate,
    Unit,
    Fixtures,
    Interface,
    Tests,
    AgentTest,
}

impl StepKind {
    pub fn as_str(self) -> &'static str {
        match self {
            StepKind::Probe => "probe",
            StepKind::FindTests => "find-tests",
            StepKind::RunTests => "run-tests",
            StepKind::Triage => "triage",
            StepKind::Child => "child",
            StepKind::Commit => "commit",
            StepKind::Gate => "gate",
            StepKind::Unit => "unit",
            StepKind::Fixtures => "fixtures",
            StepKind::Interface => "interface",
            StepKind::Tests => "tests",
            StepKind::AgentTest => "agent-test",
        }
    }

    pub fn results(self) -> Results {
        match self {
            StepKind::Probe => &[("ok", &[]), ("failed", &["REASON"])],
            StepKind::FindTests => &[("ok", &["SUITE", "SUBSET"]), ("failed", &["REASON"])],
            StepKind::RunTests => &[("ok", &[]), ("red", &[])],
            StepKind::Triage => &[
                ("ok", &[]),
                ("red", &[]),
                ("deviation", &["DEVIATION"]),
                ("blocked", &["REASON"]),
            ],
            StepKind::Child => &[("done", &[])],
            StepKind::Unit => &[
                ("ok", &["TESTS"]),
                ("red", &["TESTS"]),
                ("blocked", &["REASON"]),
            ],
            StepKind::Fixtures => &[
                ("ok", &["FILES", "TESTS"]),
                ("red", &["TESTS"]),
                ("blocked", &["REASON"]),
            ],
            StepKind::Interface => &[("done", &[])],
            StepKind::Tests => &[
                ("ok", &["TESTS"]),
                ("red", &["TESTS"]),
                ("needs-fixture", &["REASON"]),
                ("blocked", &["REASON"]),
            ],
            StepKind::AgentTest => &[("ok", &[]), ("mismatch", &[])],
            // `next` does a gate step, and `commit` a commit step.
            StepKind::Commit | StepKind::Gate => &[],
        }
    }
}

pub struct Step {
    pub ident: String,
    pub kind: StepKind,
    /// The keys of the step's kind, in output order.
    pub keys: Vec<(&'static str, String)>,
    pub verify: Option<Verify>,
    pub perform: Option<Perform>,
    pub attempt: usize,
}

impl Step {
    pub fn new(
        ident: impl Into<String>,
        kind: StepKind,
        keys: Vec<(&'static str, String)>,
    ) -> Step {
        Step {
            ident: ident.into(),
            kind,
            keys,
            verify: None,
            perform: None,
            attempt: 1,
        }
    }

    pub fn verified_by(mut self, verify: Verify) -> Step {
        self.verify = Some(verify);
        self
    }

    fn performed_by(mut self, perform: Perform) -> Step {
        self.perform = Some(perform);
        self
    }

    pub fn key(&self, name: &str) -> &str {
        let found = self.keys.iter().find(|(key, _)| *key == name);
        found.map_or("", |(_, value)| value)
    }

    pub fn tests(&self) -> Vec<&str> {
        let tests = self.keys.iter().filter(|(key, _)| *key == "TESTS");
        tests.map(|(_, command)| command.as_str()).collect()
    }
}

/// Returns a TESTS key for each command.
pub fn tests_keys<S: AsRef<str>>(
    commands: impl IntoIterator<Item = S>,
) -> Vec<(&'static str, String)> {
    commands
        .into_iter()
        .map(|command| ("TESTS", command.as_ref().to_string()))
        .collect()
}

/// A stop that `next` records.
pub struct Stop {
    pub step: String,
    pub reason: String,
    pub detail: String,
    /// The NEXT text before "Then run".
    pub what_next: String,
    pub cause: &'static str,
}

impl Stop {
    pub fn new(
        step: &str,
        reason: impl Into<String>,
        detail: impl Into<String>,
        what_next: impl Into<String>,
        cause: &'static str,
    ) -> Stop {
        Stop {
            step: step.to_string(),
            reason: reason.into(),
            detail: detail.into(),
            what_next: what_next.into(),
            cause,
        }
    }

    /// A stop of a resume check.
    pub fn resume(
        reason: impl AsRef<str>,
        detail: impl Into<String>,
        what_next: impl Into<String>,
    ) -> Stop {
        let reason = format!("resume: {}", reason.as_ref());
        Stop::new("resume", reason, detail, what_next, "resume")
    }
}

/// Called with each step in order. An `Err` ends the walk.
pub type Visit<'a, F> = dyn FnMut(&mut F, Step) -> Walk<()> + 'a;

/// The run log and the replay state of its rows.
pub struct Core {
    pub log: Log,
    /// The absolute path of the folder of the run log. A REVIEW detail line holds a path relative
    /// to it.
    pub log_dir: String,
}

impl Core {
    pub fn open(
        path: &str,
        prefix: &'static str,
        order: &'static [&'static str],
        command: &str,
    ) -> Walk<Core> {
        let log = Log::read(path, prefix, order, command)?;
        Ok(Core {
            log_dir: paths::dirname(&paths::absolute(path)).to_string(),
            log,
        })
    }

    /// The newest stop.
    fn stop_index(&self) -> Option<usize> {
        self.log.rows.iter().rposition(|row| row.result == "stop")
    }

    /// The newest stop of a step. A failed resume check stops no step, so attempt numbers count
    /// from here.
    fn reset_index(&self) -> Option<usize> {
        let mut rows = self.log.rows.iter();
        rows.rposition(|row| row.result == "stop" && row.step != "resume")
    }

    fn resume_index(&self) -> Option<usize> {
        self.log.rows.iter().rposition(|row| row.step == "resume")
    }

    pub fn stopped(&self) -> bool {
        self.stop_index().is_some_and(|stop| {
            !self.log.rows[stop + 1..]
                .iter()
                .any(|row| row.step == "resume" && row.result == "ok")
        })
    }

    pub fn complete(&self) -> bool {
        self.log.header("Status") == Some("complete")
    }

    pub fn latest(&self, step: &str) -> Option<usize> {
        self.log.rows.iter().rposition(|row| row.step == step)
    }

    pub fn latest_row(&self, step: &str) -> Option<&Row> {
        self.latest(step).map(|index| &self.log.rows[index])
    }

    fn newest_ok_index(&self, step: &str) -> Option<usize> {
        let mut rows = self.log.rows.iter();
        rows.rposition(|row| row.step == step && row.result == "ok")
    }

    /// Returns the value of `key` in the newest ok row of the step, or an empty text.
    pub fn ok_value(&self, step: &str, key: &str) -> String {
        self.newest_ok_index(step)
            .and_then(|index| self.log.rows[index].values(key).into_iter().next())
            .unwrap_or_default()
    }

    fn rows_from(&self, start: usize, step: &str) -> Vec<usize> {
        (start..self.log.rows.len())
            .filter(|index| self.log.rows[*index].step == step)
            .collect()
    }

    /// Tells whether the newest row of the step is ok or empty, or is red with a triage after it
    /// whose newest row is ok.
    pub fn passed(&self, step: &str) -> bool {
        let rows = &self.log.rows;
        if step == "probe" {
            let start = self.resume_index().map_or(0, |index| index + 1);
            return rows[start..]
                .iter()
                .any(|row| row.step == "probe" && row.result == "ok");
        }
        let Some(newest) = self.latest(step) else {
            return false;
        };
        match rows[newest].result.as_str() {
            "ok" | "empty" => true,
            "red" => self
                .rows_from(newest + 1, &format!("{step}-triage"))
                .last()
                .is_some_and(|triage| rows[*triage].result == "ok"),
            _ => false,
        }
    }

    /// Returns the rows of the step that count toward its attempt number.
    pub fn tries(&self, step: &str) -> Vec<usize> {
        let mut start = self.reset_index().map_or(0, |index| index + 1);
        if step == "probe" {
            start = start.max(self.resume_index().map_or(0, |index| index + 1));
        }
        self.rows_from(start, step)
    }

    /// Returns the rows of the step after `row` that count toward its attempt number.
    pub fn tries_after(&self, step: &str, row: usize) -> Vec<usize> {
        self.rows_from(row.max(self.reset_index().unwrap_or(0)) + 1, step)
    }

    fn commit_before(&self, end: usize) -> Option<&str> {
        let rows = self.log.rows[..end].iter().rev();
        rows.map(|row| row.commit.as_str())
            .find(|commit| !commit.is_empty())
    }

    /// Returns the name under which the probe found the skill.
    pub fn skill(&self, skill: Skill) -> String {
        let named = self
            .newest_ok_index("probe")
            .map(|row| self.log.rows[row].values("SKILL"))
            .unwrap_or_default();
        skill_name(&named, skill.name()).unwrap_or_else(|| "None".to_string())
    }

    pub fn suite(&self) -> String {
        self.ok_value("test-commands", "SUITE")
    }

    /// Returns the absolute path of the review directory that the label's review row records.
    pub fn review_folder(&self, label: &str) -> String {
        let review = self.ok_value(&format!("{label}-review"), "REVIEW");
        paths::normalize(&paths::join(&self.log_dir, &review))
    }

    /// Returns the REVIEW values of the ok rows, each once, in order.
    pub fn recorded_reviews(&self) -> Vec<String> {
        let mut reviews: Vec<String> = Vec::new();
        for row in self.log.rows.iter().filter(|row| row.result == "ok") {
            for review in row.values("REVIEW") {
                if !reviews.contains(&review) {
                    reviews.push(review);
                }
            }
        }
        reviews
    }

    /// Returns the path of `name` in the folder of the child logs.
    pub fn log_file(&self, name: &str) -> String {
        paths::join(&logs_folder(&self.log_dir), name)
    }
}

/// A kind of run. Its hooks give the shared code what differs between the two flows.
pub trait Flow: Sized {
    fn open(log_path: &str) -> Walk<Self>;

    /// How usage texts and messages name the command of the flow.
    const COMMAND: &'static str;

    /// The prefix of the log title, and the order of the header lines.
    const TITLE: &'static str;
    const HEADER_ORDER: &'static [&'static str];

    fn core(&self) -> &Core;
    fn core_mut(&mut self) -> &mut Core;

    /// The WORKTREE key, and where `commit` runs.
    fn tree(&self) -> &str;

    /// The WORK_DIR key, and the child's added folder.
    fn work_dir(&self) -> &str;

    /// The folder of the review directories.
    fn reviews(&self) -> &str;

    /// The number at or below which a review directory is not new to the run.
    fn reviews_after(&self) -> u64 {
        0
    }

    /// The commit that the run started from.
    fn start(&self) -> &str;

    fn spec(&self) -> Option<String>;

    /// Visits the steps of the run in order. A step's keys may depend on the steps before it, so
    /// `visit` MUST return an `Err` at a step that has not passed.
    fn sequence(&mut self, visit: &mut Visit<Self>) -> Walk<()>;

    /// Returns the PROMPT of the review child of `label`, whose review starts at `base`, without
    /// the options that `review_step` appends.
    fn review_prompt(&self, label: &str, base: &str) -> String;

    /// Returns the PLAN_FILE of the triage of the step `ident`.
    fn plan_file(&self, ident: &str) -> Walk<String>;

    /// Returns the command that resumes the run, without a period.
    fn resume_command(&self) -> String;

    /// Runs once, when no step is left, before `final_batch`.
    fn finish(&mut self) -> Walk<()> {
        Ok(())
    }

    /// Returns the text of the Final Batch section, after its heading.
    fn final_batch(&self) -> Walk<String>;

    /// Returns what follows the needs-fixture row of a step.
    fn extend(&self, step: Step, _row: usize) -> Walk<Found> {
        Ok(Found::Step(step))
    }

    /// Returns the newest recorded commit, or the start commit.
    fn last_commit(&self) -> String {
        self.last_commit_before(self.core().log.rows.len())
    }

    fn last_commit_before(&self, end: usize) -> String {
        let commit = self.core().commit_before(end);
        commit.unwrap_or(self.start()).to_string()
    }
}

/// Returns the first value that names the skill, with or without a prefix.
fn skill_name(values: &[String], skill: &str) -> Option<String> {
    let prefixed = format!(":{skill}");
    let mut values = values.iter();
    values
        .find(|value| *value == skill || value.ends_with(&prefixed))
        .cloned()
}

fn has_only(text: &str, punctuation: &str) -> bool {
    !text.is_empty()
        && text
            .chars()
            .all(|c| c.is_alphanumeric() || punctuation.contains(c))
}

/// Tells whether `text` reaches a child step's prompt without shell expansion or splitting.
pub fn is_safe(text: &str) -> bool {
    has_only(text, SAFE_PUNCTUATION)
}

fn is_safe_word(text: &str) -> bool {
    has_only(text, WORD_PUNCTUATION)
}

fn prompt_rule(punctuation: &str) -> String {
    let characters: Vec<String> = punctuation.chars().map(String::from).collect();
    format!(
        "a character outside letters, digits, and {}. The shell would expand or split it in the \
         child step's prompt",
        characters.join(" ")
    )
}

/// Returns the rule that a value breaks when `is_safe` rejects it.
pub fn safe_rule() -> String {
    prompt_rule(SAFE_PUNCTUATION)
}

/// Returns the message that refuses a value that `is_safe` rejects.
pub fn unsafe_message(what: &str, value: &str, remedy: &str) -> String {
    format!("the {what} {value} holds {}. {remedy}", safe_rule())
}

fn unsafe_word_message(what: &str, value: &str, remedy: &str) -> String {
    let rule = prompt_rule(WORD_PUNCTUATION);
    format!("the {what} {value} holds {rule}. {remedy}")
}

/// Refuses a run log that holds an unsafe value. `command` wrote the values.
pub fn check_log_values(log_path: &str, pairs: &[(&str, &str)], command: &str) -> Walk<()> {
    for (what, value) in pairs {
        if !value.is_empty() && !is_safe(value) {
            return Err(fail(format!(
                "the run log {log_path} holds a {what} with {}. Restore the value that \
                 {command} wrote.",
                safe_rule()
            )));
        }
    }
    Ok(())
}

/// Returns the reviews folder of the folder of --work-dir or --folder. The name test uses the
/// physical path, as prepare-review.sh does, so that a symlink gets the same answer from both.
pub fn reviews_folder(folder: &str) -> String {
    if paths::basename(&paths::real(folder)) == "reviews" {
        folder.to_string()
    } else {
        paths::join(folder, "reviews")
    }
}

pub fn logs_folder(run_folder: &str) -> String {
    paths::join(run_folder, "logs")
}

pub fn worktree_folder(run_folder: &str) -> String {
    paths::join(run_folder, "worktree")
}

pub struct Git {
    /// `None` when a signal ended git.
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

impl Git {
    pub fn ok(&self) -> bool {
        self.code == Some(0)
    }

    /// Returns stdout without the space around it.
    pub fn line(&self) -> &str {
        self.stdout.trim()
    }

    /// Returns stderr on one line.
    pub fn error(&self) -> String {
        squash(&self.stderr)
    }
}

pub fn git(folder: &str, args: &[&str]) -> Walk<Git> {
    let args = ["-C", folder]
        .into_iter()
        .chain(args.iter().copied())
        .map(to_os);
    let done = std::process::Command::new("git")
        .args(args)
        .output()
        .map_err(|err| fail(format!("cannot run git: {}.", paths::reason(&err))))?;
    Ok(Git {
        code: done.status.code(),
        stdout: decode(&done.stdout),
        stderr: decode(&done.stderr),
    })
}

/// Returns the trimmed output of a git call that MUST succeed.
pub fn git_or_fail(folder: &str, args: &[&str]) -> Walk<String> {
    let done = git(folder, args)?;
    if !done.ok() {
        return Err(fail(format!(
            "git {} failed in {folder}: {}",
            args[0],
            done.error()
        )));
    }
    Ok(done.line().to_string())
}

/// Returns the number of a name such as `03-final-r1`, or `None` when it has another shape.
pub fn leading_number(name: &str) -> Option<u64> {
    let found = re!(r"^([0-9]+)-.+$").captures(name)?;
    Some(number(&found[1]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stop_state_follows_the_rows() {
        let log = Log::new(String::new(), "Run", &[], "t");
        let mut core = Core {
            log,
            log_dir: String::new(),
        };
        assert!(!core.stopped());
        core.log.rows.push(Row::new("a", 1, "stop"));
        assert!(core.stopped());
        assert_eq!(core.tries("a"), Vec::<usize>::new());
        core.log.rows.push(Row::new("resume", 1, "ok"));
        assert!(!core.stopped());
    }
}
