//! The review steps that both flows share, and what follows each result of a step.

use super::review_files::{
    fixed_major, is_below_major, needs_you, new_review, ready_count, review_tests, summary,
    summary_line, unfinished,
};
use super::{
    FOCUS, Flow, Found, Gate, Halt, Perform, Row, Skill, Step, StepKind, Stop, Verify, Visit, Walk,
    fail, is_safe_word, tests_keys, unsafe_word_message,
};
use crate::paths;

/// How messages name the triage command.
const TRIAGE: &str = "skald triage";

const ATTEMPTS: usize = 2;
/// The lowest severity that the review loop fixes and reviews again.
pub const LOOP_FLOOR: &str = "Major";

/// The hashes of the commits that a fix pass made, in order.
type Commits = Vec<String>;

/// Visits the shared review loop: a round for each label. The review of the first round starts at
/// `base` and has no focus. Every later review has `FOCUS`. The loop ends after the last label,
/// after a round without a commit, or after a round without a fixed Major row. Then come the polish
/// pass of each round, the final suite when a round or a polish pass made a commit, and the final
/// check, labeled `check_label`, when a commit follows the head that the last round reviewed.
pub fn review_loop<F: Flow>(
    run: &mut F,
    labels: &[String],
    check_label: &str,
    base: &str,
    visit: &mut Visit<F>,
) -> Walk<()> {
    let mut base = base.to_string();
    let mut made_commit = false;
    let mut rounds: Vec<&String> = Vec::new();
    for label in labels {
        let options = Checkpoint {
            focus: (!rounds.is_empty()).then_some(FOCUS),
            floor: Some(LOOP_FLOOR),
            stop_undecided: false,
        };
        rounds.push(label);
        let commits = checkpoint(run, label, &base, options, visit)?;
        made_commit |= !commits.is_empty();
        let fixed = run.core().ok_value(&format!("{label}-gate"), "FIXED_MAJOR");
        if commits.is_empty() || fixed != "yes" {
            break;
        }
        base = reviewed_head(run, label);
    }
    for label in &rounds {
        made_commit |= !polish(run, label, visit)?.is_empty();
    }
    if made_commit {
        let suite = tests_keys([run.core().suite()]);
        visit(run, Step::new("final-suite", StepKind::RunTests, suite))?;
        let message = "final-suite: test fixes";
        visit(run, commit_step("final-suite-commit", message))?;
    }
    let Some(last) = rounds.last() else {
        return Ok(());
    };
    let head = reviewed_head(run, last);
    if run.last_commit() != head {
        let step = review_step(run, check_label, &head, Some(LOOP_FLOOR), Some(FOCUS))?;
        visit(run, step)?;
        let folder = run.core().review_folder(check_label);
        visit(run, validate_step(run, check_label, &folder)?)?;
    }
    Ok(())
}

pub struct Checkpoint {
    /// The `--focus` list of the review.
    pub focus: Option<&'static str>,
    /// The fix child adds no fixes.md row for an issue below this severity.
    pub floor: Option<&'static str>,
    /// Whether the gate also stops for an awaiting-decision issue of any severity.
    pub stop_undecided: bool,
}

/// Visits the steps of the checkpoint of `label`, whose review starts at `base`. Returns the
/// commits that it made, in order.
pub fn checkpoint<F: Flow>(
    run: &mut F,
    label: &str,
    base: &str,
    options: Checkpoint,
    visit: &mut Visit<F>,
) -> Walk<Commits> {
    let step = review_step(run, label, base, None, options.focus)?;
    visit(run, step)?;
    let folder = run.core().review_folder(label);
    visit(run, validate_step(run, label, &folder)?)?;
    let pass = FixPass {
        label,
        prefix: label.to_string(),
        child: format!("{label}-fix"),
        commit: format!("{label}-fixes-commit"),
        message: format!("{label}: review fixes"),
        floor: options.floor,
        leave_choices: false,
        stop_undecided: options.stop_undecided,
    };
    fix_pass(run, &folder, pass, visit)
}

/// Visits the polish pass of a round when the round's gate counted an issue that is ready to fix.
/// The pass leaves each choice to the user, because no review round follows it. Returns the commits
/// that it made.
fn polish<F: Flow>(run: &mut F, label: &str, visit: &mut Visit<F>) -> Walk<Commits> {
    // The polish child adds a fixes.md row for each ready issue, so a recount during a replay would
    // return 0 and drop this pass.
    let ready = run.core().ok_value(&format!("{label}-gate"), "READY");
    if ready.is_empty() || ready == "0" {
        return Ok(Vec::new());
    }
    let prefix = format!("{label}-polish");
    let folder = run.core().review_folder(label);
    let pass = FixPass {
        label,
        child: prefix.clone(),
        commit: format!("{prefix}-commit"),
        message: format!("{label}: polish fixes"),
        prefix,
        floor: None,
        leave_choices: true,
        stop_undecided: false,
    };
    fix_pass(run, &folder, pass, visit)
}

struct FixPass<'a> {
    label: &'a str,
    /// Starts the IDs of the tests, the gate, and the user commit.
    prefix: String,
    child: String,
    commit: String,
    message: String,
    floor: Option<&'static str>,
    /// Whether the fix child leaves each choice awaiting-decision instead of taking the recommended
    /// option.
    leave_choices: bool,
    stop_undecided: bool,
}

/// Visits the fix child of the review directory `folder`, its review tests, its commit, and its
/// gate, then the user commit after a stop of the gate.
fn fix_pass<F: Flow>(
    run: &mut F,
    folder: &str,
    pass: FixPass,
    visit: &mut Visit<F>,
) -> Walk<Commits> {
    let mut prompt = format!("/{} --auto", run.core().skill(Skill::Fix));
    if let Some(floor) = pass.floor {
        prompt.push_str(&format!(" --min-sev {floor}"));
    }
    if pass.leave_choices {
        prompt.push_str(" --leave-choices");
    }
    prompt.push_str(&format!(" {folder}"));
    let verify = Verify::Fixed {
        folder: folder.to_string(),
        // A pass with a floor leaves ready issues behind.
        complete: pass.floor.is_none(),
    };
    visit(run, child_step(run, &pass.child, prompt, verify)?)?;

    let tests = format!("{}-tests", pass.prefix);
    let commands = if run.core().passed(&tests) {
        Vec::new()
    } else {
        review_tests(folder)
    };
    let mut step = Step::new(tests, StepKind::RunTests, tests_keys(&commands));
    if commands.is_empty() {
        step = step.performed_by(Perform::NoTests);
    }
    visit(run, step)?;
    visit(run, commit_step(&pass.commit, &pass.message))?;

    let gate_ident = format!("{}-gate", pass.prefix);
    let gate = Gate {
        prefix: pass.prefix.clone(),
        folder: folder.to_string(),
        stop_undecided: pass.stop_undecided,
    };
    let step = Step::new(gate_ident.as_str(), StepKind::Gate, Vec::new());
    visit(run, step.performed_by(Perform::Gate(gate)))?;
    let user_commit = format!("{}-user-commit", pass.prefix);
    let mut rows = run.core().log.rows.iter();
    if rows.any(|row| row.step == gate_ident && row.result == "stop") {
        let message = format!("{}: fixes from the user", pass.label);
        visit(run, commit_step(&user_commit, &message))?;
    }
    Ok([pass.commit, user_commit]
        .iter()
        .filter_map(|ident| run.core().latest_row(ident))
        .filter(|row| row.result == "ok")
        .map(|row| row.commit.clone())
        .collect())
}

/// Returns the review child of `label`, whose review starts at `base`. `floor` is the lowest
/// severity to report.
pub fn review_step<F: Flow>(
    run: &F,
    label: &str,
    base: &str,
    floor: Option<&str>,
    focus: Option<&str>,
) -> Walk<Step> {
    let mut prompt = run.review_prompt(label, base);
    if let Some(floor) = floor {
        prompt.push_str(&format!(" --min-sev {floor}"));
    }
    if let Some(focus) = focus {
        prompt.push_str(&format!(" --focus {focus}"));
    }
    prompt.push_str(" --no-fetch");
    let verify = Verify::Review(label.to_string());
    child_step(run, &format!("{label}-review"), prompt, verify)
}

pub fn validate_step<F: Flow>(run: &F, label: &str, folder: &str) -> Walk<Step> {
    let prompt = format!("/{} {folder}", run.core().skill(Skill::Validate));
    let verify = Verify::Validated(folder.to_string());
    child_step(run, &format!("{label}-validate"), prompt, verify)
}

pub fn commit_step(ident: &str, message: &str) -> Step {
    Step::new(
        ident,
        StepKind::Commit,
        vec![("MESSAGE", message.to_string())],
    )
}

fn child_step<F: Flow>(run: &F, ident: &str, prompt: String, verify: Verify) -> Walk<Step> {
    if let Some(word) = prompt.split(' ').find(|word| !is_safe_word(word)) {
        let message = unsafe_word_message("child prompt word", word, "Rename it");
        return Err(fail(message));
    }
    let log = run.core().log_file(&format!("{ident}.json"));
    let keys = vec![("PROMPT", prompt), ("LOG", log)];
    Ok(Step::new(ident, StepKind::Child, keys).verified_by(verify))
}

/// Returns the detail lines that the check of a step recorded done adds to its row, or `None` when
/// the step failed.
pub fn verify<F: Flow>(run: &F, step: &Step) -> Walk<Option<Vec<String>>> {
    let Some(verify) = step.verify.as_ref() else {
        return Ok(None);
    };
    let passes = match verify {
        Verify::Review(label) => {
            let review = new_review(run, label)?;
            return Ok(review.map(|review| vec![format!("REVIEW: {review}")]));
        }
        Verify::Validated(folder) => summary_line(folder, "Verdicts: 0 open,").is_some(),
        // The Statuses: line appears only once fixes.md exists, so this check catches a fix child
        // that never ran.
        Verify::Fixed { folder, complete } => {
            summary_line(folder, "Statuses: ").is_some_and(|statuses| {
                unfinished(&statuses).is_empty() && (!complete || ready_count(&statuses) == 0)
            })
        }
        Verify::File(path) => paths::exists(path),
    };
    Ok(passes.then(Vec::new))
}

/// Returns the head that the label's review reviewed: the newest commit recorded before the row of
/// that review.
fn reviewed_head<F: Flow>(run: &F, label: &str) -> String {
    let row = run.core().newest_ok_index(&format!("{label}-review"));
    run.last_commit_before(row.unwrap_or(0))
}

/// Does a step that `next` does itself. Returns the detail of its row when it passes.
fn perform<F: Flow>(run: &F, step: &Step, perform: &Perform) -> Result<String, Stop> {
    let Perform::Gate(gate) = perform else {
        return Ok("TESTS: none".to_string());
    };
    let folder = &gate.folder;
    let result = summary(folder);
    let mut causes = Vec::new();
    let mut statuses = "";
    if result.code == 0 {
        let summary_text = &result.output.stdout;
        let rows: Vec<String> = needs_you(summary_text)
            .iter()
            .filter(|cells| {
                !is_below_major(cells[1])
                    || (gate.stop_undecided && cells[2] == "awaiting-decision")
            })
            .map(|cells| format!("{} ({}, {})", cells[0], cells[1], cells[2]))
            .collect();
        if !rows.is_empty() {
            let verb = if rows.len() == 1 { "needs" } else { "need" };
            causes.push(format!("{} {verb} you", rows.join(", ")));
        }
        let mut lines = summary_text.lines();
        statuses = lines
            .find(|line| line.starts_with("Statuses: "))
            .unwrap_or("");
        let left: Vec<String> = unfinished(statuses)
            .iter()
            .map(|(count, status)| {
                let plural = if count == "1" { "" } else { "s" };
                format!("{count} {status} row{plural}")
            })
            .collect();
        if !left.is_empty() {
            causes.push(format!("fixes.md holds {}", left.join(" and ")));
        }
    } else {
        let error = result.output.stderr.trim().lines().next_back();
        let error = error.map_or(format!("exit {}", result.code), str::to_string);
        causes.push(format!("{TRIAGE} summary failed: {error}"));
    }
    if causes.is_empty() {
        let fixed = if fixed_major(folder) { "yes" } else { "no" };
        let ready = ready_count(statuses);
        // The loop and the polish pass read these from the round gate row, because the polish pass
        // changes fixes.md later.
        return Ok(format!("READY: {ready}\nFIXED_MAJOR: {fixed}"));
    }
    Err(Stop::new(
        &step.ident,
        format!("{} gate: {}", gate.prefix, causes.join("; ")),
        folder,
        format!(
            "In {}, run /{} {folder}",
            run.tree(),
            run.core().skill(Skill::Fix)
        ),
        "gate",
    ))
}

/// Returns the first step that has not passed, or the stop that `next` records there, or `None`
/// when no step is left. With `act`, performs each step that `next` does itself, and appends its
/// row to the log in memory.
pub fn current<F: Flow>(run: &mut F, act: bool) -> Walk<Option<Found>> {
    let found = |found: Found| Err(Halt::Found(Box::new(found)));
    let walked = run.sequence(&mut |run: &mut F, step: Step| {
        if run.core().passed(&step.ident) {
            return Ok(());
        }
        let tries = run.core().tries(&step.ident);
        let step = match attempt(run, step, &tries)? {
            Found::Step(step) => step,
            stop => return found(stop),
        };
        // Only a step of the sequence has a perform, so a triage step ends the walk here.
        let Some(action) = step.perform.as_ref().filter(|_| act) else {
            return found(Found::Step(step));
        };
        match perform(run, &step, action) {
            Ok(detail) => {
                let row = Row::new(&step.ident, step.attempt, "ok").with_detail(detail);
                run.core_mut().log.rows.push(row);
                Ok(())
            }
            Err(stop) => found(Found::Stop(stop)),
        }
    });
    match walked {
        Ok(()) => Ok(None),
        Err(Halt::Found(found)) => Ok(Some(*found)),
        Err(halt) => Err(halt),
    }
}

/// Returns the step at the attempt after its rows in `tries`, or what follows its newest row when
/// that row failed. With no row in `tries`, returns the triage or fixtures extension that a stop
/// interrupted, else the step.
pub fn attempt<F: Flow>(run: &F, mut step: Step, tries: &[usize]) -> Walk<Found> {
    step.attempt = tries.len() + 1;
    if stopped_red(run, &step) {
        return Ok(rerun(run, step, tries));
    }
    if !tries.is_empty() {
        return after(run, step, tries);
    }
    if let Some(newest) = run.core().latest(&step.ident) {
        let result = run.core().log.rows[newest].result.as_str();
        if matches!(result, "red" | "mismatch" | "needs-fixture") {
            return after(run, step, &[newest]);
        }
    }
    Ok(Found::Step(step))
}

/// Tells whether the newest stop or ok row of the step is a stop for red tests or a deviation. An
/// agent-test step runs its test again after such a stop, so it is left out.
fn stopped_red<F: Flow>(run: &F, step: &Step) -> bool {
    let mut rows = run.core().log.rows.iter().rev();
    rows.find(|row| row.step == step.ident && matches!(row.result.as_str(), "ok" | "stop"))
        .is_some_and(|row| {
            row.result == "stop"
                && matches!(row.value("CAUSE").as_str(), "red" | "deviation")
                && step.kind != StepKind::AgentTest
        })
}

/// Returns the step as a run-tests step with its recorded tests, or the stop of a red row in
/// `tries`.
fn rerun<F: Flow>(run: &F, step: Step, tries: &[usize]) -> Found {
    let rows = &run.core().log.rows;
    let found = if step.kind == StepKind::RunTests {
        step
    } else {
        let commands = rows
            .iter()
            .rev()
            .filter(|row| row.step == step.ident)
            .map(|row| row.values("TESTS"))
            .find(|tests| !tests.is_empty())
            .unwrap_or_default();
        let mut found = Step::new(step.ident, StepKind::RunTests, tests_keys(commands));
        found.attempt = step.attempt;
        found
    };
    let Some(newest) = tries.last() else {
        return Found::Step(found);
    };
    let cause = "the tests are red again after the stop";
    red(
        run,
        &found.ident,
        &rows[*newest],
        cause,
        &found.tests().join("; "),
    )
}

/// Returns what follows the newest row of the step, which failed: the step again, a triage step, a
/// fixtures extension, or a stop.
fn after<F: Flow>(run: &F, mut step: Step, tries: &[usize]) -> Walk<Found> {
    let core = run.core();
    let newest = *tries.last().expect("the step has a failed row");
    let row = &core.log.rows[newest];
    let fixture_requests = tries
        .iter()
        .filter(|index| core.log.rows[**index].result == "needs-fixture")
        .count();
    // The order matters: a baseline step also has the kind run-tests.
    let stop = match (step.kind, row.result.as_str()) {
        (_, "blocked") => blocked_stop(&step, row),
        (StepKind::Probe, _) => probe_stop(&step, row),
        (StepKind::FindTests, _) => find_tests_stop(run, &step, row),
        _ if step.ident == "baseline" => baseline_stop(run, &step, row),
        (StepKind::RunTests, _) | (StepKind::Tests, "red") => return triage(run, step, newest),
        (StepKind::AgentTest, _) if tries.len() < ATTEMPTS => return triage(run, step, newest),
        (StepKind::AgentTest, _) => mismatch_stop(run, &step),
        (_, "needs-fixture") if fixture_requests < ATTEMPTS => return run.extend(step, newest),
        (_, "needs-fixture") => fixture_stop(&step, row),
        _ if tries.len() < ATTEMPTS => {
            step.keys.extend(tests_keys(row.values("TESTS")));
            return Ok(Found::Step(step));
        }
        (StepKind::Interface, _) => interface_stop(&step),
        (StepKind::Child, _) => child_stop(&step),
        _ => {
            let cause = format!("the tests are red at attempt {ATTEMPTS}");
            let tests = row.values("TESTS").join("; ");
            return Ok(red(run, &step.ident, row, &cause, &tests));
        }
    };
    Ok(Found::Stop(stop))
}

fn blocked_stop(step: &Step, row: &Row) -> Stop {
    let mut detail = step.key("PLAN_FILE").to_string();
    let tests = step.tests().join("; ");
    if detail == "none" && !tests.is_empty() {
        detail = tests;
    }
    let reason = format!("{}: {}", step.ident, row.values("REASON").join("; "));
    Stop::new(&step.ident, reason, detail, "Resolve the reason", "blocked")
}

fn probe_stop(step: &Step, row: &Row) -> Stop {
    Stop::new(
        &step.ident,
        format!("probe: {}", row.values("REASON").join("; ")),
        step.key("LOG"),
        "Fix the cause in the settings",
        "probe",
    )
}

fn find_tests_stop<F: Flow>(run: &F, step: &Step, row: &Row) -> Stop {
    Stop::new(
        &step.ident,
        format!("test-commands: {}", row.values("REASON").join("; ")),
        &run.core().log.path,
        "Add the command that runs the whole suite, and the form that runs a subset of the \
         tests, to the project guidance, such as CLAUDE.md",
        "test-commands",
    )
}

fn baseline_stop<F: Flow>(run: &F, step: &Step, row: &Row) -> Stop {
    let failed = row.values("FAILED").join("; ");
    let failed = if failed.is_empty() {
        "the suite is red"
    } else {
        &failed
    };
    Stop::new(
        &step.ident,
        format!("baseline: {failed}"),
        run.core().suite(),
        format!(
            "Fix the failures in {}. The changes join the first commit",
            run.tree()
        ),
        "baseline",
    )
}

fn mismatch_stop<F: Flow>(run: &F, step: &Step) -> Stop {
    Stop::new(
        &step.ident,
        format!(
            "{}: the agent test is a mismatch at attempt {ATTEMPTS}",
            step.ident
        ),
        step.key("OUTPUT"),
        format!("Fix the code in {}", run.tree()),
        "mismatch",
    )
}

fn fixture_stop(step: &Step, row: &Row) -> Stop {
    let reasons = row.values("REASON").join("; ");
    Stop::new(
        &step.ident,
        format!("{}: the tests need a fixture again: {reasons}", step.ident),
        step.key("PLAN_FILE"),
        "Resolve the reason",
        "needs-fixture",
    )
}

fn interface_stop(step: &Step) -> Stop {
    Stop::new(
        &step.ident,
        format!(
            "{}: the interface agent wrote no snapshot in {ATTEMPTS} attempts",
            step.ident
        ),
        step.key("OUTPUT"),
        "Check the output of the interface agent",
        "interface",
    )
}

fn child_stop(step: &Step) -> Stop {
    Stop::new(
        &step.ident,
        format!(
            "{}: the child failed its check in {ATTEMPTS} attempts",
            step.ident
        ),
        step.key("LOG"),
        "Read the log",
        "child",
    )
}

/// Returns the stop of a step whose tests are red at the end of their row.
fn red<F: Flow>(run: &F, ident: &str, row: &Row, cause: &str, detail: &str) -> Found {
    let failed = row.values("FAILED").join("; ");
    let reasons = if failed.is_empty() {
        String::new()
    } else {
        format!(": {failed}")
    };
    Found::Stop(Stop::new(
        ident,
        format!("{ident}: {cause}{reasons}"),
        detail,
        format!("Fix the code in {}", run.tree()),
        "red",
    ))
}

/// Returns what follows the red or mismatch row of a step: its triage step, the step again after
/// the triage of an agent test passed, or a stop.
fn triage<F: Flow>(run: &F, step: Step, row: usize) -> Walk<Found> {
    let core = run.core();
    let ident = &step.ident;
    let mut keys = vec![("FOR", ident.clone()), ("PLAN_FILE", run.plan_file(ident)?)];
    let detail;
    if step.kind == StepKind::AgentTest {
        detail = step.key("OUTPUT").to_string();
        keys.push(("RECORD", detail.clone()));
    } else {
        let commands = if step.kind == StepKind::Tests {
            core.log.rows[row].values("TESTS")
        } else {
            step.tests().iter().map(|test| test.to_string()).collect()
        };
        detail = commands.join("; ");
        keys.extend(tests_keys(commands));
    }
    let mut found = Step::new(format!("{ident}-triage"), StepKind::Triage, keys);
    let tries = core.tries_after(&found.ident, row);
    found.attempt = tries.len() + 1;
    let newest = tries.last().map(|index| &core.log.rows[*index]);
    match newest.map_or("", |row| row.result.as_str()) {
        "ok" => return Ok(Found::Step(step)),
        "blocked" => return after(run, found, &tries),
        "deviation" => {
            let deviations = newest.map_or(Vec::new(), |row| row.values("DEVIATION"));
            return Ok(Found::Stop(Stop::new(
                ident,
                format!("{ident}: deviation: {}", deviations.join("; ")),
                detail,
                format!("Fix the code in {}, or remove the case", run.tree()),
                "deviation",
            )));
        }
        _ => {}
    }
    match newest {
        Some(newest) if tries.len() >= ATTEMPTS => {
            let cause = format!("the tests are red after {ATTEMPTS} triages");
            Ok(red(run, ident, newest, &cause, &detail))
        }
        _ => Ok(Found::Step(found)),
    }
}
