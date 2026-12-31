#!/usr/bin/env python3
"""Owns the state of an implement-flow run: the branch, the worktree, the run log, and the order of
its steps. The rows of the run log are the only state, so each command replays them.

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
import hashlib
import os
import re
import subprocess

import flow
from flow import Log, Refused, Row, Step, fail, git, git_or_fail, resume_stop
from plan_file import LINK, load

USAGE = """Usage:
  run.py init <plan> <branch>
  run.py resume <run-log>
  run.py next <run-log>
  run.py record <run-log> <step> <result>    reads the step's KEY: value lines on stdin
  run.py commit <run-log> <step>
  run.py batch <run-log>"""
SCRIPTS = os.path.dirname(os.path.abspath(__file__))
PLAN_NAME = re.compile(r"^plan-(\d{4}-\d{2}-\d{2})\.md$")
BRANCH_LINE = re.compile(r"^`([^`]+)` in `worktree/`, from `[^`]*` at `([0-9a-f]+)`$")
WHOLE_SUITE = ("baseline", "suite", "final-suite")
ROUNDS = tuple(f"final-r{number}" for number in range(1, flow.FINAL_ROUNDS + 1))
CHECK = "final-check"
# The step IDs of the stream that owns each kind of hash key of tier n, after "t<n>-".
STREAM_STEPS = {
    "table": r"U\d+|implementation-.+",
    "U": r"U\d+|implementation-.+",
    "F": r"fixtures(-.+)?",
    "T": r"interface|tests(-.+)?|T\d+(-.+)?",
}


class Run(flow.Run):
    """A run log with the plan it names, and the replay state of its rows."""

    TITLE = "Run"
    HEADER_ORDER = ("Plan", "Spec", "Branch", "Tests", "Skills", "Status")
    RESULTS = flow.RESULTS | {
        "unit": {"ok": ("TESTS",), "red": ("TESTS",), "blocked": ("REASON",)},
        "fixtures": {"ok": ("FILES", "TESTS"), "red": ("TESTS",), "blocked": ("REASON",)},
        "interface": {"done": ()},
        "tests": {"ok": ("TESTS",), "red": ("TESTS",), "needs-fixture": ("REASON",),
                  "blocked": ("REASON",)},
        "agent-test": {"ok": (), "mismatch": ()},
    }

    def __init__(self, log_path):
        super().__init__(log_path)
        if self.log.hashes is None:
            self.log.hashes = []
        self.work_dir = self.log_dir
        if not flow.SAFE_PROMPT_TEXT.match(self.work_dir):
            fail(f"the run folder {self.work_dir} holds {flow.SAFE_PROMPT_RULE}. "
                 "Move the run to a path made of safe characters.")
        self.tree = os.path.join(self.work_dir, "worktree")
        self.reviews = flow.reviews_folder(self.work_dir)
        self.plan_path = os.path.join(self.work_dir, link_target(self.log, "Plan"))
        self.spec = None
        if self.log.header.get("Spec", "None") != "None":
            self.spec = os.path.join(self.work_dir, link_target(self.log, "Spec"))
        branch = BRANCH_LINE.match(self.log.header.get("Branch", ""))
        if not branch:
            fail(f"the run log {log_path} has no Branch line in the form that run.py init writes. "
                 "Restore that line.")
        self.branch, self.start = branch.groups()
        flow.check_log_values(log_path, (("branch name", self.branch),
                                         ("plan path", self.plan_path),
                                         ("spec path", self.spec)), "init")

    @functools.cached_property
    def plan(self):
        return load(self.plan_path)

    def sequence(self):
        yield Step("probe", "probe", [("LOG", flow.log_file(self, "probe.jsonl"))])
        yield Step("test-commands", "find-tests")
        yield Step("baseline", "run-tests", [("TESTS", self.suite)])
        end = self.start
        for position, tier in enumerate(self.plan.tiers, 1):
            number = str(tier.number)
            prefix = f"t{number}-"
            plan_file = tier.source.name
            for entry in tier.entries:
                if entry.kind == "U":
                    yield Step(prefix + entry.ident, "unit", [
                        ("TIER", number), ("UNIT", entry.ident), ("PLAN_FILE", plan_file)])
            commit_idents = []
            commit = stream_commit(tier, "implementation")
            commit_idents.append(commit.ident)
            yield commit
            if not tier.fixtures_none:
                yield Step(prefix + "fixtures", "fixtures", [
                    ("TIER", number), ("PLAN_FILE", plan_file)])
                commit = stream_commit(tier, "fixtures")
                commit_idents.append(commit.ident)
                yield commit
            output = interface_file(self, tier)
            yield Step(prefix + "interface", "interface", [
                ("TIER", number), ("RANGE", f"{self.start}..{self.last_commit()}"),
                ("OUTPUT", output)],
                       verify=lambda output=output: [] if os.path.exists(output) else None)
            interfaces = ", ".join(interface_file(self, t) for t in self.plan.tiers[:position])
            yield Step(prefix + "tests", "tests", [
                ("TIER", number), ("PLAN_FILE", plan_file), ("INTERFACES", interfaces),
                ("FIXTURES", ", ".join(self.fixture_files()))])
            for entry in tier.entries:
                if entry.kind == "T" and entry.test_kind == "agent":
                    yield Step(prefix + entry.ident, "agent-test", [
                        ("TEST", entry.ident), ("PLAN_FILE", plan_file),
                        ("INTERFACES", interfaces), ("OUTPUT", agent_record(self, entry.ident))])
            commit = stream_commit(tier, "tests")
            commit_idents.append(commit.ident)
            yield commit
            end = yield from tier_checkpoint(self, tier, commit_idents, end)
        yield Step("suite", "run-tests", [("TESTS", self.suite)])
        yield flow.commit_step("suite-commit", "suite: test fixes")
        yield from flow.loop(self, ROUNDS, CHECK, self.start)

    def review_prompt(self, label, base):
        prompt = f"/{self.skill_names.review} {self.branch} {base} --work-dir {self.work_dir}"
        prompt += " --spec " + (self.spec or "none")
        return prompt + f" --plan {self.plan_path} --label {label}"

    def plan_file(self, ident):
        """Returns the file that holds the tier of a step ID that starts with t<n>-, else the
        plan."""
        match = re.match(r"t(\d+)-", ident)
        files = [tier.source.name for tier in self.plan.tiers
                 if match and tier.number == int(match.group(1))]
        return files[0] if files else self.plan_path

    def resume_command(self):
        return f"/implement-flow {self.plan_path}"

    def final_batch(self):
        lines = ["", f"Branch `{self.branch}`, in `{self.tree}`."]
        log = git_or_fail(self.tree, "log", "--reverse", "--format=- `%h` %s",
                          f"{self.start}..{self.last_commit()}")
        lines += ["", "### Commits", ""] + (log.splitlines() or ["None."])
        lines += ["", "### Review Rows Below Major", ""] + flow.rows_below_major(self)
        lines += ["", "### Declined Issues", ""] + flow.declined_section(self)
        lines += ["", "### Final Check Issues", ""] + flow.final_check_issues(
            self, CHECK, f"in {self.tree}")
        removed = [value for row in self.log.rows if row.step.endswith("-triage")
                   for value in row.values("REMOVED")]
        lines += ["", "### Removed Test Cases", ""] + (
            ["- " + value for value in removed] or ["None."])
        lines += ["", "### Human Tests", ""]
        agents = []
        humans = []
        for tier in self.plan.tiers:
            for entry in tier.entries:
                if entry.kind == "T" and entry.test_kind == "agent":
                    if self.passed(f"t{tier.number}-{entry.ident}"):
                        agents.append(f"[{entry.ident}](agent-tests/{entry.ident}.md)")
                if entry.kind == "T" and entry.test_kind == "human":
                    humans += [entry.text.split("\n")[0], ""] + [
                        f"- **{name}.** {entry.field(name).value.strip()}"
                        for name in ("Setup", "Action", "Expected")] + [""]
        lines += humans[:-1] or ["None."]
        listed = ": " + ", ".join(agents) if agents else "."
        lines += ["", "### Agent Tests", "", f"{len(agents)} passed{listed}"]
        lines += flow.last_suite_section(self, WHOLE_SUITE)
        lines += flow.costs_section(self)
        lines += ["", "Nothing was pushed or merged."]
        return "\n".join(lines) + "\n"

    def extend(self, step, row):
        """Returns what follows the needs-fixture row of a tests step: its fixtures extension, or
        the tests step again once the extension passed."""
        keys = dict(step.keys)
        found = Step(f"t{keys['TIER']}-fixtures-extend", "fixtures", [
            ("TIER", keys["TIER"]), ("PLAN_FILE", keys["PLAN_FILE"]),
            ("REQUEST", "; ".join(row.values("REASON")))])
        tries = self.tries_after(found.ident, row)
        if tries and tries[-1].result == "ok":
            return step
        return flow.attempt(self, found, tries)

    def fixture_files(self):
        """Returns the FILES paths of every fixtures row, each once, in order, that still exist in
        the worktree. Rows of any result count, because a retry or a rerun may omit earlier
        paths."""
        files = []
        for row in self.log.rows:
            if re.match(r"^t\d+-fixtures(-extend)?$", row.step):
                for value in row.values("FILES"):
                    files += [path.strip() for path in value.split(",") if path.strip()]
        return [path for path in dict.fromkeys(files)
                if os.path.exists(os.path.join(self.tree, path))]


def link_target(log, label):
    match = LINK.match(log.header.get(label, ""))
    if not match:
        fail(f"the run log {log.path} has no {label} line with a link. Restore the line that "
             "run.py init wrote.")
    return match.group(1)


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:12]


def plan_hashes(plan):
    hashes = [("header", digest("\n".join(
        (plan.title, plan.goal, plan.spec_value, plan.start_branch))))]
    for number in dict.fromkeys(number for number, _ in plan.table):
        rows = [text for row_number, text in plan.table if row_number == number]
        hashes.append((f"t{number}-table", digest("\n".join(rows))))
    for tier in plan.tiers:
        for entry in tier.entries:
            hashes.append((f"t{tier.number}-{entry.ident}", digest(entry.text)))
    return hashes


def stream_commit(tier, name):
    label = f"t{tier.number}-{name}"
    return flow.commit_step(label + "-commit", f"{label}: {tier.title}")


def tier_checkpoint(run, tier, commit_idents, end):
    """Yields the checkpoint of the tier, whose review starts at end. Its gate also stops for
    undecided issues, unless the tier is the last one of the plan, because no later tier builds on
    the last one. Returns the commit that ends the checkpoint, or end when no stream commit step in
    commit_idents made a commit."""
    rows = [run.latest(ident) for ident in commit_idents]
    commits = [row.commit for row in rows if row and row.result == "ok"]
    if not commits:
        return end
    fixes = yield from flow.checkpoint(run, f"t{tier.number}-tier", end, focus=flow.FOCUS,
                                       stop_undecided=tier is not run.plan.tiers[-1])
    return fixes[-1].commit if fixes else commits[-1]


def interface_file(run, tier):
    return os.path.join(run.work_dir, "interfaces", f"t{tier.number}.md")


def agent_record(run, ident):
    return os.path.join(run.work_dir, "agent-tests", ident + ".md")


def command_resume(log_path):
    run = Run(log_path)
    if run.complete:
        print("RESULT=ok")
        return 0
    number = len(run.tries("resume")) + 1
    hashes = plan_hashes(run.plan)
    stop = check_worktree(run) or check_plan_changes(run, hashes)
    if stop:
        flow.print_stop(flow.record_stop(run, stop, number))
        return 1
    run.log.hashes = hashes
    run.log.rows.append(Row("resume", number, "ok"))
    run.log.header["Status"] = "running"
    run.log.write()
    print("RESULT=ok")
    return 0


def check_worktree(run):
    """Returns the Stop of the first check of the worktree that fails: it is a git worktree, it is
    on the run's branch, and its HEAD descends from the last recorded commit. Else returns None."""
    top = git(run.tree, "rev-parse", "--show-toplevel")
    found = os.path.realpath(top.stdout.strip()) if top.returncode == 0 else None
    if found != os.path.realpath(run.tree):
        return resume_stop(f"the worktree {run.tree} is missing, or is not a git worktree",
                           run.tree,
                           f"Restore the git worktree of the branch {run.branch} at {run.tree}")
    branch = git(run.tree, "symbolic-ref", "--quiet", "--short", "HEAD")
    if branch.returncode != 0 or branch.stdout.strip() != run.branch:
        on = "the branch " + branch.stdout.strip() if branch.returncode == 0 else "no branch"
        return resume_stop(f"the worktree is on {on}, not on the run's branch {run.branch}",
                           run.tree,
                           f"In {run.tree}, check out the branch {run.branch}")
    last = run.last_commit()
    if git(run.tree, "merge-base", "--is-ancestor", last, "HEAD").returncode != 0:
        return resume_stop(f"the worktree's HEAD does not descend from {last}, the last commit of "
                           "the run",
                           run.tree,
                           f"In {run.tree}, reset the branch {run.branch} to {last} or to a "
                           "commit after it")
    return None


def check_plan_changes(run, hashes):
    """Returns the Stop of a plan change that resume refuses: a changed header, a changed, added,
    or removed entry of a stream that has a row, or a plan that check-plan.py rejects. Else
    returns None. The spec is never hashed, so it may change freely."""
    old = dict(run.log.hashes)
    new = dict(hashes)
    if old == new:
        return None
    if old.get("header") != new.get("header"):
        return resume_stop("the header of the plan changed: its title, Goal, Spec, or Start "
                           "branch", run.plan_path, revert(run, "the header"))
    changed = [key for key in dict.fromkeys(list(old) + list(new)) if old.get(key) != new.get(key)]
    started = [key for key in changed if stream_started(run, key)]
    if started:
        return resume_stop("the plan changed entries of streams that have started: "
                           + ", ".join(started), run.plan_path, revert(run, ", ".join(started)))
    problems = plan_problems(run.plan_path, run.plan_path)
    if problems:
        return resume_stop("check-plan.py finds problems in the changed plan: "
                           + "; ".join(problems), run.plan_path,
                           "Fix the problems in the plan, or revert the change")
    return None


def revert(run, change):
    return (f"In {run.plan_path}, revert the change to {change}, or plan the rest as a new plan "
            f"whose start branch is {run.branch}")


def stream_started(run, key):
    """Tells whether a row belongs to the stream that owns the hash key t<n>-table or t<n>-<ID>. A
    key of another shape counts as started. Once the log holds a suite row, every stream counts as
    started, because a change then adds steps after the whole-suite run."""
    match = re.match(r"^t(\d+)-(table|[UFT])", key)
    if not match or any(row.step == "suite" for row in run.log.rows):
        return True
    pattern = re.compile(fr"^t{match.group(1)}-({STREAM_STEPS[match.group(2)]})$")
    return any(pattern.match(row.step) for row in run.log.rows)


def plan_problems(plan_path, name):
    """Returns the problem lines that check-plan.py prints for the plan. Exits 2 when check-plan.py
    cannot check it."""
    checked = subprocess.run((sys.executable, os.path.join(SCRIPTS, "check-plan.py"), plan_path),
                             capture_output=True, text=True)
    if checked.returncode == 1 and checked.stdout:
        return checked.stdout.rstrip().split("\n")
    if checked.returncode != 0:
        lines = checked.stderr.strip().splitlines() or [f"exit {checked.returncode}"]
        fail(f"check-plan.py cannot check {name}: {lines[-1].removeprefix('ERROR: ')}")
    return []


def check_init(plan_arg, plan_path, branch):
    """Runs the checks of init that come before any change. Returns the plan, the repository root,
    and the start commit. Raises Refused when a check fails."""
    if not PLAN_NAME.match(os.path.basename(plan_path)):
        raise Refused("the plan's file name must be plan-<YYYY-MM-DD>.md, as write-plan names it")
    log_path = run_log_path(plan_path)
    if os.path.lexists(log_path):
        raise Refused(f"the run log {log_path} exists. Resume that run with run.py resume")
    problems = plan_problems(plan_path, plan_arg)
    if problems:
        raise Refused("check-plan.py finds problems in the plan. Fix them:\n"
                      + "\n".join(problems))
    plan = load(plan_path)
    work_dir = os.path.dirname(plan_path)
    top = git(work_dir, "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        raise Refused(f"the plan's folder {work_dir} is not inside a git repository")
    root = top.stdout.strip()
    start = git(root, "rev-parse", "--verify", "--quiet", plan.start_branch + "^{commit}")
    if start.returncode != 0:
        raise Refused(f"the start branch {plan.start_branch} does not resolve to a commit. Fix the "
                      "plan's Start branch line")
    if git(root, "check-ref-format", "--branch", branch).returncode != 0:
        raise Refused(f"{branch} is not a valid branch name")
    spec = None
    if plan.spec_value != "None":
        spec = os.path.join(work_dir, LINK.match(plan.spec_value).group(1))
    for label, value in (("branch name", branch), ("plan path", plan_path), ("spec path", spec)):
        if value and not flow.SAFE_PROMPT_TEXT.match(value):
            raise Refused(flow.unsafe_text_message(label, value))
    if git(root, "show-ref", "--verify", "--quiet", "refs/heads/" + branch).returncode == 0:
        raise Refused(f"the branch {branch} exists. Choose a new branch name")
    worktree = os.path.join(work_dir, "worktree")
    if os.path.lexists(worktree):
        raise Refused(f"{worktree} exists, so the folder may hold another run. Move the plan to a "
                      "folder without a worktree folder")
    link = logs_symlink(work_dir)
    if link:
        raise Refused(f"{link} is a symlink, so the run could write outside the work directory. "
                      "Remove the symlink, or move the plan to another folder")
    return plan, root, start.stdout.strip()


def logs_symlink(work_dir):
    """Returns the logs folder of work_dir if it is a symlink, or else the first symlink that it
    directly holds."""
    logs = os.path.join(work_dir, "logs")
    if os.path.islink(logs):
        return logs
    if not os.path.isdir(logs):
        return None
    try:
        names = sorted(os.listdir(logs))
    except OSError as err:
        raise Refused(f"{logs} cannot be listed: {err.strerror}. Make it readable")
    paths = (os.path.join(logs, name) for name in names)
    return next((path for path in paths if os.path.islink(path)), None)


def run_log_path(plan_path):
    date = PLAN_NAME.match(os.path.basename(plan_path)).group(1)
    return os.path.join(os.path.dirname(plan_path), f"run-{date}.md")


def exclude_worktree(root, worktree):
    """Appends the worktree to the exclude file of the repository at root, so that git status in
    the repository does not list it."""
    path = git(root, "rev-parse", "--git-path", "info/exclude").stdout.strip()
    exclude = os.path.join(root, path)
    os.makedirs(os.path.dirname(exclude), exist_ok=True)
    entry = f"/{os.path.relpath(os.path.realpath(worktree), os.path.realpath(root))}/\n"
    with open(exclude, "a+", encoding="utf-8") as handle:
        handle.seek(0)
        text = handle.read()
        handle.write(entry if not text or text.endswith("\n") else "\n" + entry)


def command_init(plan_arg, branch):
    plan_path = os.path.abspath(plan_arg)
    try:
        plan, root, start = check_init(plan_arg, plan_path, branch)
    except Refused as refused:
        print(f"init refuses {plan_arg}, because {refused}.")
        return 1
    work_dir = os.path.dirname(plan_path)
    worktree = os.path.join(work_dir, "worktree")
    added = git(root, "worktree", "add", "-b", branch, worktree, start)
    if added.returncode != 0:
        fail(f"git worktree add failed: {' '.join(added.stderr.split())}")
    for folder in (worktree, os.path.join(work_dir, "logs")):
        if git(root, "check-ignore", "-q", folder + "/").returncode != 0:
            exclude_worktree(root, folder)
    name = os.path.basename(plan_path)
    start_sha = git(root, "rev-parse", start).stdout.strip()
    header = {
        "Plan": f"[{name}]({name})",
        "Spec": plan.spec_value,
        "Branch": f"`{branch}` in `worktree/`, from `{plan.start_branch}` at `{start_sha}`",
        "Status": "running",
    }
    log = Log(run_log_path(plan_path), prefix=Run.TITLE, order=Run.HEADER_ORDER,
              title=plan.title, header=header, rows=[], hashes=plan_hashes(plan), batch="")
    log.write()
    print("RUN_LOG=" + log.path)
    return 0


COMMANDS = {
    "init": (command_init, 2, "the plan and the branch"),
    "resume": (command_resume, 1, "the run log"),
}


if __name__ == "__main__":
    sys.exit(flow.main(Run, COMMANDS, USAGE, sys.argv[1:]))
