#!/usr/bin/env python3
"""Owns the state of an implement run: the branch, the worktree, the run log, and the order of its
steps. The rows of the run log are the only state, so each command replays them.

Exit codes: 0 done, 1 refused with the reason on stdout, 2 cannot run with one ERROR: line on
stderr.
"""

import sys

if sys.version_info < (3, 11):
    sys.stderr.write(
        "ERROR: run.py needs Python 3.11 or later, but python3 is %d.%d.%d. "
        "Install a newer python3.\n" % tuple(sys.version_info[:3])
    )
    sys.exit(2)

sys.dont_write_bytecode = True

import hashlib
import os
import re
import subprocess

from plan_file import LINK, fail, load

USAGE = """Usage:
  run.py init <plan> <branch>
  run.py next <run-log>
  run.py record <run-log> <step> <result>    reads the step's KEY: value lines on stdin"""
SCRIPTS = os.path.dirname(os.path.abspath(__file__))
PLAN_NAME = re.compile(r"^plan-(\d{4}-\d{2}-\d{2})\.md$")
DETAIL_LINE = re.compile(r"^([A-Z][A-Z_]*):( |$)")
HEADER_LINE = re.compile(r"^- \*\*([A-Za-z]+):\*\* (.*)$")
HEADER_ORDER = ("Plan", "Spec", "Branch", "Tests", "Skills", "Status")
STEP_HEAD = "| Step | Attempt | Result | Commit | Detail |"
HASH_HEAD = "| Entry | Hash |"
BATCH_HEADING = "## Final Batch"
SKILLS = ("deep-review", "validate-review", "fix-review")
# The results that record takes for each KIND, and the keys that each result's details MUST hold.
# A probe's ok needs one SKILL line per name in SKILLS, which missing_lines checks.
RESULTS = {
    "probe": {"ok": (), "failed": ("REASON",)},
    "find-tests": {"ok": ("SUITE", "SUBSET"), "failed": ("REASON",)},
    "run-tests": {"ok": (), "red": ()},
}
ENCODING = {"encoding": "utf-8", "errors": "surrogateescape", "newline": ""}


class Row:
    """One row of the step table. detail holds the KEY: value lines, unescaped."""

    def __init__(self, step, attempt, result, commit="", detail=""):
        self.step = step
        self.attempt = attempt
        self.result = result
        self.commit = commit
        self.detail = detail

    def values(self, key):
        return [value for name, value in detail_pairs(self.detail) if name == key]

    def value(self, key):
        found = self.values(key)
        return found[0] if found else ""

    def render(self):
        cells = (self.step, str(self.attempt), self.result, self.commit, escape(self.detail))
        return "|" + "|".join(" %s " % cell if cell else " " for cell in cells) + "|"


class Log:
    """The run log. header maps each label of a - **Label:** line to its value."""

    def __init__(self, path, title, header, rows, hashes, batch):
        self.path = path
        self.title = title
        self.header = header
        self.rows = rows
        self.hashes = hashes
        self.batch = batch

    def render(self):
        labels = sorted(self.header, key=lambda label: (
            HEADER_ORDER.index(label) if label in HEADER_ORDER else len(HEADER_ORDER)))
        lines = ["# Run: " + self.title, ""]
        lines += ["- **%s:** %s" % (label, self.header[label]) for label in labels]
        lines += ["", STEP_HEAD, "| --- | --- | --- | --- | --- |"]
        lines += [row.render() for row in self.rows]
        lines += ["", "## Hashes", "", HASH_HEAD, "| --- | --- |"]
        lines += ["| %s | `%s` |" % pair for pair in self.hashes]
        lines += ["", BATCH_HEADING]
        return "\n".join(lines) + "\n" + self.batch

    def write(self):
        """Replaces the log in one step, so that a killed run.py leaves the old log or the new."""
        folder, name = os.path.split(self.path)
        temporary = os.path.join(folder, ".%s.tmp" % name)
        with open(temporary, "w", **ENCODING) as handle:
            handle.write(self.render())
        os.replace(temporary, self.path)


class Step:
    """A step to perform. keys holds the (KEY, value) pairs of its kind, in output order."""

    def __init__(self, ident, kind, keys=()):
        self.ident = ident
        self.kind = kind
        self.keys = list(keys)
        self.attempt = 1


class Refused(Exception):
    """A check of init or record failed. The message names the cause."""


class Stop:
    """A stop that next records. what_next is the NEXT text before "Then run /implement"."""

    def __init__(self, step, attempt, reason, detail, what_next, cause):
        self.step = step
        self.attempt = attempt
        self.reason = reason
        self.detail = detail
        self.what_next = what_next
        self.cause = cause


class Run:
    """A run log with the plan it names, and the replay state of its rows."""

    def __init__(self, log_path):
        self.log = read_log(log_path)
        self.work_dir = os.path.dirname(os.path.abspath(log_path))
        self.worktree = os.path.join(self.work_dir, "worktree")
        self.plan_path = os.path.join(self.work_dir, link_target(self.log, "Plan"))
        self.spec = None
        if self.log.header.get("Spec", "None") != "None":
            self.spec = os.path.join(self.work_dir, link_target(self.log, "Spec"))
        self.plan = load(self.plan_path)
        rows = self.log.rows
        self.stop_index = last_index(rows, lambda row: row.result == "stop")
        self.resume_index = last_index(rows, lambda row: row.step == "resume")
        self.stopped = self.stop_index >= 0 and not any(
            row.step == "resume" and row.result == "ok" for row in rows[self.stop_index + 1:])

    def passed(self, step):
        if step == "probe":
            return any(row.step == "probe" and row.result == "ok"
                       for row in self.log.rows[self.resume_index + 1:])
        rows = [row for row in self.log.rows if row.step == step]
        return bool(rows) and rows[-1].result in ("ok", "empty")

    def tries(self, step):
        """Returns the rows of the step that count toward its attempt number."""
        start = self.stop_index + 1
        if step == "probe":
            start = max(start, self.resume_index + 1)
        return [row for row in self.log.rows[start:] if row.step == step]

    def newest_ok(self, step):
        for row in reversed(self.log.rows):
            if row.step == step and row.result == "ok":
                return row
        return Row(step, 0, "")

    @property
    def suite(self):
        return self.newest_ok("test-commands").value("SUITE")

    @property
    def subset(self):
        return self.newest_ok("test-commands").value("SUBSET")


def escape(text):
    return text.replace("\\", "\\\\").replace("|", "\\|").replace("\n", "\\n")


def unescape(cell):
    return re.sub(r"\\(.)", lambda match: "\n" if match.group(1) == "n" else match.group(1), cell)


def detail_pairs(detail):
    pairs = []
    for line in detail.split("\n") if detail else []:
        match = DETAIL_LINE.match(line)
        if match:
            pairs.append((match.group(1), line[len(match.group(0)):]))
    return pairs


def split_row(line):
    """Returns the cells of a table row. A backslash escapes the character after it, so an escaped
    pipe stays inside its cell."""
    cells = [""]
    index = 1
    while index < len(line):
        char = line[index]
        if char == "\\":
            cells[-1] += line[index:index + 2]
            index += 2
            continue
        if char == "|":
            cells.append("")
        else:
            cells[-1] += char
        index += 1
    return cells[:-1]


def unpad(cell):
    """Removes the one space on each side that Row.render adds, and keeps any other space."""
    cell = cell[1:] if cell.startswith(" ") else cell
    return cell[:-1] if cell.endswith(" ") else cell


def read_log(path):
    try:
        with open(path, **ENCODING) as handle:
            text = handle.read()
    except OSError as err:
        fail("cannot read the run log %s: %s. Pass the path that run.py init printed."
             % (path, err.strerror or err))
    lines = text.split("\n")
    if not lines[0].startswith("# Run: ") or STEP_HEAD not in lines or BATCH_HEADING not in lines:
        fail("%s is not a run log that run.py init wrote. Pass the path that init printed." % path)
    header = {}
    for line in lines[1:lines.index(STEP_HEAD)]:
        match = HEADER_LINE.match(line)
        if match:
            header[match.group(1)] = match.group(2)
    rows = []
    for line in table_lines(lines, lines.index(STEP_HEAD)):
        cells = split_row(line.rstrip())
        if len(cells) >= 5 and cells[1].strip().isdigit():
            step, attempt, result, commit = (cell.strip() for cell in cells[:4])
            detail = unescape(unpad("|".join(cells[4:])))
            rows.append(Row(step, int(attempt), result, commit, detail))
    hashes = []
    if HASH_HEAD in lines:
        for line in table_lines(lines, lines.index(HASH_HEAD)):
            cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
            if len(cells) == 2:
                hashes.append((cells[0], cells[1].strip("`")))
    marker = "\n%s\n" % BATCH_HEADING
    batch = text.split(marker, 1)[1] if marker in text else ""
    return Log(path, lines[0][len("# Run: "):], header, rows, hashes, batch)


def table_lines(lines, head):
    """Returns the body rows of the table whose head is at index head."""
    body = []
    for line in lines[head + 2:]:
        if not line.startswith("|"):
            break
        body.append(line)
    return body


def link_target(log, label):
    match = LINK.match(log.header.get(label, ""))
    if not match:
        fail("the run log %s has no %s line with a link. Restore the line that run.py init wrote."
             % (log.path, label))
    return match.group(1)


def last_index(rows, test):
    for index in range(len(rows) - 1, -1, -1):
        if test(rows[index]):
            return index
    return -1


def git(folder, *args):
    return subprocess.run(("git", "-C", folder) + args, capture_output=True, text=True)


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:12]


def plan_hashes(plan):
    hashes = [("header", digest("\n".join(
        (plan.title, plan.goal, plan.spec_value, plan.start_branch))))]
    for number in dict.fromkeys(number for number, _ in plan.table):
        rows = [text for row_number, text in plan.table if row_number == number]
        hashes.append(("t%d-table" % number, digest("\n".join(rows))))
    for tier in plan.tiers:
        for entry in tier.entries:
            hashes.append(("t%d-%s" % (tier.number, entry.ident), digest(entry.text)))
    return hashes


def skill_names(values):
    """Returns the first value that names each skill of SKILLS, with or without a prefix, or None
    for a skill that no value names."""
    return [next((value for value in values if value == skill or value.endswith(":" + skill)), None)
            for skill in SKILLS]


def sequence(run):
    """Yields the steps of the run in order. A step's keys may depend on the steps before it, so a
    caller MUST NOT read past a step that has not passed."""
    yield Step("probe", "probe")
    yield Step("test-commands", "find-tests")
    yield Step("baseline", "run-tests", [("TESTS", run.suite)])
    for tier in run.plan.tiers:
        for entry in tier.entries:
            if entry.kind == "U":
                yield Step("t%d-%s" % (tier.number, entry.ident), "unit", [
                    ("TIER", str(tier.number)), ("UNIT", entry.ident),
                    ("PLAN_FILE", tier.source.name)])


def current(run):
    """Returns the first step that has not passed: a Step to perform, or a Stop for next to
    record."""
    for step in sequence(run):
        if run.passed(step.ident):
            continue
        tries = run.tries(step.ident)
        step.attempt = len(tries) + 1
        return failure(run, step, tries[-1]) if tries else step
    return None


def failure(run, step, row):
    """Returns the Stop that follows the failed row of a start step."""
    if step.kind == "probe":
        return Stop(step.ident, row.attempt, "probe: " + "; ".join(row.values("REASON")),
                    os.path.join(run.work_dir, "logs", "probe.jsonl"),
                    "Fix the cause in the settings", "probe")
    if step.kind == "find-tests":
        return Stop(step.ident, row.attempt, "test-commands: " + "; ".join(row.values("REASON")),
                    run.log.path, "Add the command that runs the whole suite, and the form that "
                    "runs a subset of the tests, to the project guidance, such as CLAUDE.md",
                    "test-commands")
    failed = row.values("FAILED")
    return Stop(step.ident, row.attempt, "baseline: " + ("; ".join(failed) or "the suite is red"),
                run.suite, "Fix the failures in %s. The changes join the first commit"
                % run.worktree, "baseline")


def print_stop(row):
    print("STEP=stopped")
    for key in ("REASON", "DETAIL", "NEXT"):
        print("%s=%s" % (key, row.value(key)))


def command_next(log_path):
    run = Run(log_path)
    if run.stopped:
        print_stop(run.log.rows[run.stop_index])
        return 0
    found = current(run)
    if isinstance(found, Stop):
        row = Row(found.step, found.attempt, "stop", "", "\n".join((
            "REASON: " + found.reason, "DETAIL: " + found.detail,
            "NEXT: %s. Then run /implement %s." % (found.what_next, run.plan_path),
            "CAUSE: " + found.cause)))
        run.log.rows.append(row)
        run.log.header["Status"] = "stopped at `%s`" % found.step
        run.log.write()
        print_stop(row)
        return 0
    keys = [("STEP", found.ident), ("KIND", found.kind), ("ATTEMPT", str(found.attempt)),
            ("WORK_DIR", run.work_dir), ("WORKTREE", run.worktree), ("SPEC", run.spec or "none"),
            ("SUBSET", run.subset)] + found.keys
    for key, value in keys:
        print("%s=%s" % (key, value))
    return 0


def missing_lines(kind, result, detail):
    keys = [key for key, _ in detail_pairs(detail)]
    missing = ["a %s line" % key for key in RESULTS[kind][result] if key not in keys]
    if kind == "probe" and result == "ok":
        names = skill_names([value for key, value in detail_pairs(detail) if key == "SKILL"])
        missing += ["a SKILL line for %s" % skill for skill, name in zip(SKILLS, names) if not name]
    return missing


def check_record(run, step_id, result, detail):
    """Returns the current Step when record takes the result. Raises Refused otherwise."""
    if run.stopped:
        raise Refused("the run is stopped at %s. Run resume first"
                      % run.log.rows[run.stop_index].step)
    found = current(run)
    if isinstance(found, Stop):
        raise Refused("the run stops at %s. Run next to record the stop" % found.step)
    if found.ident != step_id:
        raise Refused("the current step is %s" % found.ident)
    if found.kind not in RESULTS:
        raise Refused("run.py takes no result for a %s step" % found.kind)
    if result not in RESULTS[found.kind]:
        raise Refused("a %s step takes %s" % (found.kind, " or ".join(RESULTS[found.kind])))
    missing = missing_lines(found.kind, result, detail)
    if missing:
        raise Refused("the details lack %s" % ", ".join(missing))
    return found


def command_record(log_path, step_id, result):
    lines = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\n")
    detail = "\n".join(line for line in (line.removesuffix("\r") for line in lines)
                       if DETAIL_LINE.match(line))
    run = Run(log_path)
    try:
        step = check_record(run, step_id, result, detail)
    except Refused as refused:
        print("record refuses %s for %s, because %s." % (result, step_id, refused))
        return 1
    row = Row(step_id, step.attempt, result, "", detail)
    run.log.rows.append(row)
    if step_id == "probe" and result == "ok":
        names = skill_names(row.values("SKILL"))
        run.log.header["Skills"] = ", ".join("`%s`" % name for name in names)
    if step_id == "test-commands" and result == "ok":
        run.log.header["Tests"] = "suite `%s`; subset `%s`" % (
            row.value("SUITE"), row.value("SUBSET"))
    run.log.write()
    print("RESULT=" + result)
    return 0


def check_init(plan_arg, plan_path, branch):
    """Runs the checks of init that come before any change. Returns the plan, the repository root,
    and the start commit. Raises Refused when a check fails."""
    if not PLAN_NAME.match(os.path.basename(plan_path)):
        raise Refused("the plan's file name must be plan-<YYYY-MM-DD>.md, as write-plan names it")
    log_path = run_log_path(plan_path)
    if os.path.lexists(log_path):
        raise Refused("the run log %s exists. Resume that run with run.py resume" % log_path)
    checked = subprocess.run((sys.executable, os.path.join(SCRIPTS, "check-plan.py"), plan_path),
                             capture_output=True, text=True)
    if checked.returncode == 1 and checked.stdout:
        raise Refused("check-plan.py finds problems in the plan. Fix them:\n"
                      + checked.stdout.rstrip())
    if checked.returncode != 0:
        lines = checked.stderr.strip().splitlines() or ["exit %d" % checked.returncode]
        fail("check-plan.py cannot check %s: %s" % (plan_arg, lines[-1].removeprefix("ERROR: ")))
    plan = load(plan_path)
    work_dir = os.path.dirname(plan_path)
    top = git(work_dir, "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        raise Refused("the plan's folder %s is not inside a git repository" % work_dir)
    root = top.stdout.strip()
    start = git(root, "rev-parse", "--verify", "--quiet", plan.start_branch + "^{commit}")
    if start.returncode != 0:
        raise Refused("the start branch %s does not resolve to a commit. Fix the plan's Start "
                      "branch line" % plan.start_branch)
    if git(root, "check-ref-format", "--branch", branch).returncode != 0:
        raise Refused("%s is not a valid branch name" % branch)
    if git(root, "show-ref", "--verify", "--quiet", "refs/heads/" + branch).returncode == 0:
        raise Refused("the branch %s exists. Choose a new branch name" % branch)
    worktree = os.path.join(work_dir, "worktree")
    if os.path.lexists(worktree):
        raise Refused("%s exists, so the folder may hold another run. Move the plan to a folder "
                      "without a worktree folder" % worktree)
    return plan, root, start.stdout.strip()


def run_log_path(plan_path):
    date = PLAN_NAME.match(os.path.basename(plan_path)).group(1)
    return os.path.join(os.path.dirname(plan_path), "run-%s.md" % date)


def exclude_worktree(root, worktree):
    """Appends the worktree to the exclude file of the repository at root, so that git status in
    the repository does not list it."""
    path = git(root, "rev-parse", "--git-path", "info/exclude").stdout.strip()
    exclude = os.path.join(root, path)
    os.makedirs(os.path.dirname(exclude), exist_ok=True)
    entry = "/%s/\n" % os.path.relpath(os.path.realpath(worktree), os.path.realpath(root))
    with open(exclude, "a+", encoding="utf-8") as handle:
        handle.seek(0)
        text = handle.read()
        handle.write(entry if not text or text.endswith("\n") else "\n" + entry)


def command_init(plan_arg, branch):
    plan_path = os.path.abspath(plan_arg)
    try:
        plan, root, start = check_init(plan_arg, plan_path, branch)
    except Refused as refused:
        print("init refuses %s, because %s." % (plan_arg, refused))
        return 1
    work_dir = os.path.dirname(plan_path)
    worktree = os.path.join(work_dir, "worktree")
    added = git(root, "worktree", "add", "-b", branch, worktree, start)
    if added.returncode != 0:
        fail("git worktree add failed: %s" % " ".join(added.stderr.split()))
    if git(root, "check-ignore", "-q", worktree).returncode != 0:
        exclude_worktree(root, worktree)
    name = os.path.basename(plan_path)
    short = git(root, "rev-parse", "--short", start).stdout.strip()
    header = {
        "Plan": "[%s](%s)" % (name, name),
        "Spec": plan.spec_value,
        "Branch": "`%s` in `worktree/`, from `%s` at `%s`" % (branch, plan.start_branch, short),
        "Status": "running",
    }
    log = Log(run_log_path(plan_path), plan.title, header, [], plan_hashes(plan), "")
    log.write()
    print("RUN_LOG=" + log.path)
    return 0


COMMANDS = {
    "init": (command_init, 2, "the plan and the branch"),
    "next": (command_next, 1, "the run log"),
    "record": (command_record, 3, "the run log, the step, and the result"),
}


def main(argv):
    sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape")
    if not argv or argv[0] not in COMMANDS:
        problem = "run.py needs a command" if not argv else "run.py has no command %s" % argv[0]
        sys.stderr.write("ERROR: %s.\n%s\n" % (problem, USAGE))
        return 2
    command, wanted, names = COMMANDS[argv[0]]
    if len(argv) - 1 != wanted:
        sys.stderr.write("ERROR: run.py %s takes %d argument%s, %s, but got %d.\n%s\n" % (
            argv[0], wanted, "" if wanted == 1 else "s", names, len(argv) - 1, USAGE))
        return 2
    return command(*argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
