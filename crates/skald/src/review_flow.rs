//! Owns the state of a run-review-flow run: the target, the base, the tree, the run log, and the
//! order of its steps.

use std::cell::OnceCell;
use std::fs;
use std::io::{self, BufRead};

use regex::Regex;

use crate::flow::{
    self, Command, Core, Flow, Halt, Log, Row, Skill, Step, StepKind, Stop, Visit, Walk, fail, git,
    git_or_fail, refused, tests_keys,
};
use crate::output::{Exit, Output};
use crate::paths;
use crate::text::{ascii, decode, number, re};

const LOG_NAME: &str = "run.md";

/// Returns the number and the target label of a run folder's name.
fn run_folder(name: &str) -> Option<(u64, &str)> {
    let (digits, label) = name.strip_prefix("run-")?.split_once('-')?;
    let is_number = !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit());
    (is_number && !label.is_empty()).then(|| (number(digits), label))
}

struct Run {
    core: Core,
    target: String,
    /// The target commit.
    start: String,
    base: String,
    merge_base: String,
    fix: bool,
    /// The option that passes the folder to the review child: `--work-dir` or `--base`.
    prompt_option: String,
    work_dir: String,
    repository: String,
    reviews_after: u64,
    label: String,
    in_place: bool,
    tree: String,
    reviews: String,
    spec: OnceCell<Option<String>>,
    /// What `finish` did to the worktree.
    worktree_result: String,
}

/// Returns the groups of the header line `label`, which MUST match `form`.
fn header_match(log: &Log, label: &str, form: &Regex) -> Walk<Vec<String>> {
    let Some(found) = form.captures(log.header(label).unwrap_or("")) else {
        return Err(fail(format!(
            "the run log {} has no {label} line in the form that {} start writes. Restore \
             that line.",
            log.path,
            Run::COMMAND
        )));
    };
    Ok(found
        .iter()
        .skip(1)
        .flatten()
        .map(|group| group.as_str().to_string())
        .collect())
}

impl Run {
    fn mode(&self) -> &'static str {
        if self.fix { "fix" } else { "review" }
    }

    fn short(&self, commit: &str) -> Walk<String> {
        git_or_fail(&self.repository, &["rev-parse", "--short", commit])
    }

    fn rounds(&self) -> Vec<String> {
        (1..=flow::FINAL_ROUNDS)
            .map(|number| format!("{}-r{number}", self.label))
            .collect()
    }

    fn check_label(&self) -> String {
        format!("{}-check", self.label)
    }

    /// Returns the absolute path of the spec that the report of the first recorded review names in
    /// its header.
    fn find_spec(&self) -> Option<String> {
        // Review-only mode has no step that reads the spec.
        if !self.fix {
            return None;
        }
        // prepare-review.sh writes the Spec path relative to the physical path of the review
        // directory.
        let review = self.core.recorded_reviews().into_iter().next()?;
        let folder = paths::real(&paths::join(&self.core.log_dir, &review));
        let lines = flow::review_lines(&folder, "report.md");
        let spec = header_spec(&lines)?;
        Some(paths::normalize(&paths::join(&folder, spec)))
    }
}

/// Returns the path of the Spec line in the header of a review report.
fn header_spec(lines: &[String]) -> Option<&str> {
    let mut header = lines.iter().take_while(|line| !line.starts_with("## "));
    header.find_map(|line| {
        let found = re!(r"^- \*\*Spec:\*\* `([^`]+)`$").captures(line)?;
        found.get(1).map(|path| path.as_str())
    })
}

impl Flow for Run {
    const COMMAND: &'static str = "skald run-review-flow";
    const TITLE: &'static str = "Review Run";
    const HEADER_ORDER: &'static [&'static str] = &[
        "Target",
        "Base",
        "Mode",
        "Tree",
        "Folder",
        "Repository",
        "Reviews after",
        "Tests",
        "Skills",
        "Status",
    ];

    fn open(log_path: &str) -> Walk<Run> {
        let core = Core::open(log_path, Run::TITLE, Run::HEADER_ORDER, Run::COMMAND)?;
        let log = &core.log;
        let target = header_match(log, "Target", re!(r"^`([^`]+)` at `([0-9a-f]+)`$"))?;
        let base = header_match(log, "Base", re!(r"^`([^`]+)`, merge-base `([0-9a-f]+)`$"))?;
        let fix = match log.header("Mode") {
            Some("fix") => true,
            Some("review") => false,
            _ => {
                return Err(fail(format!(
                    "the run log {log_path} has no Mode line that names review or fix. Restore \
                     the line that {} start wrote.",
                    Run::COMMAND
                )));
            }
        };
        let folder = header_match(log, "Folder", re!(r"^`(--work-dir|--base) ([^`]+)`$"))?;
        let repository = header_match(log, "Repository", re!(r"^`([^`]+)`$"))?;
        let after = header_match(log, "Reviews after", re!(r"^([0-9]+)$"))?;
        let Some((_, label)) = run_folder(paths::basename(&core.log_dir)) else {
            return Err(fail(format!(
                "the run log {log_path} is not in a run folder named run-<NN>-<target label>. \
                 Pass the RUN_LOG path that {} start printed.",
                Run::COMMAND
            )));
        };
        let tree_line = log.header("Tree").unwrap_or("");
        let in_place = re!(r"^in place, at `([^`]+)`$").captures(tree_line);
        let in_place = in_place.filter(|_| fix).map(|found| found[1].to_string());
        if !fix {
            let form = re!(r"^`worktree/`, detached at `([0-9a-f]+)`$");
            header_match(log, "Tree", form)?;
        } else if in_place.is_none() {
            header_match(log, "Tree", re!(r"^`worktree/` on `([^`]+)`$"))?;
        }
        let checked = [
            ("target name", target[0].as_str()),
            ("base name", &base[0]),
            ("folder path", &folder[1]),
            ("label", label),
            ("tree path", in_place.as_deref().unwrap_or("")),
        ];
        flow::check_log_values(log_path, &checked, &format!("{} start", Run::COMMAND))?;
        Ok(Run {
            target: target[0].clone(),
            start: target[1].clone(),
            base: base[0].clone(),
            merge_base: base[1].clone(),
            fix,
            prompt_option: folder[0].clone(),
            work_dir: folder[1].clone(),
            repository: repository[0].clone(),
            reviews_after: number(&after[0]),
            label: label.to_string(),
            in_place: in_place.is_some(),
            tree: in_place.unwrap_or_else(|| flow::worktree_folder(&core.log_dir)),
            reviews: paths::dirname(&core.log_dir).to_string(),
            spec: OnceCell::new(),
            worktree_result: String::new(),
            core,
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
        &self.work_dir
    }

    fn reviews(&self) -> &str {
        &self.reviews
    }

    fn reviews_after(&self) -> u64 {
        self.reviews_after
    }

    fn start(&self) -> &str {
        &self.start
    }

    fn spec(&self) -> Option<String> {
        self.spec.get_or_init(|| self.find_spec()).clone()
    }

    fn sequence(&mut self, visit: &mut Visit<Run>) -> Walk<()> {
        let log = self.core.log_file("probe.jsonl");
        visit(
            self,
            Step::new("probe", StepKind::Probe, vec![("LOG", log)]),
        )?;
        let rounds = self.rounds();
        let merge_base = self.merge_base.clone();
        if !self.fix {
            let label = &rounds[0];
            visit(
                self,
                flow::review_step(self, label, &merge_base, None, None)?,
            )?;
            let folder = self.core.review_folder(label);
            return visit(self, flow::validate_step(self, label, &folder)?);
        }
        visit(
            self,
            Step::new("test-commands", StepKind::FindTests, Vec::new()),
        )?;
        let suite = tests_keys([self.core.suite()]);
        visit(self, Step::new("baseline", StepKind::RunTests, suite))?;
        let check = self.check_label();
        flow::review_loop(self, &rounds, &check, &merge_base, visit)
    }

    fn review_prompt(&self, label: &str, base: &str) -> String {
        // A review-only prompt names the target commit, so that a branch that moves during the run
        // changes nothing.
        let target = if self.fix { &self.target } else { &self.start };
        format!(
            "/{} {target} {base} {} {} --label {label}",
            self.core.skill(Skill::Review),
            self.prompt_option,
            self.work_dir
        )
    }

    fn plan_file(&self, _ident: &str) -> Walk<String> {
        Ok("none".to_string())
    }

    fn resume_command(&self) -> String {
        let mut command = format!("/run-review-flow {}", self.target);
        if self.prompt_option == "--work-dir" {
            command.push_str(&format!(" --work-dir {}", self.work_dir));
        }
        command
    }

    /// Removes the run's worktree without force. A worktree that is already gone counts as removed.
    fn finish(&mut self) -> Walk<()> {
        self.worktree_result = if self.in_place {
            format!("None: the run ran in place at {}.", self.tree)
        } else if !paths::is_dir(&self.tree) {
            "Removed.".to_string()
        } else {
            let done = git(&self.repository, &["worktree", "remove", &self.tree])?;
            if done.ok() {
                "Removed.".to_string()
            } else {
                format!("Kept: {}.", done.error().trim_end_matches('.'))
            }
        };
        Ok(())
    }

    /// The issues that need the user come from the round reviews only, because the final check has
    /// its own section.
    fn final_batch(&self) -> Walk<String> {
        let tables = flow::review_tables(&self.core);
        let mut lines = vec![
            String::new(),
            format!(
                "Target `{}` at `{}`, base `{}`, merge-base `{}`.",
                self.target,
                self.short(&self.start)?,
                self.base,
                self.short(&self.merge_base)?
            ),
            format!("Tree: {}.", self.core.log.header("Tree").unwrap_or("")),
        ];
        flow::section(&mut lines, "Reviews", flow::reviews_section(&tables));
        if self.fix {
            // finish may have removed the tree, so git runs in the repository.
            flow::section(
                &mut lines,
                "Commits",
                flow::commit_lines(self, &self.repository)?,
            );
        }
        let label = self.check_label();
        let check = self.core.ok_value(&format!("{label}-review"), "REVIEW");
        let rounds = tables.iter().filter(|table| table.review != check);
        flow::section(
            &mut lines,
            "Issues That Need You",
            flow::issues_section(rounds),
        );
        if self.fix {
            flow::section(
                &mut lines,
                "Declined Issues",
                flow::declined_section(&tables),
            );
            let place = format!("on `{}`", self.target);
            let issues = flow::final_check_issues(self, &tables, &label, &place);
            flow::section(&mut lines, "Final Check Issues", issues);
            let suites = ["baseline", "final-suite"];
            let last_suite = flow::last_suite_section(&self.core, &suites);
            flow::section(&mut lines, "Last Whole-Suite Run", last_suite);
        }
        let costs = flow::costs_section(&self.core);
        flow::section(&mut lines, "Child Session Costs", costs);
        let worktree = vec![self.worktree_result.clone()];
        flow::section(&mut lines, "Worktree", worktree);
        if self.fix {
            lines.extend(["", "Nothing was pushed or merged."].map(String::from));
        }
        lines.push(String::new());
        Ok(lines.join("\n"))
    }
}

struct Options {
    target: Option<String>,
    base: Option<String>,
    /// `--work-dir` or `--folder`.
    option: String,
    folder: String,
    fetch: bool,
    fix: bool,
}

fn usage_error(message: impl AsRef<str>) -> Halt {
    fail(format!("{}.\n{}", message.as_ref(), usage()))
}

fn parse_start(args: &[String]) -> Walk<Options> {
    let mut positional: Vec<&String> = Vec::new();
    let mut folders: Vec<(&String, &String)> = Vec::new();
    let (mut fetch, mut fix) = (false, false);
    let mut rest = args.iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--work-dir" | "--folder" => {
                let folder = rest
                    .next()
                    .filter(|folder| !folder.is_empty() && !folder.starts_with('-'))
                    .ok_or_else(|| {
                        usage_error(format!("{} start {arg} needs a folder", Run::COMMAND))
                    })?;
                if folders.iter().any(|(option, _)| *option == arg) {
                    return Err(usage_error(format!(
                        "{} start takes {arg} once",
                        Run::COMMAND
                    )));
                }
                folders.push((arg, folder));
            }
            "--fetch" => fetch = true,
            "--fix" => fix = true,
            _ if arg.starts_with('-') => {
                return Err(usage_error(format!(
                    "{} start has no option {arg}",
                    Run::COMMAND
                )));
            }
            _ => positional.push(arg),
        }
    }
    if positional.len() > 2 {
        return Err(usage_error(format!(
            "{} start takes at most a target and a base, but got {} arguments",
            Run::COMMAND,
            positional.len()
        )));
    }
    let [(option, folder)] = folders[..] else {
        return Err(usage_error(format!(
            "{} start needs exactly one of --work-dir and --folder",
            Run::COMMAND
        )));
    };
    Ok(Options {
        target: positional.first().map(|name| name.to_string()),
        base: positional.get(1).map(|name| name.to_string()),
        option: option.clone(),
        folder: folder.clone(),
        fetch,
        fix,
    })
}

/// One tree of `git worktree list`.
struct Tree {
    path: String,
    /// The full ref of its branch.
    branch: Option<String>,
    /// Whether its folder is gone.
    prunable: bool,
}

/// Returns the trees of the repository, the main tree first.
fn worktrees(cwd: &str) -> Walk<Vec<Tree>> {
    let listed = git(cwd, &["worktree", "list", "--porcelain"])?;
    if !listed.ok() {
        return refused(format!(
            "git cannot list the worktrees of {cwd}: {}. Run start in the repository to review",
            listed.error()
        ));
    }
    let mut trees: Vec<Tree> = Vec::new();
    for line in listed.stdout.split('\n') {
        if let Some(path) = line.strip_prefix("worktree ") {
            trees.push(Tree {
                path: path.to_string(),
                branch: None,
                prunable: false,
            });
        } else if let Some(tree) = trees.last_mut() {
            if let Some(branch) = line.strip_prefix("branch ") {
                tree.branch = Some(branch.to_string());
            } else if line.starts_with("prunable") {
                tree.prunable = true;
            }
        }
    }
    if trees.is_empty() {
        return Err(fail(format!("git lists no worktree of {cwd}")));
    }
    Ok(trees)
}

fn is_ref(repository: &str, name: &str) -> Walk<bool> {
    let args = ["show-ref", "--verify", "--quiet", name];
    Ok(git(repository, &args)?.ok())
}

/// Returns the full ref of the local or remote branch called `name`.
fn branch_ref(repository: &str, name: &str) -> Walk<Option<String>> {
    for folder in ["refs/heads/", "refs/remotes/"] {
        let full = format!("{folder}{name}");
        if is_ref(repository, &full)? {
            return Ok(Some(full));
        }
    }
    Ok(None)
}

/// Returns the full hash of the commit that `name` names.
fn resolve(repository: &str, name: &str) -> Walk<Option<String>> {
    let commit = format!("{name}^{{commit}}");
    let done = git(repository, &["rev-parse", "--verify", "--quiet", &commit])?;
    Ok(done.ok().then(|| done.line().to_string()))
}

struct Target {
    /// A branch name as given, or the full hash of a commit, or the name as given when it names
    /// nothing.
    name: String,
    /// The full ref of the branch, or `None` for a commit.
    branch: Option<String>,
}

/// Returns the target that `given` names, else the current branch of `cwd`, else its HEAD commit.
/// Returns `None` when HEAD has no commit, or when `given` is empty.
fn find_target(cwd: &str, given: Option<&str>) -> Walk<Option<Target>> {
    let commit = |name: String| Target { name, branch: None };
    let Some(given) = given else {
        let head = git(cwd, &["symbolic-ref", "--quiet", "HEAD"])?;
        if !head.ok() {
            return Ok(resolve(cwd, "HEAD")?.map(commit));
        }
        let name = head.line();
        let name = name.strip_prefix("refs/heads/").unwrap_or(name).to_string();
        let branch = branch_ref(cwd, &name)?;
        return Ok(Some(Target { name, branch }));
    };
    if let Some(branch) = branch_ref(cwd, given)? {
        return Ok(Some(Target {
            name: given.to_string(),
            branch: Some(branch),
        }));
    }
    let name = resolve(cwd, given)?.unwrap_or_else(|| given.to_string());
    Ok((!name.is_empty()).then(|| commit(name)))
}

/// Returns the branch name in lower case, with each run of other characters than a-z and 0-9 as one
/// `-`, or `sha-<short hash>` for a commit.
fn target_label(repository: &str, target: &Target, commit: &str) -> Walk<String> {
    if target.branch.is_some() {
        let name = target.name.to_lowercase();
        let label = re!(r"[^a-z0-9]+").replace_all(&name, "-");
        let label = label.trim_matches('-');
        if !label.is_empty() {
            return Ok(label.to_string());
        }
    }
    let short = git_or_fail(repository, &["rev-parse", "--short", commit])?;
    Ok(format!("sha-{short}"))
}

fn check_safe(what: &str, value: &str) -> Walk<()> {
    if flow::is_safe(value) {
        return Ok(());
    }
    refused(flow::unsafe_message(
        what,
        value,
        "Rename it, or choose another",
    ))
}

/// Quotes `word` for a shell command, by the rule of Python's `shlex.quote`.
fn shell_quote(word: &str) -> String {
    if re!(r"^[A-Za-z0-9_@%+=:,./-]+$").is_match(word) {
        return word.to_string();
    }
    format!("'{}'", word.replace('\'', r#"'"'"'"#))
}

/// Tells whether `path` is `folder` or lies under it. Both MUST be real paths.
fn is_inside(path: &str, folder: &str) -> bool {
    let folder = folder.trim_end_matches('/');
    path.strip_prefix(folder)
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

/// Refuses a reviews folder inside a linked worktree, or inside the main tree where git does not
/// ignore it.
fn check_reviews_folder(reviews: &str, trees: &[Tree]) -> Walk<()> {
    let real_reviews = paths::real(reviews);
    for tree in &trees[1..] {
        if is_inside(&real_reviews, &paths::real(&tree.path)) {
            return refused(format!(
                "the reviews folder {reviews} is inside the linked worktree {}, so removing that \
                 worktree would remove the reviews. Pass --work-dir with a folder outside every \
                 linked worktree",
                tree.path
            ));
        }
    }
    let main = &trees[0].path;
    let real_main = paths::real(main);
    if !is_inside(&real_reviews, &real_main) {
        return Ok(());
    }
    let relative = paths::relative(&real_reviews, &real_main);
    let mut ignored = false;
    if relative != "." {
        let done = git(main, &["check-ignore", "-q", &format!("{relative}/")])?;
        if !matches!(done.code, Some(0 | 1)) {
            return Err(fail(format!(
                "git check-ignore failed in {main}: {}",
                done.error()
            )));
        }
        ignored = done.ok();
    }
    if ignored {
        return Ok(());
    }
    refused(format!(
        "the reviews folder {reviews} is inside the repository {main}, and git does not ignore \
         it. Make git ignore it, or pass --work-dir with a folder that git ignores or that is \
         outside the repository"
    ))
}

fn unusable(path: &str, err: &io::Error) -> Halt {
    fail(format!(
        "{path}: {}. Pass --work-dir or --folder with a folder you can read and write",
        paths::reason(err)
    ))
}

/// Returns the names in the reviews folder, or none when it does not exist.
fn review_names(reviews: &str) -> Walk<Vec<String>> {
    if !paths::is_dir(reviews) {
        return Ok(Vec::new());
    }
    paths::list(reviews).map_err(|err| unusable(reviews, &err))
}

/// Returns the run log of the highest-numbered run folder in `reviews` whose run log names the
/// target `name`.
fn find_run(reviews: &str, name: &str) -> Walk<Option<String>> {
    let mut found: Vec<(u64, String)> = Vec::new();
    for entry in review_names(reviews)? {
        let path = format!("{}/{LOG_NAME}", paths::join(reviews, &entry));
        if let Some((number, _)) = run_folder(&entry)
            && paths::is_file(&path)
        {
            found.push((number, path));
        }
    }
    found.sort();
    let title = format!("# {}: {name}", Run::TITLE);
    for (_, path) in found.into_iter().rev() {
        let mut line = Vec::new();
        fs::File::open(paths::os(&path))
            .and_then(|file| io::BufReader::new(file).read_until(b'\n', &mut line))
            .map_err(|err| unusable(&path, &err))?;
        let line = line.strip_suffix(b"\n").unwrap_or(&line);
        if decode(line) == title {
            return Ok(Some(path));
        }
    }
    Ok(None)
}

/// Returns the highest number among the folders of `reviews` that `number_of` accepts, or 0.
fn highest_number(reviews: &str, number_of: fn(&str) -> Option<u64>) -> Walk<u64> {
    let names = review_names(reviews)?;
    let numbers = names
        .iter()
        .filter(|name| paths::is_dir(&paths::join(reviews, name)))
        .filter_map(|name| number_of(name));
    Ok(numbers.max().unwrap_or(0))
}

fn print_start(run: &Run, resumed: &str, output: &mut Output) {
    output.print(format!("RUN_LOG={}", run.core.log.path));
    output.print(format!("MODE={}", run.mode()));
    output.print(format!("TREE={}", run.tree));
    output.print(format!("RESUMED={resumed}"));
}

/// Returns the stop of the first check that fails: the tree is a git tree; in review mode its HEAD
/// is the target commit, and in fix mode it is on the target branch; and its HEAD descends from the
/// last recorded commit.
fn check_tree(run: &Run) -> Walk<Option<Stop>> {
    let noun = if run.in_place { "tree" } else { "worktree" };
    let (tree, target) = (&run.tree, &run.target);
    let repository = shell_quote(&run.repository);
    let args = [
        "rev-parse",
        "--show-toplevel",
        "HEAD",
        "--symbolic-full-name",
        "HEAD",
    ];
    let parsed = git(tree, &args)?;
    let lines: Vec<&str> = parsed.stdout.split('\n').collect();
    if !parsed.ok() || lines.len() < 2 || paths::real(lines[0]) != paths::real(tree) {
        let restore = if run.in_place {
            format!("Restore the git tree {tree}, on the branch {target}")
        } else if run.fix {
            format!(
                "Restore the worktree with git -C {repository} worktree prune, then git -C \
                 {repository} worktree add {tree} {target}"
            )
        } else {
            format!(
                "Restore the worktree with git -C {repository} worktree add -f --detach {tree} {}",
                run.start
            )
        };
        return Ok(Some(Stop::resume(
            format!("the {noun} {tree} is missing, or is not a git {noun}"),
            tree,
            restore,
        )));
    }
    let head = lines[1].trim();
    if !run.fix && head != run.start {
        return Ok(Some(Stop::resume(
            format!(
                "the worktree's HEAD is {head}, not the target commit {}",
                run.start
            ),
            tree,
            format!("In {tree}, run git checkout --detach {}", run.start),
        )));
    }
    if run.fix {
        let on = lines.get(2).map_or("", |line| line.trim());
        if on != format!("refs/heads/{target}") {
            let on = if on.is_empty() || on == "HEAD" {
                "no branch".to_string()
            } else {
                format!(
                    "the branch {}",
                    on.strip_prefix("refs/heads/").unwrap_or(on)
                )
            };
            return Ok(Some(Stop::resume(
                format!("the {noun} {tree} is on {on}, not on the target branch {target}"),
                tree,
                format!("In {tree}, check out the branch {target}"),
            )));
        }
    }
    let last = run.last_commit();
    if last != head && !git(tree, &["merge-base", "--is-ancestor", &last, "HEAD"])?.ok() {
        let what_next = if run.fix {
            format!("In {tree}, reset the branch {target} to {last} or to a commit after it")
        } else {
            format!("In {tree}, check out {last}")
        };
        return Ok(Some(Stop::resume(
            format!("the {noun}'s HEAD does not descend from {last}, the last commit of the run"),
            tree,
            what_next,
        )));
    }
    Ok(None)
}

/// Resumes the unfinished run. Returns the exit code.
fn resume(mut run: Run, options: &Options, output: &mut Output) -> Walk<i32> {
    let folder = &run.core.log_dir;
    let against = format!(
        "the unfinished run {folder} reviews in {} mode against the base {}",
        run.mode(),
        run.base
    );
    if let Some(base) = options.base.as_ref().filter(|base| **base != run.base) {
        return refused(format!(
            "{against}, not {base}. Repeat the run's arguments to resume it, or delete the run \
             folder to start over"
        ));
    }
    if options.fix && !run.fix {
        return refused(format!(
            "{against}, and --fix asks for fix mode. Repeat the run's arguments, without --fix, \
             to resume it, or delete the run folder to start over"
        ));
    }
    let recorded = flow::reviews_folder(&run.work_dir);
    if paths::real(&recorded) != paths::real(&run.reviews) {
        return refused(format!(
            "the unfinished run was started in {recorded}, but its run folder {folder} is now in \
             {}, so the recorded folder is stale. Move the folder back to {}, or delete the run \
             folder to start over",
            run.reviews,
            paths::dirname(&recorded)
        ));
    }
    if options.fetch {
        output.warn("WARNING: --fetch has no effect on a resume, so start fetched nothing.");
    }
    // A run whose steps have all passed has only its completion left. The completion removes the
    // worktree first, so a run that crashed during it has no tree to check.
    if flow::current(&mut run, false)?.is_none() {
        print_start(&run, "yes", output);
        return Ok(0);
    }
    let attempt = run.core.tries("resume").len() + 1;
    if let Some(stop) = check_tree(&run)? {
        let row = flow::record_stop(&mut run, &stop, attempt)?;
        flow::print_stop(&run.core.log.rows[row], output);
        return Ok(1);
    }
    let log = &mut run.core.log;
    log.rows.push(Row::new("resume", attempt, "ok"));
    log.set_header("Status", "running");
    log.write()?;
    print_start(&run, "yes", output);
    Ok(0)
}

/// Refuses a target that is not a local branch.
fn check_branch(target: &Target, given: bool) -> Walk<()> {
    let name = &target.name;
    let start = "fix mode needs a local branch, but";
    match &target.branch {
        Some(branch) if branch.starts_with("refs/heads/") => Ok(()),
        Some(_) => refused(format!(
            "{start} the target {name} is a remote branch. Create a local branch from it, and \
             name that branch"
        )),
        None if given => refused(format!(
            "{start} the target {name} is a commit. Name a local branch"
        )),
        None => refused(format!(
            "{start} HEAD is detached at {name}. Name a local branch as the target"
        )),
    }
}

/// Returns the tree of a new fix run: the current tree when it holds the target branch, or `None`
/// for a new worktree when no tree holds it.
fn fix_tree(cwd: &str, target: &Target, trees: &[Tree]) -> Walk<Option<String>> {
    let name = &target.name;
    let Some(holder) = trees.iter().find(|tree| tree.branch == target.branch) else {
        return Ok(None);
    };
    let path = &holder.path;
    if holder.prunable {
        return refused(format!(
            "the target branch {name} is still registered to the tree {path}, which no longer \
             exists. Run git -C {} worktree prune, then start again",
            shell_quote(&trees[0].path)
        ));
    }
    let top = git(cwd, &["rev-parse", "--show-toplevel"])?;
    if !top.ok() {
        return refused(format!(
            "git cannot find the tree of {cwd}: {}. Run start in the tree that holds the target \
             branch",
            top.error()
        ));
    }
    if paths::real(top.line()) != paths::real(path) {
        return refused(format!(
            "the target branch {name} is checked out in another tree, {path}. Run start in that \
             tree, or check out another branch there"
        ));
    }
    check_safe("tree path", path)?;
    let status = git(path, &["status", "--porcelain", "--untracked-files=normal"])?;
    if !status.ok() {
        return Err(fail(format!(
            "git status failed in {path}: {}",
            status.error()
        )));
    }
    if !status.line().is_empty() {
        return refused(format!(
            "the current tree {path} holds the target branch {name}, and it has uncommitted \
             changes or untracked files that git does not ignore. A run in place commits every \
             such change, so commit or stash them, or make git ignore them"
        ));
    }
    Ok(Some(path.clone()))
}

/// What a new run starts from.
struct NewRun {
    target: Target,
    commit: String,
    base: String,
    merge_base: String,
    /// The tree of a fix run in place.
    in_place: Option<String>,
}

/// Runs the checks of a new run that come before any change.
fn check_new(
    cwd: &str,
    target: Option<Target>,
    trees: &[Tree],
    reviews: &str,
    options: &Options,
) -> Walk<NewRun> {
    let repository = &trees[0].path;
    let Some(target) = target else {
        return refused("HEAD has no commit. Name the target");
    };
    let name = &target.name;
    let Some(commit) = resolve(repository, target.branch.as_ref().unwrap_or(name))? else {
        return refused(format!(
            "the target {name} does not resolve to a commit. Check the name, or fetch the branch"
        ));
    };
    if options.fix {
        check_branch(&target, options.target.is_some())?;
    }
    let (base, base_ref) = match &options.base {
        Some(base) => (base.clone(), branch_ref(cwd, base)?),
        None => {
            let mut found = None;
            for name in ["main", "master"] {
                let full = format!("refs/heads/{name}");
                if is_ref(repository, &full)? {
                    found = Some((name.to_string(), Some(full)));
                    break;
                }
            }
            match found {
                Some(found) => found,
                None => {
                    return refused(
                        "the repository has neither a main nor a master branch. Name the base",
                    );
                }
            }
        }
    };
    check_safe("base name", &base)?;
    let Some(base_commit) = resolve(cwd, base_ref.as_ref().unwrap_or(&base))? else {
        return refused(format!(
            "the base {base} does not resolve to a commit. Check the name, or fetch the branch"
        ));
    };
    let merge_base = git(repository, &["merge-base", &commit, &base_commit])?;
    if !merge_base.ok() {
        return refused(format!(
            "the target {name} and the base {base} share no ancestor. Name a base that shares \
             history with the target"
        ));
    }
    check_reviews_folder(reviews, trees)?;
    let in_place = if options.fix {
        fix_tree(cwd, &target, trees)?
    } else {
        None
    };
    Ok(NewRun {
        merge_base: merge_base.line().to_string(),
        target,
        commit,
        base,
        in_place,
    })
}

/// Warns when the diff of the target touches files that Claude Code loads from the working folder,
/// or when that check cannot run.
fn warn_on_config(repository: &str, new: &NewRun, output: &mut Output) -> Walk<()> {
    let args = ["diff", "--name-only", "-z", &new.merge_base, &new.commit];
    let diff = git(repository, &args)?;
    if !diff.ok() {
        output.warn(format!(
            "WARNING: the configuration check could not run, because git diff failed: {}. Child \
             sessions load the target's Claude Code configuration without a trust check",
            diff.error()
        ));
        return Ok(());
    }
    let touched: Vec<String> = diff
        .stdout
        .split('\0')
        .filter(|path| {
            // U+017F is the only character that a case-insensitive file system folds to a letter of
            // these names and that to_lowercase keeps.
            let path = path.to_lowercase().replace('\u{17f}', "s");
            let name = paths::basename(&path);
            path.split('/').any(|part| part == ".claude")
                || matches!(name, "claude.md" | "claude.local.md" | ".mcp.json")
        })
        .map(ascii)
        .collect();
    if !touched.is_empty() {
        output.warn(format!(
            "WARNING: the target changes Claude Code configuration files, {}. Child sessions load \
             them from the run's tree without a trust check",
            touched.join(", ")
        ));
    }
    Ok(())
}

/// Creates the next numbered run folder of the label, with its logs folder.
fn make_run_folder(reviews: &str, label: &str) -> Walk<String> {
    paths::make_dirs(reviews).map_err(|(path, err)| unusable(&path, &err))?;
    let mut number = highest_number(reviews, |name| Some(run_folder(name)?.0))? + 1;
    let folder = loop {
        let folder = paths::join(reviews, &format!("run-{number:02}-{label}"));
        match fs::create_dir(paths::os(&folder)) {
            Ok(()) => break folder,
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => number += 1,
            Err(err) => return Err(unusable(&folder, &err)),
        }
    };
    let logs = flow::logs_folder(&folder);
    fs::create_dir(paths::os(&logs)).map_err(|err| unusable(&logs, &err))?;
    Ok(folder)
}

/// Creates the run folder, its worktree unless the run is in place, and its run log.
fn create(repository: &str, new: &NewRun, reviews: &str, options: &Options) -> Walk<Run> {
    let (name, commit) = (&new.target.name, &new.commit);
    let label = target_label(repository, &new.target, commit)?;
    let folder = make_run_folder(reviews, &label)?;
    let tree = flow::worktree_folder(&folder);
    let (tree_line, add_args) = if !options.fix {
        (
            format!("`worktree/`, detached at `{commit}`"),
            Some(vec!["--detach", &tree, commit]),
        )
    } else if let Some(in_place) = &new.in_place {
        (format!("in place, at `{in_place}`"), None)
    } else {
        (
            format!("`worktree/` on `{name}`"),
            Some(vec![tree.as_str(), name]),
        )
    };
    if let Some(args) = add_args {
        let add = [vec!["worktree", "add", "--quiet"], args].concat();
        let added = git(repository, &add)?;
        if !added.ok() {
            let _ = fs::remove_dir_all(paths::os(&folder));
            return Err(fail(format!(
                "git worktree add failed: {}. Fix the cause that git names, then run start again",
                added.error()
            )));
        }
    }
    let path = paths::join(&folder, LOG_NAME);
    let mut log = Log::new(path.clone(), Run::TITLE, Run::HEADER_ORDER, name);
    let prompt_option = if options.option == "--folder" {
        "--base"
    } else {
        "--work-dir"
    };
    let after = highest_number(reviews, flow::leading_number)?;
    log.set_header("Target", format!("`{name}` at `{commit}`"));
    log.set_header(
        "Base",
        format!("`{}`, merge-base `{}`", new.base, new.merge_base),
    );
    log.set_header("Mode", if options.fix { "fix" } else { "review" });
    log.set_header("Tree", tree_line);
    log.set_header("Folder", format!("`{prompt_option} {}`", options.folder));
    log.set_header("Repository", format!("`{repository}`"));
    log.set_header("Reviews after", format!("{after:02}"));
    log.set_header("Status", "running");
    log.write()?;
    Run::open(&path)
}

/// Resumes the newest unfinished run of the target in the reviews folder, or starts a new one.
fn command_start(args: &[String], output: &mut Output) -> Walk<i32> {
    let mut options = parse_start(args)?;
    // paths::current_dir answers "/" for a folder that it cannot read.
    std::env::current_dir().map_err(|err| {
        fail(format!(
            "the current folder is gone or cannot be read: {}.",
            paths::reason(&err)
        ))
    })?;
    options.folder = paths::absolute(&options.folder);
    let cwd = paths::current_dir();
    check_safe("folder path", &options.folder)?;
    let trees = worktrees(&cwd)?;
    let repository = &trees[0].path;
    let reviews = flow::reviews_folder(&options.folder);
    let mut target = find_target(&cwd, options.target.as_deref())?;
    if let Some(target) = &target {
        check_safe("target name", &target.name)?;
        if let Some(path) = find_run(&reviews, &target.name)? {
            let run = Run::open(&path)?;
            if !run.core.complete() {
                return resume(run, &options, output);
            }
        }
    }
    if options.fetch {
        let fetched = git(repository, &["fetch", "--quiet", "--all"])?;
        if !fetched.ok() {
            output.warn(format!(
                "WARNING: git fetch --all failed, so the run uses the local refs: {}",
                fetched.error()
            ));
        }
        target = find_target(&cwd, options.target.as_deref())?;
        if let Some(target) = &target {
            check_safe("target name", &target.name)?;
        }
    }
    let new = check_new(&cwd, target, &trees, &reviews, &options)?;
    warn_on_config(repository, &new, output)?;
    let run = create(repository, &new, &reviews, &options)?;
    print_start(&run, "no", output);
    Ok(0)
}

fn usage() -> String {
    let command = Run::COMMAND;
    format!(
        "Usage:
  {command} start [<target>] [<base>] [--fix] (--work-dir <dir> | --folder <dir>) [--fetch]
  {command} next <run-log>
  {command} record <run-log> <step> <result>    reads the step's KEY: value lines on stdin
  {command} commit <run-log> <step>
  {command} batch <run-log>"
    )
}

pub fn run(args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let own = [Command {
        name: "start",
        arguments: None,
        run: command_start,
    }];
    flow::main::<Run>(&own, &usage(), args, output)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn header_spec_reads_the_line_that_prepare_review_writes() {
        let script = include_str!("../../../skills/deep-review/scripts/prepare-review.sh");
        let start = script.find("header_path() {").expect("header_path");
        let end = start
            + script[start..]
                .find("\n}\n")
                .expect("the end of header_path")
            + 3;
        let line = script
            .lines()
            .find(|line| line.starts_with("echo \"- **Spec:** "))
            .expect("the Spec line");
        let program = format!(
            "relative_to() {{ echo ../spec.md; }}\nSPEC_PATH=/spec.md\nREVIEW_DIR=/review\n{}{line}",
            &script[start..end]
        );
        let done = std::process::Command::new("bash")
            .args(["-c", &program])
            .output()
            .expect("bash runs");
        let written = String::from_utf8(done.stdout).expect("UTF-8 output");
        let lines: Vec<String> = written.lines().map(str::to_string).collect();
        assert_eq!(header_spec(&lines), Some("../spec.md"), "{written}");
    }
}
