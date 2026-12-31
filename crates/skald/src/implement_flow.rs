//! Owns the state of an implement-flow run: the branch, the worktree, the run log, and the order of
//! its steps.

use std::cell::OnceCell;
use std::collections::{HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::rc::Rc;

use crate::check_plan;
use crate::flow::{
    self, Checkpoint, Command, Core, FOCUS, Flow, Found, Halt, Log, Row, Skill, Step, StepKind,
    Stop, Verify, Visit, Walk, fail, git, refused, tests_keys,
};
use crate::output::{Exit, Output, capture};
use crate::paths;
use crate::plan::{self, Kind, Plan, Tier};
use crate::sha256::hex_digest;
use crate::text::{decode, encode, number, re};

const CHECK: &str = "final-check";

struct Run {
    core: Core,
    tree: String,
    reviews: String,
    plan_path: String,
    spec: Option<String>,
    branch: String,
    start: String,
    plan: OnceCell<Rc<Plan>>,
}

fn link_target(log: &Log, label: &str) -> Walk<String> {
    let target = log.header(label).and_then(plan::link_target);
    target.map(str::to_string).ok_or_else(|| {
        fail(format!(
            "the run log {} has no {label} line with a link. Restore the line that {} init \
             wrote.",
            log.path,
            Run::COMMAND
        ))
    })
}

impl Run {
    fn plan(&self) -> Walk<Rc<Plan>> {
        if let Some(plan) = self.plan.get() {
            return Ok(Rc::clone(plan));
        }
        let plan = Rc::new(plan::load(&self.plan_path)?);
        Ok(Rc::clone(self.plan.get_or_init(|| plan)))
    }

    fn interface_file(&self, tier: &Tier) -> String {
        format!("{}/interfaces/t{}.md", self.work_dir(), tier.number)
    }

    /// Returns the FILES paths of every fixtures row, each once, in order, that still exist in the
    /// worktree. Rows of any result count, because a retry or a rerun may omit earlier paths.
    fn fixture_files(&self) -> Vec<String> {
        let mut files: Vec<String> = Vec::new();
        for row in &self.core.log.rows {
            if !re!(r"^t[0-9]+-fixtures(-extend)?$").is_match(&row.step) {
                continue;
            }
            for value in row.values("FILES") {
                for path in value.split(',').map(str::trim) {
                    if !path.is_empty() && !files.iter().any(|known| known == path) {
                        files.push(path.to_string());
                    }
                }
            }
        }
        files.retain(|path| paths::exists(&paths::join(&self.tree, path)));
        files
    }

    /// Visits the steps of a tier, whose review starts at `end`. Returns the commit that ends it.
    fn tier_steps(
        &mut self,
        plan: &Plan,
        tier: &Tier,
        end: String,
        visit: &mut Visit<Run>,
    ) -> Walk<String> {
        let number = tier.number.to_string();
        let name = |rest: &str| format!("t{number}-{rest}");
        let tier_key = || ("TIER", number.clone());
        let plan_key = || ("PLAN_FILE", tier.source.name.clone());
        for entry in tier.entries.iter().filter(|entry| entry.kind == Kind::Unit) {
            let keys = vec![tier_key(), ("UNIT", entry.ident.clone()), plan_key()];
            visit(self, Step::new(name(&entry.ident), StepKind::Unit, keys))?;
        }
        let mut commits = Vec::new();
        let mut commit = |stream: &str| {
            let step = stream_commit(tier, stream);
            commits.push(step.ident.clone());
            step
        };
        visit(self, commit("implementation"))?;
        if tier.has_fixtures() {
            let keys = vec![tier_key(), plan_key()];
            visit(self, Step::new(name("fixtures"), StepKind::Fixtures, keys))?;
            visit(self, commit("fixtures"))?;
        }
        let output = self.interface_file(tier);
        let range = format!("{}..{}", self.start, self.last_commit());
        let keys = vec![tier_key(), ("RANGE", range), ("OUTPUT", output.clone())];
        let step = Step::new(name("interface"), StepKind::Interface, keys);
        visit(self, step.verified_by(Verify::File(output)))?;
        let interfaces: Vec<String> = plan.tiers[..tier.position]
            .iter()
            .map(|tier| self.interface_file(tier))
            .collect();
        let interfaces = || ("INTERFACES", interfaces.join(", "));
        let tests = name("tests");
        let fixtures = if self.core.passed(&tests) {
            Vec::new()
        } else {
            self.fixture_files()
        };
        let fixtures = ("FIXTURES", fixtures.join(", "));
        let keys = vec![tier_key(), plan_key(), interfaces(), fixtures];
        visit(self, Step::new(tests, StepKind::Tests, keys))?;
        for entry in &tier.entries {
            if entry.test_kind().as_deref() != Some("agent") {
                continue;
            }
            let output = format!("{}/agent-tests/{}.md", self.work_dir(), entry.ident);
            let keys = vec![
                ("TEST", entry.ident.clone()),
                plan_key(),
                interfaces(),
                ("OUTPUT", output),
            ];
            visit(
                self,
                Step::new(name(&entry.ident), StepKind::AgentTest, keys),
            )?;
        }
        visit(self, commit("tests"))?;

        let made = commits
            .iter()
            .filter_map(|ident| self.core.latest_row(ident))
            .rfind(|row| row.result == "ok");
        let Some(made) = made.map(|row| row.commit.clone()) else {
            return Ok(end);
        };
        let options = Checkpoint {
            focus: Some(FOCUS),
            floor: None,
            // No later tier builds on the last one.
            stop_undecided: tier.position != plan.tiers.len(),
        };
        let fixes = flow::checkpoint(self, &name("tier"), &end, options, visit)?;
        Ok(fixes.into_iter().next_back().unwrap_or(made))
    }

    fn human_tests(&self, plan: &Plan) -> Vec<String> {
        let mut lines = Vec::new();
        for entry in plan.tiers.iter().flat_map(|tier| &tier.entries) {
            if entry.test_kind().as_deref() != Some("human") {
                continue;
            }
            let text = entry.text();
            lines.push(text.split('\n').next().unwrap_or("").to_string());
            lines.push(String::new());
            for name in ["Setup", "Action", "Expected"] {
                let value = entry.field(name).map_or("", |field| field.value.trim());
                lines.push(format!("- **{name}.** {value}"));
            }
            lines.push(String::new());
        }
        lines.pop();
        lines
    }

    fn agent_tests(&self, plan: &Plan) -> String {
        let mut agents = Vec::new();
        for tier in &plan.tiers {
            for entry in &tier.entries {
                if entry.test_kind().as_deref() == Some("agent")
                    && self
                        .core
                        .passed(&format!("t{}-{}", tier.number, entry.ident))
                {
                    agents.push(format!("[{0}](agent-tests/{0}.md)", entry.ident));
                }
            }
        }
        if agents.is_empty() {
            "0 passed.".to_string()
        } else {
            format!("{} passed: {}", agents.len(), agents.join(", "))
        }
    }
}

impl Flow for Run {
    const COMMAND: &'static str = "skald implement-flow";
    const TITLE: &'static str = "Run";
    const HEADER_ORDER: &'static [&'static str] =
        &["Plan", "Spec", "Branch", "Tests", "Skills", "Status"];

    fn open(log_path: &str) -> Walk<Run> {
        let mut core = Core::open(log_path, Run::TITLE, Run::HEADER_ORDER, Run::COMMAND)?;
        core.log.hashes.get_or_insert_default();
        let work_dir = core.log_dir.clone();
        if !flow::is_safe(&work_dir) {
            return Err(fail(format!(
                "the run folder {work_dir} holds {}. Move the run to a path made of safe \
                 characters.",
                flow::safe_rule()
            )));
        }
        let plan_path = paths::join(&work_dir, &link_target(&core.log, "Plan")?);
        let mut spec = None;
        if core.log.header("Spec").is_some_and(|spec| spec != "None") {
            spec = Some(paths::join(&work_dir, &link_target(&core.log, "Spec")?));
        }
        let form = re!(r"^`([^`]+)` in `worktree/`, from `[^`]*` at `([0-9a-f]+)`$");
        let line = core.log.header("Branch").unwrap_or("");
        let Some(found) = form.captures(line) else {
            return Err(fail(format!(
                "the run log {log_path} has no Branch line in the form that {} init writes. \
                 Restore that line.",
                Run::COMMAND
            )));
        };
        let (branch, start) = (found[1].to_string(), found[2].to_string());
        let checked = [
            ("branch name", branch.as_str()),
            ("plan path", &plan_path),
            ("spec path", spec.as_deref().unwrap_or("")),
        ];
        flow::check_log_values(log_path, &checked, &format!("{} init", Run::COMMAND))?;
        Ok(Run {
            tree: flow::worktree_folder(&work_dir),
            reviews: flow::reviews_folder(&work_dir),
            core,
            plan_path,
            spec,
            branch,
            start,
            plan: OnceCell::new(),
        })
    }

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn tree(&self) -> &str {
        &self.tree
    }

    fn work_dir(&self) -> &str {
        &self.core.log_dir
    }

    fn reviews(&self) -> &str {
        &self.reviews
    }

    fn start(&self) -> &str {
        &self.start
    }

    fn spec(&self) -> Option<String> {
        self.spec.clone()
    }

    fn sequence(&mut self, visit: &mut Visit<Run>) -> Walk<()> {
        let log = self.core.log_file("probe.jsonl");
        visit(
            self,
            Step::new("probe", StepKind::Probe, vec![("LOG", log)]),
        )?;
        visit(
            self,
            Step::new("test-commands", StepKind::FindTests, Vec::new()),
        )?;
        let suite = tests_keys([self.core.suite()]);
        visit(
            self,
            Step::new("baseline", StepKind::RunTests, suite.clone()),
        )?;
        let plan = self.plan()?;
        let mut end = self.start.clone();
        for tier in &plan.tiers {
            end = self.tier_steps(&plan, tier, end, visit)?;
        }
        visit(self, Step::new("suite", StepKind::RunTests, suite))?;
        visit(self, flow::commit_step("suite-commit", "suite: test fixes"))?;
        let rounds: Vec<String> = (1..=flow::FINAL_ROUNDS)
            .map(|number| format!("final-r{number}"))
            .collect();
        let start = self.start.clone();
        flow::review_loop(self, &rounds, CHECK, &start, visit)
    }

    fn review_prompt(&self, label: &str, base: &str) -> String {
        format!(
            "/{} {} {base} --work-dir {} --spec {} --plan {} --label {label}",
            self.core.skill(Skill::Review),
            self.branch,
            self.work_dir(),
            self.spec.as_deref().unwrap_or("none"),
            self.plan_path
        )
    }

    /// Returns the file that holds the tier of a step ID that starts with `t<n>-`, else the plan.
    fn plan_file(&self, ident: &str) -> Walk<String> {
        if let Some(found) = re!(r"^t([0-9]+)-").captures(ident) {
            let wanted = number(&found[1]);
            let plan = self.plan()?;
            if let Some(tier) = plan.tiers.iter().find(|tier| tier.number == wanted) {
                return Ok(tier.source.name.clone());
            }
        }
        Ok(self.plan_path.clone())
    }

    fn resume_command(&self) -> String {
        format!("/implement-flow {}", self.plan_path)
    }

    fn final_batch(&self) -> Walk<String> {
        let plan = self.plan()?;
        let mut lines = vec![
            String::new(),
            format!("Branch `{}`, in `{}`.", self.branch, self.tree),
        ];
        flow::section(&mut lines, "Commits", flow::commit_lines(self, &self.tree)?);
        flow::section(
            &mut lines,
            "Review Rows Below Major",
            flow::rows_below_major(&self.core),
        );
        let tables = flow::review_tables(&self.core);
        flow::section(
            &mut lines,
            "Declined Issues",
            flow::declined_section(&tables),
        );
        let place = format!("in {}", self.tree);
        let issues = flow::final_check_issues(self, &tables, CHECK, &place);
        flow::section(&mut lines, "Final Check Issues", issues);
        let triages = self.core.log.rows.iter();
        let removed = triages
            .filter(|row| row.step.ends_with("-triage"))
            .flat_map(|row| row.values("REMOVED"))
            .map(|value| format!("- {value}"));
        flow::section(&mut lines, "Removed Test Cases", removed.collect());
        flow::section(&mut lines, "Human Tests", self.human_tests(&plan));
        flow::section(&mut lines, "Agent Tests", vec![self.agent_tests(&plan)]);
        let suites = ["baseline", "suite", "final-suite"];
        let last_suite = flow::last_suite_section(&self.core, &suites);
        flow::section(&mut lines, "Last Whole-Suite Run", last_suite);
        let costs = flow::costs_section(&self.core);
        flow::section(&mut lines, "Child Session Costs", costs);
        lines.extend(["", "Nothing was pushed or merged.", ""].map(String::from));
        Ok(lines.join("\n"))
    }

    /// Returns the fixtures extension of a tests step, or the tests step again once the extension
    /// passed.
    fn extend(&self, step: Step, row: usize) -> Walk<Found> {
        let tier = step.key("TIER").to_string();
        let request = self.core.log.rows[row].values("REASON").join("; ");
        let found = Step::new(
            format!("t{tier}-fixtures-extend"),
            StepKind::Fixtures,
            vec![
                ("TIER", tier),
                ("PLAN_FILE", step.key("PLAN_FILE").to_string()),
                ("REQUEST", request),
            ],
        );
        let tries = self.core.tries_after(&found.ident, row);
        let newest = tries.last().map(|index| &self.core.log.rows[*index]);
        if newest.is_some_and(|row| row.result == "ok") {
            return Ok(Found::Step(step));
        }
        flow::attempt(self, found, &tries)
    }
}

fn stream_commit(tier: &Tier, stream: &str) -> Step {
    let label = format!("t{}-{stream}", tier.number);
    flow::commit_step(
        &format!("{label}-commit"),
        &format!("{label}: {}", tier.title),
    )
}

fn digest(text: &str) -> String {
    hex_digest(&encode(text))[..12].to_string()
}

type Hashes = Vec<(String, String)>;

fn plan_hashes(plan: &Plan) -> Hashes {
    let header = [
        &plan.title,
        &plan.goal,
        &plan.spec_value,
        &plan.start_branch,
    ];
    let header = header.map(String::as_str).join("\n");
    let mut hashes = vec![("header".to_string(), digest(&header))];
    let mut tables: Vec<(u64, Vec<&str>)> = Vec::new();
    for (number, text) in &plan.table {
        match tables.iter_mut().find(|(known, _)| known == number) {
            Some((_, rows)) => rows.push(text),
            None => tables.push((*number, vec![text])),
        }
    }
    for (number, rows) in tables {
        hashes.push((format!("t{number}-table"), digest(&rows.join("\n"))));
    }
    for tier in &plan.tiers {
        for entry in &tier.entries {
            let name = format!("t{}-{}", tier.number, entry.ident);
            hashes.push((name, digest(&entry.text())));
        }
    }
    hashes
}

fn command_resume(args: &[String], output: &mut Output) -> Walk<i32> {
    let mut run = Run::open(&args[0])?;
    if run.core.complete() {
        output.print("RESULT=ok");
        return Ok(0);
    }
    let attempt = run.core.tries("resume").len() + 1;
    let hashes = plan_hashes(&*run.plan()?);
    let mut stop = check_worktree(&run)?;
    if stop.is_none() {
        stop = check_plan_changes(&run, &hashes)?;
    }
    if let Some(stop) = stop {
        let row = flow::record_stop(&mut run, &stop, attempt)?;
        flow::print_stop(&run.core.log.rows[row], output);
        return Ok(1);
    }
    let log = &mut run.core.log;
    log.hashes = Some(hashes);
    log.rows.push(Row::new("resume", attempt, "ok"));
    log.set_header("Status", "running");
    log.write()?;
    output.print("RESULT=ok");
    Ok(0)
}

/// Returns the stop of the first check of the worktree that fails: it is a git worktree, it is on
/// the run's branch, and its HEAD descends from the last recorded commit.
fn check_worktree(run: &Run) -> Walk<Option<Stop>> {
    let (tree, branch) = (&run.tree, &run.branch);
    let top = git(tree, &["rev-parse", "--show-toplevel"])?;
    if !top.ok() || paths::real(top.line()) != paths::real(tree) {
        return Ok(Some(Stop::resume(
            format!("the worktree {tree} is missing, or is not a git worktree"),
            tree,
            format!("Restore the git worktree of the branch {branch} at {tree}"),
        )));
    }
    let head = git(tree, &["symbolic-ref", "--quiet", "--short", "HEAD"])?;
    if !head.ok() || head.line() != branch {
        let on = if head.ok() {
            format!("the branch {}", head.line())
        } else {
            "no branch".to_string()
        };
        return Ok(Some(Stop::resume(
            format!("the worktree is on {on}, not on the run's branch {branch}"),
            tree,
            format!("In {tree}, check out the branch {branch}"),
        )));
    }
    let last = run.last_commit();
    if !git(tree, &["merge-base", "--is-ancestor", &last, "HEAD"])?.ok() {
        return Ok(Some(Stop::resume(
            format!("the worktree's HEAD does not descend from {last}, the last commit of the run"),
            tree,
            format!("In {tree}, reset the branch {branch} to {last} or to a commit after it"),
        )));
    }
    Ok(None)
}

/// The last one wins when a log repeats an entry.
fn digests(hashes: &[(String, String)]) -> HashMap<&str, &str> {
    hashes
        .iter()
        .map(|(key, digest)| (key.as_str(), digest.as_str()))
        .collect()
}

/// Returns the stop of a plan change that resume refuses: a changed header, a changed, added, or
/// removed entry of a stream that has a row, or a plan that check-plan rejects. The spec is never
/// hashed, so it may change freely.
fn check_plan_changes(run: &Run, new: &Hashes) -> Walk<Option<Stop>> {
    let old = run.core.log.hashes.as_deref().unwrap_or(&[]);
    // The last one wins when a log repeats an entry.
    let (old_digests, new_digests) = (digests(old), digests(new));
    let mut seen = HashSet::new();
    let mut changed: Vec<&str> = Vec::new();
    for (key, _) in old.iter().chain(new) {
        let key = key.as_str();
        if old_digests.get(key) != new_digests.get(key) && seen.insert(key) {
            changed.push(key);
        }
    }
    if changed.is_empty() {
        return Ok(None);
    }
    let revert = |change: &str| {
        format!(
            "In {}, revert the change to {change}, or plan the rest as a new plan whose start \
             branch is {}",
            run.plan_path, run.branch
        )
    };
    if changed.contains(&"header") {
        return Ok(Some(Stop::resume(
            "the header of the plan changed: its title, Goal, Spec, or Start branch",
            &run.plan_path,
            revert("the header"),
        )));
    }
    let started: Vec<&str> = changed
        .into_iter()
        .filter(|key| stream_started(run, key))
        .collect();
    if !started.is_empty() {
        let started = started.join(", ");
        return Ok(Some(Stop::resume(
            format!("the plan changed entries of streams that have started: {started}"),
            &run.plan_path,
            revert(&started),
        )));
    }
    let problems = plan_problems(&run.plan_path, &run.plan_path)?;
    if !problems.is_empty() {
        return Ok(Some(Stop::resume(
            format!(
                "{} finds problems in the changed plan: {}",
                check_plan::NAME,
                problems.join("; ")
            ),
            &run.plan_path,
            "Fix the problems in the plan, or revert the change",
        )));
    }
    Ok(None)
}

/// Tells whether a row belongs to the stream that owns the hash key `t<n>-table` or `t<n>-<ID>`. A
/// key of another shape counts as started. Once the log holds a suite row, every stream counts as
/// started, because a change then adds steps after the whole-suite run.
fn stream_started(run: &Run, key: &str) -> bool {
    let rows = &run.core.log.rows;
    let Some(found) = re!(r"^t([0-9]+)-(table|[UFT])").captures(key) else {
        return true;
    };
    if rows.iter().any(|row| row.step == "suite") {
        return true;
    }
    let prefix = format!("t{}-", &found[1]);
    let steps = match &found[2] {
        "table" | "U" => re!(r"^(U[0-9]+|implementation-.+)$"),
        "F" => re!(r"^fixtures(-.+)?$"),
        _ => re!(r"^(interface|tests(-.+)?|T[0-9]+(-.+)?)$"),
    };
    rows.iter()
        .filter_map(|row| row.step.strip_prefix(&prefix))
        .any(|step| steps.is_match(step))
}

/// Returns the problem lines that check-plan prints for the plan. `name` stands for the plan in an
/// error.
fn plan_problems(plan_path: &str, name: &str) -> Walk<Vec<String>> {
    let args = [plan_path.to_string()];
    let checked = capture(|output| check_plan::run(&args, output));
    match checked.code {
        0 | 1 => Ok(checked.output.stdout.lines().map(str::to_string).collect()),
        code => {
            let error = checked.output.stderr.trim().lines().next_back();
            let error = error.map_or(format!("exit {code}"), str::to_string);
            let error = error.strip_prefix("ERROR: ").unwrap_or(&error);
            Err(fail(format!(
                "{} cannot check {name}: {error}",
                check_plan::NAME
            )))
        }
    }
}

fn plan_date(plan_path: &str) -> Option<String> {
    let name = re!(r"^plan-([0-9]{4}-[0-9]{2}-[0-9]{2})\.md$");
    let found = name.captures(paths::basename(plan_path))?;
    Some(found[1].to_string())
}

/// What the checks of init found.
struct Start {
    plan: Plan,
    /// The path of the run log to write.
    log_path: String,
    root: String,
    commit: String,
}

/// Runs the checks of init that come before any change.
fn check_init(plan_arg: &str, plan_path: &str, branch: &str) -> Walk<Start> {
    let Some(date) = plan_date(plan_path) else {
        return refused(
            "the plan's file name must be plan-<YYYY-MM-DD>.md, as write-plan names it",
        );
    };
    let work_dir = paths::dirname(plan_path);
    let log_path = paths::join(work_dir, &format!("run-{date}.md"));
    if paths::is_present(&log_path) {
        return refused(format!(
            "the run log {log_path} exists. Resume that run with {} resume",
            Run::COMMAND
        ));
    }
    let problems = plan_problems(plan_path, plan_arg)?;
    if !problems.is_empty() {
        return refused(format!(
            "{} finds problems in the plan. Fix them:\n{}",
            check_plan::NAME,
            problems.join("\n")
        ));
    }
    let plan = plan::load(plan_path)?;
    let top = git(work_dir, &["rev-parse", "--show-toplevel"])?;
    if !top.ok() {
        return refused(format!(
            "the plan's folder {work_dir} is not inside a git repository"
        ));
    }
    let root = top.line().to_string();
    let commit = format!("{}^{{commit}}", plan.start_branch);
    let commit = git(&root, &["rev-parse", "--verify", "--quiet", &commit])?;
    if !commit.ok() {
        return refused(format!(
            "the start branch {} does not resolve to a commit. Fix the plan's Start branch line",
            plan.start_branch
        ));
    }
    if !git(&root, &["check-ref-format", "--branch", branch])?.ok() {
        return refused(format!("{branch} is not a valid branch name"));
    }
    let spec = plan::link_target(&plan.spec_value).map(|spec| paths::join(work_dir, spec));
    for (label, value) in [
        ("branch name", branch),
        ("plan path", plan_path),
        ("spec path", spec.as_deref().unwrap_or("")),
    ] {
        if !value.is_empty() && !flow::is_safe(value) {
            return refused(flow::unsafe_message(label, value, "Rename it"));
        }
    }
    let local = format!("refs/heads/{branch}");
    if git(&root, &["show-ref", "--verify", "--quiet", &local])?.ok() {
        return refused(format!(
            "the branch {branch} exists. Choose a new branch name"
        ));
    }
    let worktree = flow::worktree_folder(work_dir);
    if paths::is_present(&worktree) {
        return refused(format!(
            "{worktree} exists, so the folder may hold another run. Move the plan to a folder \
             without a worktree folder"
        ));
    }
    if let Some(link) = logs_symlink(work_dir)? {
        return refused(format!(
            "{link} is a symlink, so the run could write outside the work directory. Remove the \
             symlink, or move the plan to another folder"
        ));
    }
    Ok(Start {
        commit: commit.line().to_string(),
        plan,
        log_path,
        root,
    })
}

/// Returns the logs folder of `work_dir` if it is a symlink, or else the first symlink that it
/// directly holds.
fn logs_symlink(work_dir: &str) -> Walk<Option<String>> {
    let logs = flow::logs_folder(work_dir);
    if paths::os(&logs).is_symlink() {
        return Ok(Some(logs));
    }
    if !paths::is_dir(&logs) {
        return Ok(None);
    }
    let mut names = match paths::list(&logs) {
        Ok(names) => names,
        Err(err) => {
            return refused(format!(
                "{logs} cannot be listed: {}. Make it readable",
                paths::reason(&err)
            ));
        }
    };
    names.sort();
    Ok(names
        .iter()
        .map(|name| paths::join(&logs, name))
        .find(|path| paths::os(path).is_symlink()))
}

/// Appends the folder to the exclude file of the repository at `root`, so that git status in the
/// repository does not list it.
fn exclude(root: &str, folder: &str) -> Walk<()> {
    let path = git(root, &["rev-parse", "--git-path", "info/exclude"])?;
    let path = paths::join(root, path.line());
    let folder = paths::relative(&paths::real(folder), &paths::real(root));
    let append = || {
        fs::create_dir_all(paths::os(paths::dirname(&path)))?;
        let text = match fs::read(paths::os(&path)) {
            Ok(bytes) => decode(&bytes),
            Err(err) if err.kind() == io::ErrorKind::NotFound => String::new(),
            Err(err) => return Err(err),
        };
        let newline = if text.is_empty() || text.ends_with('\n') {
            ""
        } else {
            "\n"
        };
        let mut file = OpenOptions::new()
            .append(true)
            .create(true)
            .open(paths::os(&path))?;
        file.write_all(&encode(&format!("{newline}/{folder}/\n")))
    };
    append().map_err(|err| fail(format!("cannot update {path}: {}.", paths::reason(&err))))
}

fn command_init(args: &[String], output: &mut Output) -> Walk<i32> {
    let (plan_arg, branch) = (&args[0], &args[1]);
    if !plan_arg.starts_with('/') {
        // paths::current_dir answers "/" for a folder that it cannot read.
        std::env::current_dir().map_err(|err| {
            fail(format!(
                "the current folder is gone or cannot be read: {}.",
                paths::reason(&err)
            ))
        })?;
    }
    let plan_path = paths::absolute(plan_arg);
    let start = match check_init(plan_arg, &plan_path, branch) {
        Err(Halt::Refused(cause)) => {
            output.print(format!("init refuses {plan_arg}, because {cause}."));
            return Ok(1);
        }
        start => start?,
    };
    let (root, plan) = (&start.root, &start.plan);
    let work_dir = paths::dirname(&plan_path);
    let worktree = flow::worktree_folder(work_dir);
    let add = ["worktree", "add", "-b", branch, &worktree, &start.commit];
    let added = git(root, &add)?;
    if !added.ok() {
        return Err(fail(format!("git worktree add failed: {}", added.error())));
    }
    for folder in [worktree, flow::logs_folder(work_dir)] {
        if !git(root, &["check-ignore", "-q", &format!("{folder}/")])?.ok() {
            exclude(root, &folder)?;
        }
    }
    let name = paths::basename(&plan_path);
    let mut log = Log::new(start.log_path, Run::TITLE, Run::HEADER_ORDER, &plan.title);
    log.set_header("Plan", format!("[{name}]({name})"));
    log.set_header("Spec", plan.spec_value.as_str());
    log.set_header(
        "Branch",
        format!(
            "`{branch}` in `worktree/`, from `{}` at `{}`",
            plan.start_branch, start.commit
        ),
    );
    log.set_header("Status", "running");
    log.hashes = Some(plan_hashes(plan));
    log.write()?;
    output.print(format!("RUN_LOG={}", log.path));
    Ok(0)
}

fn usage() -> String {
    let command = Run::COMMAND;
    format!(
        "Usage:
  {command} init <plan> <branch>
  {command} resume <run-log>
  {command} next <run-log>
  {command} record <run-log> <step> <result>    reads the step's KEY: value lines on stdin
  {command} commit <run-log> <step>
  {command} batch <run-log>"
    )
}

pub fn run(args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let own = [
        Command {
            name: "init",
            arguments: Some((2, "the plan and the branch")),
            run: command_init,
        },
        Command {
            name: "resume",
            arguments: Some((1, "the run log")),
            run: command_resume,
        },
    ];
    flow::main::<Run>(&own, &usage(), args, output)
}
