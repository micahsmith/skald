#!/usr/bin/env python3
"""Owns the state of a run-review-flow run: the target, the base, the tree, the run log, and the
order of its steps. The rows of the run log are the only state, so each command replays them.

Exit codes: 0 done, 1 refused with the reason on stdout, 2 cannot run with one ERROR: line on
stderr.
"""

import sys

if sys.version_info < (3, 11):
    sys.stderr.write(
        f"ERROR: run.py needs Python 3.11 or later, but python3 is "
        f"{sys.version_info[0]}.{sys.version_info[1]}.{sys.version_info[2]}. "
        "Install a newer python3.\n"
    )
    sys.exit(2)

sys.dont_write_bytecode = True

import functools
import os
import re
import shutil

import flow
from flow import Log, Refused, Row, Step, Stop, fail, git, git_or_fail

USAGE = """Usage:
  run.py start [<target>] [<base>] [--fix] (--work-dir <dir> | --folder <dir>) [--fetch]
  run.py next <run-log>
  run.py record <run-log> <step> <result>    reads the step's KEY: value lines on stdin
  run.py commit <run-log> <step>
  run.py batch <run-log>"""
LOG_NAME = "run.md"
RUN_FOLDER = re.compile(r"^run-(\d+)-(.+)$")
REVIEW_FOLDER = re.compile(r"^(\d+)-.+$")
TARGET_LINE = re.compile(r"^`([^`]+)` at `([0-9a-f]+)`$")
BASE_LINE = re.compile(r"^`([^`]+)`, merge-base `([0-9a-f]+)`$")
DETACHED_LINE = re.compile(r"^`worktree/`, detached at `([0-9a-f]+)`$")
ON_BRANCH_LINE = re.compile(r"^`worktree/` on `([^`]+)`$")
IN_PLACE_LINE = re.compile(r"^in place, at `([^`]+)`$")
FOLDER_LINE = re.compile(r"^`(--work-dir|--base) ([^`]+)`$")
REPOSITORY_LINE = re.compile(r"^`([^`]+)`$")
REVIEWS_AFTER_LINE = re.compile(r"^(\d+)$")
SPEC_LINE = re.compile(r"^- \*\*Spec:\*\* `([^`]+)`$")
PROMPT_OPTIONS = {"--work-dir": "--work-dir", "--folder": "--base"}
MODES = ("review", "fix")
WHOLE_SUITE = ("baseline", "final-suite")


class Run(flow.Run):
    """A run log of run-review-flow, and the replay state of its rows."""

    TITLE = "Review Run"
    HEADER_ORDER = ("Target", "Base", "Mode", "Tree", "Folder", "Repository", "Reviews after",
                    "Tests", "Skills", "Status")

    def __init__(self, log_path):
        super().__init__(log_path)
        self.target, self.start = header_match(self.log, "Target", TARGET_LINE)
        self.base, self.merge_base = header_match(self.log, "Base", BASE_LINE)
        self.mode = self.log.header.get("Mode")
        if self.mode not in MODES:
            fail(f"the run log {log_path} has no Mode line that names review or fix. Restore the "
                 "line that run.py start wrote.")
        self.prompt_option, self.work_dir = header_match(self.log, "Folder", FOLDER_LINE)
        self.repository = header_match(self.log, "Repository", REPOSITORY_LINE)[0]
        self.reviews_after = int(header_match(self.log, "Reviews after", REVIEWS_AFTER_LINE)[0])
        folder = RUN_FOLDER.match(os.path.basename(self.log_dir))
        if not folder:
            fail(f"the run log {log_path} is not in a run folder named run-<NN>-<target label>. "
                 "Pass the RUN_LOG path that run.py start printed.")
        self.label = folder.group(2)
        place = None
        if self.mode == "review":
            header_match(self.log, "Tree", DETACHED_LINE)
        else:
            place = IN_PLACE_LINE.match(self.log.header.get("Tree", ""))
            if not place:
                header_match(self.log, "Tree", ON_BRANCH_LINE)
        self.in_place = bool(place)
        self.tree = place.group(1) if place else os.path.join(self.log_dir, "worktree")
        checked = [("target name", self.target), ("base name", self.base),
                   ("folder path", self.work_dir), ("label", self.label)]
        if place:
            checked.append(("tree path", self.tree))
        for what, value in checked:
            if not flow.SAFE_PROMPT_TEXT.match(value):
                fail(f"the run log {log_path} holds a {what} with a character outside letters, "
                     "digits, and . / _ @ + -. The shell would expand or split it in the child "
                     "step's prompt. Restore the value that run.py start wrote.")
        self.reviews = os.path.dirname(self.log_dir)
        self.rounds = [f"{self.label}-r{number}" for number in range(1, flow.FINAL_ROUNDS + 1)]
        self.check_label = self.label + "-check"

    @functools.cached_property
    def spec(self):
        """Returns the absolute path of the spec that the report of the first recorded review
        names in its header, or None. Review-only mode has no step that reads it."""
        if self.mode == "review":
            return None
        reviews = flow.recorded_reviews(self)
        if not reviews:
            return None
        # prepare-review.sh writes the Spec path relative to the physical path of the review
        # directory. test_header_is_read_by_run_review_flow in tests/test-prepare-review.sh keeps
        # SPEC_LINE in step with that header.
        folder = os.path.realpath(os.path.join(self.log_dir, reviews[0]))
        for line in flow.review_lines(folder, "report.md"):
            if line.startswith("## "):
                break
            match = SPEC_LINE.match(line)
            if match:
                return os.path.normpath(os.path.join(folder, match.group(1)))
        return None

    def sequence(self):
        yield Step("probe", "probe", [("LOG", flow.log_file(self, "probe.jsonl"))])
        if self.mode == "review":
            label = self.rounds[0]
            yield flow.review_step(self, label, self.merge_base, None)
            yield flow.validate_step(self, label, flow.review_folder(self, label))
            return
        yield Step("test-commands", "find-tests")
        yield Step("baseline", "run-tests", [("TESTS", self.suite)])
        yield from flow.loop(self, self.rounds, self.check_label, self.merge_base)

    def review_prompt(self, label, base, floor):
        # A review-only prompt names the target commit, so that a branch that moves during the run
        # changes nothing.
        target = self.target if self.mode == "fix" else self.start
        prompt = (f"/{self.skill_names[0]} {target} {base} {self.prompt_option} "
                  f"{self.work_dir} --label {label}")
        if floor:
            prompt += " --min-sev " + floor
        return prompt + " --no-fetch"

    def plan_file(self, ident):
        return "none"

    def resume_command(self):
        command = f"/run-review-flow {self.target}"
        if self.prompt_option == "--work-dir":
            command += f" --work-dir {self.work_dir}"
        return command

    def finish(self):
        if self.in_place:
            self.worktree_result = f"None: the run ran in place at {self.tree}."
        else:
            self.worktree_result = remove_worktree(self)

    def final_batch(self):
        """Returns the batch, whose Worktree section tells what finish did to the worktree. The
        issues that need the user come from the round reviews only, because the final check has
        its own section."""
        fix = self.mode == "fix"
        tables = flow.review_tables(self, flow.recorded_reviews(self))
        lines = ["", f"Target `{self.target}` at `{short(self, self.start)}`, base `{self.base}`, "
                     f"merge-base `{short(self, self.merge_base)}`.",
                 f"Tree: {self.log.header['Tree']}."]
        lines += ["", "### Reviews", ""] + flow.reviews_section(tables)
        if fix:
            # finish may have removed the tree, so git runs in the repository.
            log = git_or_fail(self.repository, "log", "--reverse", "--format=- `%h` %s",
                              f"{self.start}..{self.last_commit()}")
            lines += ["", "### Commits", ""] + (log.splitlines() or ["None."])
        check = self.newest_ok(self.check_label + "-review").value("REVIEW")
        rounds = [table for table in tables if table[0] != check]
        lines += ["", "### Issues That Need You", ""] + flow.issues_section(rounds)
        if fix:
            checked = next((table[1] for table in tables if table[0] == check), None)
            lines += ["", "### Final Check Issues", ""] + flow.final_check_issues(
                self, self.check_label, f"on `{self.target}`", checked)
            lines += flow.last_suite_section(self, WHOLE_SUITE)
        lines += ["", "### Worktree", "", self.worktree_result]
        if fix:
            lines += ["", "Nothing was pushed or merged."]
        return "\n".join(lines) + "\n"


def header_match(log, label, pattern):
    """Returns the groups of the header line label, which MUST match pattern."""
    match = pattern.match(log.header.get(label, ""))
    if not match:
        fail(f"the run log {log.path} has no {label} line in the form that run.py start writes. "
             "Restore that line.")
    return match.groups()


def short(run, commit):
    return git_or_fail(run.repository, "rev-parse", "--short", commit)


def remove_worktree(run):
    """Removes the run's worktree without force, from the repository. Returns the text of the
    batch's Worktree section. A worktree that is already gone counts as removed."""
    if not os.path.isdir(run.tree):
        return "Removed."
    done = git(run.repository, "worktree", "remove", run.tree)
    if done.returncode != 0:
        return f"Kept: {' '.join(done.stderr.split()).rstrip('.')}."
    return "Removed."


def usage_error(message):
    sys.stderr.write(f"ERROR: {message}.\n{USAGE}\n")
    sys.exit(2)


def parse_start(args):
    """Returns the target or None, the base or None, the folder option (--work-dir or --folder), its
    folder, whether --fetch was given, and whether --fix was given. Exits 2 on a usage error."""
    positional = []
    folders = {}
    fetch = False
    fix = False
    index = 0
    while index < len(args):
        arg = args[index]
        if arg in PROMPT_OPTIONS:
            if index + 1 == len(args) or not args[index + 1] or args[index + 1].startswith("-"):
                usage_error(f"run.py start {arg} needs a folder")
            if arg in folders:
                usage_error(f"run.py start takes {arg} once")
            folders[arg] = args[index + 1]
            index += 2
            continue
        if arg == "--fetch":
            fetch = True
        elif arg == "--fix":
            fix = True
        elif arg.startswith("-"):
            usage_error(f"run.py start has no option {arg}")
        else:
            positional.append(arg)
        index += 1
    if len(positional) > 2:
        usage_error(f"run.py start takes at most a target and a base, but got {len(positional)} "
                    "arguments")
    if len(folders) != 1:
        usage_error("run.py start needs exactly one of --work-dir and --folder")
    option, folder = next(iter(folders.items()))
    positional += [None] * (2 - len(positional))
    return positional[0], positional[1], option, folder, fetch, fix


def reviews_folder(folder):
    """Returns the reviews folder of the folder of --work-dir or --folder, which prepare-review.sh
    places the same way."""
    return folder if os.path.basename(folder) == "reviews" else os.path.join(folder, "reviews")


def worktrees(cwd):
    """Returns a (path, branch ref or None, prunable) triple for each tree of git worktree list,
    the main tree first. A prunable tree is one whose folder is gone. Raises Refused outside a git repository."""
    listed = git(cwd, "worktree", "list", "--porcelain")
    if listed.returncode != 0:
        raise Refused(f"git cannot list the worktrees of {cwd}: {' '.join(listed.stderr.split())}. "
                      "Run start in the repository to review")
    trees = []
    for line in listed.stdout.split("\n"):
        if line.startswith("worktree "):
            trees.append([line[len("worktree "):], None, False])
        elif line.startswith("branch ") and trees:
            trees[-1][1] = line[len("branch "):]
        elif line.startswith("prunable") and trees:
            trees[-1][2] = True
    return trees


def branch_ref(repository, name):
    """Returns the full ref of the local or remote branch called name, or None."""
    for ref in ("refs/heads/" + name, "refs/remotes/" + name):
        if git(repository, "show-ref", "--verify", "--quiet", ref).returncode == 0:
            return ref
    return None


def resolve(repository, name):
    """Returns the full hash of the commit that name names, or None."""
    done = git(repository, "rev-parse", "--verify", "--quiet", name + "^{commit}")
    return done.stdout.strip() if done.returncode == 0 else None


def target_name(cwd, repository, given):
    """Returns the target name and the full ref of its branch, or None for a commit. The name is a
    branch name as given, else the full hash of a commit. Without given, the target is the current
    branch of cwd, else its HEAD commit. The name is given when it names nothing, and None when HEAD
    has no commit."""
    if given is None:
        branch = git(cwd, "symbolic-ref", "--quiet", "HEAD")
        if branch.returncode == 0:
            name = re.sub(r"^refs/heads/", "", branch.stdout.strip())
            return name, branch_ref(cwd, name)
        return resolve(cwd, "HEAD"), None
    ref = branch_ref(cwd, given)
    if ref:
        return given, ref
    return resolve(cwd, given) or given, None


def target_label(repository, name, ref, commit):
    """Returns the target label: the branch name in lower case, with each run of other
    characters than a-z and 0-9 as one -, else sha-<short hash> for a commit. ref is the branch
    ref of name, or None."""
    label = ""
    if ref:
        label = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
    return label or "sha-" + git_or_fail(repository, "rev-parse", "--short", commit)


def check_safe(what, value):
    if not flow.SAFE_PROMPT_TEXT.match(value):
        raise Refused(f"the {what} {value} holds a character outside letters, digits, and . / _ @ "
                      "+ -. The shell would expand or split it in the child step's prompt. Rename "
                      "it, or choose another")


def inside(path, folder):
    """Tells whether path is folder or lies under it. Both MUST be real paths."""
    return path == folder or path.startswith(folder.rstrip(os.sep) + os.sep)


def check_reviews_folder(reviews, trees):
    """Raises Refused when the reviews folder is inside a linked worktree, or inside the
    main tree, where git does not ignore it. trees comes from worktrees."""
    real_reviews = os.path.realpath(reviews)
    for tree, _, _ in trees[1:]:
        if inside(real_reviews, os.path.realpath(tree)):
            raise Refused(f"the reviews folder {reviews} is inside the linked worktree {tree}, so "
                          "removing that worktree would remove the reviews. Pass --work-dir with a "
                          "folder outside every linked worktree")
    main = trees[0][0]
    real_main = os.path.realpath(main)
    if not inside(real_reviews, real_main):
        return
    relative = os.path.relpath(real_reviews, real_main)
    ignored = git(main, "check-ignore", "-q", relative + "/") if relative != "." else None
    if ignored is not None and ignored.returncode not in (0, 1):
        fail(f"git check-ignore failed in {main}: {' '.join(ignored.stderr.split())}")
    if ignored is None or ignored.returncode == 1:
        raise Refused(f"the reviews folder {reviews} is inside the repository {main}, and git "
                      "does not ignore it. Make git ignore it, or pass --work-dir with a folder "
                      "that git ignores or that is outside the repository")


def unusable(error, path):
    fail(f"{error.filename or path}: {error.strerror}. Pass --work-dir or --folder with a folder "
         "you can read and write")


def find_run(reviews, name):
    """Returns the run log of the highest-numbered run folder in reviews whose run log names the
    target name, or None."""
    found = []
    try:
        for entry in os.listdir(reviews) if os.path.isdir(reviews) else []:
            match = RUN_FOLDER.match(entry)
            path = os.path.join(reviews, entry, LOG_NAME)
            if match and os.path.isfile(path):
                found.append((int(match.group(1)), path))
        for _, path in sorted(found, reverse=True):
            if log_title(path) == name:
                return path
    except OSError as error:
        unusable(error, reviews)
    return None


def log_title(path):
    with open(path, **flow.ENCODING) as handle:
        line = handle.readline().rstrip("\n")
    prefix = f"# {Run.TITLE}: "
    return line[len(prefix):] if line.startswith(prefix) else None


def next_number(reviews):
    numbers = [int(match.group(1)) for match in map(RUN_FOLDER.match, os.listdir(reviews))
               if match and os.path.isdir(os.path.join(reviews, match.group(0)))]
    return max(numbers, default=0) + 1


def print_start(run, resumed):
    print("RUN_LOG=" + run.log.path)
    print("MODE=" + run.mode)
    print("TREE=" + run.tree)
    print("RESUMED=" + resumed)


def resume_stop(reason, detail, what_next):
    return Stop("resume", "resume: " + reason, detail, what_next, "resume")


def check_tree(run):
    """Returns the Stop of the first check that fails, else None. The checks: the tree is a git
    tree; in review mode its HEAD is the target commit, and in fix mode it is on the target branch;
    and its HEAD descends from the last recorded commit."""
    noun = "tree" if run.in_place else "worktree"
    parsed = git(run.tree, "rev-parse", "--show-toplevel", "HEAD", "--symbolic-full-name", "HEAD")
    lines = parsed.stdout.split("\n") if parsed.returncode == 0 else []
    found = os.path.realpath(lines[0]) if len(lines) >= 2 else None
    if found != os.path.realpath(run.tree):
        if run.in_place:
            restore = f"Restore the git tree {run.tree}, on the branch {run.target}"
        elif run.mode == "fix":
            restore = (f"Restore the worktree with git -C {run.repository} worktree prune, then "
                       f"git -C {run.repository} worktree add {run.tree} {run.target}")
        else:
            restore = (f"Restore the worktree with git -C {run.repository} worktree add -f "
                       f"--detach {run.tree} {run.start}")
        return resume_stop(f"the {noun} {run.tree} is missing, or is not a git {noun}", run.tree,
                           restore)
    head = lines[1].strip()
    if run.mode == "review" and head != run.start:
        return resume_stop(f"the worktree's HEAD is {head}, not the target commit {run.start}",
                           run.tree, f"In {run.tree}, run git checkout --detach {run.start}")
    if run.mode == "fix":
        ref = lines[2].strip() if len(lines) >= 3 and lines[2].strip() != "HEAD" else ""
        if ref != "refs/heads/" + run.target:
            on = ("the branch " + ref.removeprefix("refs/heads/")) if ref else "no branch"
            return resume_stop(f"the {noun} {run.tree} is on {on}, not on the target branch "
                               f"{run.target}", run.tree,
                               f"In {run.tree}, check out the branch {run.target}")
    last = run.last_commit()
    if last != head and git(run.tree, "merge-base", "--is-ancestor", last,
                            "HEAD").returncode != 0:
        what_next = f"In {run.tree}, check out {last}"
        if run.mode == "fix":
            what_next = (f"In {run.tree}, reset the branch {run.target} to {last} or to a commit "
                         "after it")
        return resume_stop(f"the {noun}'s HEAD does not descend from {last}, the last commit of "
                           "the run", run.tree, what_next)
    return None


def resume(run, base, fetch, fix):
    """Resumes the unfinished run. Returns the exit code."""
    if base is not None and base != run.base:
        raise Refused(f"the unfinished run {run.log_dir} reviews in {run.mode} mode against the "
                      f"base {run.base}, not {base}. Repeat the run's arguments to resume it, or "
                      "delete the run folder to start over")
    if fix and run.mode != "fix":
        raise Refused(f"the unfinished run {run.log_dir} reviews in {run.mode} mode against the "
                      f"base {run.base}, and --fix asks for fix mode. Repeat the run's arguments, "
                      "without --fix, to resume it, or delete the run folder to start over")
    recorded = reviews_folder(run.work_dir)
    if os.path.realpath(recorded) != os.path.realpath(run.reviews):
        raise Refused(f"the unfinished run was started in {recorded}, but its run folder "
                      f"{run.log_dir} is now in {run.reviews}, so the recorded folder is stale. "
                      f"Move the folder back to {os.path.dirname(recorded)}, or delete the run "
                      "folder to start over")
    if fetch:
        sys.stderr.write("WARNING: --fetch has no effect on a resume, so start fetched nothing.\n")
    # A run whose steps have all passed has only its completion left. The completion removes the
    # worktree first, so a run that crashed during it has no tree to check.
    if flow.current(run) is None:
        print_start(run, "yes")
        return 0
    number = len(run.tries("resume")) + 1
    stop = check_tree(run)
    if stop:
        flow.print_stop(flow.record_stop(run, stop, number))
        return 1
    run.log.rows.append(Row("resume", number, "ok"))
    run.log.header["Status"] = "running"
    run.log.write()
    print_start(run, "yes")
    return 0


def check_branch(name, ref, given):
    """Raises Refused unless ref, the branch ref of the target name or None, is a local branch.
    given is the target that start got, or None."""
    if ref and ref.startswith("refs/heads/"):
        return
    if ref:
        raise Refused(f"fix mode needs a local branch, but the target {name} is a remote branch. "
                      "Create a local branch from it, and name that branch")
    if given is None:
        raise Refused(f"fix mode needs a local branch, but HEAD is detached at {name}. Name a "
                      "local branch as the target")
    raise Refused(f"fix mode needs a local branch, but the target {name} is a commit. Name a "
                  "local branch")


def fix_tree(cwd, name, ref, trees):
    """Returns the tree of a new fix run: the current tree when it holds the branch ref, or None
    for a new worktree when no tree holds it. Raises Refused when another tree holds the branch,
    or when the current tree holds it and has a change that git does not ignore."""
    held = next(((path, prunable) for path, branch, prunable in trees if branch == ref), None)
    if held is None:
        return None
    holder, prunable = held
    if prunable:
        raise Refused(f"the target branch {name} is still registered to the tree {holder}, which "
                      f"no longer exists. Run git -C {trees[0][0]} worktree prune, then start again")
    top = git(cwd, "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        raise Refused(f"git cannot find the tree of {cwd}: {' '.join(top.stderr.split())}. Run "
                      "start in the tree that holds the target branch")
    if os.path.realpath(top.stdout.strip()) != os.path.realpath(holder):
        raise Refused(f"the target branch {name} is checked out in another tree, {holder}. Run "
                      "start in that tree, or check out another branch there")
    check_safe("tree path", holder)
    status = git(holder, "status", "--porcelain", "--untracked-files=normal")
    if status.returncode != 0:
        fail(f"git status failed in {holder}: {' '.join(status.stderr.split())}")
    if status.stdout.strip():
        raise Refused(f"the current tree {holder} holds the target branch {name}, and it has "
                      "uncommitted changes or untracked files that git does not ignore. A run in "
                      "place commits every such change, so commit or stash them, or make git "
                      "ignore them")
    return holder


def check_new(cwd, repository, name, ref, base, trees, reviews, *, given, fix):
    """Runs the checks of a new run that come before any change. Returns the target commit, the
    base name, the merge-base, and the tree of a fix run in place or None. ref is the branch ref of
    name, or None, and given is the target that start got, or None. Raises Refused when a check
    fails."""
    if not name:
        raise Refused("HEAD has no commit. Name the target")
    commit = resolve(repository, ref or name)
    if not commit:
        raise Refused(f"the target {name} does not resolve to a commit. Check the name, or fetch "
                      "the branch")
    if fix:
        check_branch(name, ref, given)
    if base is None:
        base_ref = next((ref for ref in ("refs/heads/main", "refs/heads/master")
                         if git(repository, "show-ref", "--verify", "--quiet",
                                ref).returncode == 0), None)
        if base_ref is None:
            raise Refused("the repository has neither a main nor a master branch. Name the base")
        base = base_ref[len("refs/heads/"):]
    else:
        base_ref = branch_ref(cwd, base)
    check_safe("base name", base)
    base_commit = resolve(cwd, base_ref or base)
    if not base_commit:
        raise Refused(f"the base {base} does not resolve to a commit. Check the name, or fetch "
                      "the branch")
    merge_base = git(repository, "merge-base", commit, base_commit)
    if merge_base.returncode != 0:
        raise Refused(f"the target {name} and the base {base} share no ancestor. Name a base that "
                      "shares history with the target")
    check_reviews_folder(reviews, trees)
    in_place_tree = fix_tree(cwd, name, ref, trees) if fix else None
    return commit, base, merge_base.stdout.strip(), in_place_tree


def warn_on_config(repository, merge_base, commit):
    """Warns when the diff from merge_base to commit touches files that Claude Code loads from the
    working folder."""
    diff = git(repository, "diff", "--name-only", "-z", merge_base, commit)
    if diff.returncode != 0:
        return
    touched = [path for path in diff.stdout.split("\0") if path and (
        ".claude" in path.split("/")[:-1]
        or path.rsplit("/", 1)[-1] in ("CLAUDE.md", "CLAUDE.local.md", ".mcp.json"))]
    if touched:
        sys.stderr.write("WARNING: the target changes Claude Code configuration files, "
                         f"{', '.join(f'`{path}`' for path in touched)}. Child sessions load "
                         "them from the run's tree without a trust check\n")


def last_review_number(reviews):
    """Returns the highest number of a review directory in reviews, or 0."""
    numbers = [int(match.group(1)) for match in map(REVIEW_FOLDER.match, os.listdir(reviews))
               if match and os.path.isdir(os.path.join(reviews, match.group(0)))]
    return max(numbers, default=0)


def create(repository, name, ref, commit, base, merge_base, reviews, option, folder, *, fix,
           in_place_tree):
    """Creates the run folder, its worktree unless in_place_tree names the tree of a fix run, and
    its run log. Returns the Run."""
    label = target_label(repository, name, ref, commit)
    try:
        os.makedirs(reviews, exist_ok=True)
        number = next_number(reviews)
        while True:
            run_dir = os.path.join(reviews, f"run-{number:02d}-{label}")
            try:
                os.mkdir(run_dir)
                break
            except FileExistsError:
                number += 1
        os.mkdir(os.path.join(run_dir, "logs"))
    except OSError as error:
        unusable(error, reviews)
    tree = os.path.join(run_dir, "worktree")
    added = None
    if not fix:
        tree_line = f"`worktree/`, detached at `{commit}`"
        added = git(repository, "worktree", "add", "--quiet", "--detach", tree, commit)
    elif in_place_tree:
        tree_line = f"in place, at `{in_place_tree}`"
    else:
        tree_line = f"`worktree/` on `{name}`"
        added = git(repository, "worktree", "add", "--quiet", tree, name)
    if added is not None and added.returncode != 0:
        shutil.rmtree(run_dir, ignore_errors=True)
        fail(f"git worktree add failed: {' '.join(added.stderr.split())}. "
             "Fix the cause that git names, then run start again")
    header = {
        "Target": f"`{name}` at `{commit}`",
        "Base": f"`{base}`, merge-base `{merge_base}`",
        "Mode": "fix" if fix else "review",
        "Tree": tree_line,
        "Folder": f"`{PROMPT_OPTIONS[option]} {folder}`",
        "Repository": f"`{repository}`",
        "Reviews after": f"{last_review_number(reviews):02d}",
        "Status": "running",
    }
    Log(os.path.join(run_dir, LOG_NAME), prefix=Run.TITLE, order=Run.HEADER_ORDER, title=name,
        header=header, rows=[], hashes=None, batch="").write()
    return Run(os.path.join(run_dir, LOG_NAME))


def start(args):
    """Resumes the newest unfinished run of the target in the reviews folder, or starts a new one.
    Returns the exit code."""
    given, base, option, folder, fetch, fix = parse_start(args)
    folder = os.path.abspath(folder)
    cwd = os.getcwd()
    check_safe("folder path", folder)
    trees = worktrees(cwd)
    repository = trees[0][0]
    reviews = reviews_folder(folder)
    name, ref = target_name(cwd, repository, given)
    if name:
        check_safe("target name", name)
        found = find_run(reviews, name)
        found_run = Run(found) if found else None
        if found_run and not found_run.complete:
            return resume(found_run, base, fetch, fix)
    if fetch:
        fetched = git(repository, "fetch", "--quiet", "--all")
        if fetched.returncode != 0:
            sys.stderr.write("WARNING: git fetch --all failed, so the run uses the local refs: "
                             f"{' '.join(fetched.stderr.split())}\n")
        name, ref = target_name(cwd, repository, given)
        if name:
            check_safe("target name", name)
    commit, base, merge_base, in_place_tree = check_new(cwd, repository, name, ref, base, trees,
                                                        reviews, given=given, fix=fix)
    warn_on_config(repository, merge_base, commit)
    run = create(repository, name, ref, commit, base, merge_base, reviews, option, folder,
                 fix=fix, in_place_tree=in_place_tree)
    print_start(run, "no")
    return 0


def command_start(*args):
    try:
        return start(args)
    except Refused as refused:
        print(f"start refuses, because {refused}.")
        return 1


COMMANDS = {
    "start": (command_start, None, "the target, the base, and the options"),
}


if __name__ == "__main__":
    sys.exit(flow.main(Run, COMMANDS, USAGE, sys.argv[1:]))
