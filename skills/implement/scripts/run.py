#!/usr/bin/env python3
"""Owns the state of an implement run: the branch, the worktree, the run log, and the order of its
steps. The rows of the run log are the only state, so each command replays them.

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

from plan_file import LINK, fail, load

USAGE = """Usage:
  run.py init <plan> <branch>
  run.py resume <run-log>
  run.py next <run-log>
  run.py record <run-log> <step> <result>    reads the step's KEY: value lines on stdin
  run.py commit <run-log> <step>
  run.py batch <run-log>"""
SCRIPTS = os.path.dirname(os.path.abspath(__file__))
PLAN_NAME = re.compile(r"^plan-(\d{4}-\d{2}-\d{2})\.md$")
DETAIL_LINE = re.compile(r"^([A-Z][A-Z_]*):( |$)")
HEADER_LINE = re.compile(r"^- \*\*([A-Za-z]+):\*\* (.*)$")
BRANCH_LINE = re.compile(r"^`([^`]+)` in `worktree/`, from `[^`]*` at `([^`]+)`$")
HEADER_ORDER = ("Plan", "Spec", "Branch", "Tests", "Skills", "Status")
STEP_HEAD = "| Step | Attempt | Result | Commit | Detail |"
HASH_HEAD = "| Entry | Hash |"
BATCH_HEADING = "## Final Batch"
SKILLS = ("deep-review", "validate-review", "fix-review")
WHOLE_SUITE = ("baseline", "suite", "final-suite")
FINAL_ROUNDS = 3
ATTEMPTS = 2
BELOW_MAJOR = ("Suggestion", "Style")
# The causes of a stop after which the stopped step runs its recorded tests: red tests and
# deviations.
RERUN = ("red", "deviation")
# The step IDs of the stream that owns each kind of hash key of tier n, after "t<n>-".
STREAM_STEPS = {
    "table": r"U\d+|implementation-.+",
    "U": r"U\d+|implementation-.+",
    "F": r"fixtures(-.+)?",
    "T": r"interface|tests(-.+)?|T\d+(-.+)?",
}
# The results that record takes for each KIND, and the keys that each result's details MUST hold.
# A probe's ok needs one SKILL line per name in SKILLS, which missing_lines checks. record writes
# done as ok or failed, after the step's verify.
RESULTS = {
    "probe": {"ok": (), "failed": ("REASON",)},
    "find-tests": {"ok": ("SUITE", "SUBSET"), "failed": ("REASON",)},
    "run-tests": {"ok": (), "red": ()},
    "unit": {"ok": ("TESTS",), "red": ("TESTS",), "blocked": ("REASON",)},
    "fixtures": {"ok": ("FILES", "TESTS"), "red": ("TESTS",), "blocked": ("REASON",)},
    "interface": {"done": ()},
    "tests": {"ok": ("TESTS",), "red": ("TESTS",), "needs-fixture": ("REASON",),
              "blocked": ("REASON",)},
    "triage": {"ok": (), "red": (), "deviation": ("DEVIATION",), "blocked": ("REASON",)},
    "agent-test": {"ok": (), "mismatch": ()},
    "child": {"done": ()},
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
        return "|" + "|".join(f" {cell} " if cell else " " for cell in cells) + "|"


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
        lines += [f"- **{label}:** {self.header[label]}" for label in labels]
        lines += ["", STEP_HEAD, "| --- | --- | --- | --- | --- |"]
        lines += [row.render() for row in self.rows]
        lines += ["", "## Hashes", "", HASH_HEAD, "| --- | --- |"]
        lines += [f"| {name} | `{digest}` |" for name, digest in self.hashes]
        lines += ["", BATCH_HEADING]
        return "\n".join(lines) + "\n" + self.batch

    def write(self):
        """Replaces the log in one step, so that a killed run.py leaves the old log or the new."""
        folder, name = os.path.split(self.path)
        temporary = os.path.join(folder, f".{name}.tmp")
        with open(temporary, "w", **ENCODING) as handle:
            handle.write(self.render())
        os.replace(temporary, self.path)


class Step:
    """A step of the run. keys holds the (KEY, value) pairs of its kind, in output order.

    verify, for a step recorded done, returns None when the step failed, else the detail lines that
    run.py adds to its row. perform, for a step that next does itself, returns None when the step
    passes, else the Stop. next then appends the row of a passing step, with detail."""

    def __init__(self, ident, kind, keys=(), verify=None, perform=None, detail=""):
        self.ident = ident
        self.kind = kind
        self.keys = list(keys)
        self.verify = verify
        self.perform = perform
        self.detail = detail
        self.attempt = 1


class Refused(Exception):
    """A check of init or record failed. The message names the cause."""


class Stop:
    """A stop that next records. what_next is the NEXT text before "Then run /implement"."""

    def __init__(self, step, reason, detail, what_next, cause):
        self.step = step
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
        branch = BRANCH_LINE.match(self.log.header.get("Branch", ""))
        if not branch:
            fail(f"the run log {log_path} has no Branch line in the form that run.py init writes. "
                 "Restore that line.")
        self.branch, self.start = branch.groups()
        rows = self.log.rows
        self.stop_index = last_index(rows, lambda row: row.result == "stop")
        # A failed resume check stops no step, so attempt numbers count from the newest stop of a
        # step.
        self.reset_index = last_index(
            rows, lambda row: row.result == "stop" and row.step != "resume")
        self.resume_index = last_index(rows, lambda row: row.step == "resume")
        self.stopped = self.stop_index >= 0 and not any(
            row.step == "resume" and row.result == "ok" for row in rows[self.stop_index + 1:])

    @functools.cached_property
    def plan(self):
        return load(self.plan_path)

    def passed(self, step):
        """Tells whether the newest row of the step is ok or empty, or is red with a triage after it
        whose newest row is ok."""
        if step == "probe":
            return any(row.step == "probe" and row.result == "ok"
                       for row in self.log.rows[self.resume_index + 1:])
        newest = self.latest(step)
        if newest and newest.result == "red":
            triage = self.rows_after(step + "-triage", newest)
            return bool(triage) and triage[-1].result == "ok"
        return bool(newest) and newest.result in ("ok", "empty")

    def tries(self, step):
        """Returns the rows of the step that count toward its attempt number."""
        start = self.reset_index + 1
        if step == "probe":
            start = max(start, self.resume_index + 1)
        return [row for row in self.log.rows[start:] if row.step == step]

    def rows_after(self, step, row):
        """Returns the rows of the step that come after the row."""
        index = self.log.rows.index(row)
        return [found for found in self.log.rows[index + 1:] if found.step == step]

    def tries_after(self, step, row):
        """Returns the rows of the step that come after the row and count toward its attempt
        number."""
        start = max(self.log.rows.index(row), self.reset_index) + 1
        return [found for found in self.log.rows[start:] if found.step == step]

    def newest_ok(self, step):
        """Returns the newest ok row of the step, or an empty placeholder row."""
        for row in reversed(self.log.rows):
            if row.step == step and row.result == "ok":
                return row
        return Row(step, 0, "")

    def latest(self, step):
        """Returns the newest row of the step, or None."""
        for row in reversed(self.log.rows):
            if row.step == step:
                return row
        return None

    def last_commit(self, end=None):
        """Returns the newest commit in the rows before index end, or the start commit."""
        for row in reversed(self.log.rows[:end]):
            if row.commit:
                return row.commit
        return self.start

    def skill_names(self):
        return skill_names(self.newest_ok("probe").values("SKILL"))

    def fixture_files(self):
        """Returns the FILES paths of every fixtures row, each once, in order, that still exist in
        the worktree. Rows of any result count, because a retry or a rerun may omit earlier paths."""
        files = []
        for row in self.log.rows:
            if re.match(r"^t\d+-fixtures(-extend)?$", row.step):
                for value in row.values("FILES"):
                    files += [path.strip() for path in value.split(",") if path.strip()]
        return [path for path in dict.fromkeys(files)
                if os.path.exists(os.path.join(self.worktree, path))]

    @property
    def complete(self):
        return self.log.header.get("Status") == "complete"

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
        fail(f"cannot read the run log {path}: {err.strerror or err}. Pass the path that run.py "
             "init printed.")
    lines = text.split("\n")
    if not lines[0].startswith("# Run: ") or STEP_HEAD not in lines or BATCH_HEADING not in lines:
        fail(f"{path} is not a run log that run.py init wrote. Pass the path that init printed.")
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
    marker = f"\n{BATCH_HEADING}\n"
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
        fail(f"the run log {log.path} has no {label} line with a link. Restore the line that "
             "run.py init wrote.")
    return match.group(1)


def last_index(rows, test):
    for index in range(len(rows) - 1, -1, -1):
        if test(rows[index]):
            return index
    return -1


def git(folder, *args):
    return subprocess.run(("git", "-C", folder) + args, capture_output=True, text=True)


def git_or_fail(folder, *args):
    done = git(folder, *args)
    if done.returncode != 0:
        fail(f"git {args[0]} failed in {folder}: {' '.join(done.stderr.split())}")
    return done.stdout.strip()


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


def skill_names(values):
    """Returns the first value that names each skill of SKILLS, with or without a prefix, or None
    for a skill that no value names."""
    return [next((value for value in values if value == skill or value.endswith(":" + skill)), None)
            for skill in SKILLS]


def sequence(run):
    """Yields the steps of the run in order, and a Stop where the run cannot go on. A step's keys
    may depend on the steps before it, so a caller MUST NOT read past a step that has not passed."""
    yield Step("probe", "probe", [("LOG", log_file(run, "probe.jsonl"))])
    yield Step("test-commands", "find-tests")
    yield Step("baseline", "run-tests", [("TESTS", run.suite)])
    end = run.start
    for position, tier in enumerate(run.plan.tiers, 1):
        number = str(tier.number)
        prefix = f"t{number}-"
        plan_file = tier.source.name
        for entry in tier.entries:
            if entry.kind == "U":
                yield Step(prefix + entry.ident, "unit", [
                    ("TIER", number), ("UNIT", entry.ident), ("PLAN_FILE", plan_file)])
        end = yield from stream(run, tier, "implementation", end)
        if not tier.fixtures_none:
            yield Step(prefix + "fixtures", "fixtures", [("TIER", number), ("PLAN_FILE", plan_file)])
            end = yield from stream(run, tier, "fixtures", end)
        output = interface_file(run, tier)
        yield Step(prefix + "interface", "interface", [
            ("TIER", number), ("RANGE", f"{run.start}..{run.last_commit()}"), ("OUTPUT", output)],
                   verify=lambda output=output: [] if os.path.exists(output) else None)
        interfaces = ", ".join(interface_file(run, t) for t in run.plan.tiers[:position])
        yield Step(prefix + "tests", "tests", [
            ("TIER", number), ("PLAN_FILE", plan_file), ("INTERFACES", interfaces),
            ("FIXTURES", ", ".join(run.fixture_files()))])
        for entry in tier.entries:
            if entry.kind == "T" and entry.test_kind == "agent":
                yield Step(prefix + entry.ident, "agent-test", [
                    ("TEST", entry.ident), ("PLAN_FILE", plan_file),
                    ("INTERFACES", interfaces), ("OUTPUT", agent_record(run, entry.ident))])
        end = yield from stream(run, tier, "tests", end)
    yield Step("suite", "run-tests", [("TESTS", run.suite)])
    yield commit_step("suite-commit", "suite: test fixes")
    base = run.start
    made_commit = False
    for number in range(1, FINAL_ROUNDS + 1):
        label = f"final-r{number}"
        commits = yield from checkpoint(run, label, base)
        made_commit = made_commit or bool(commits)
        if round_ends(run, label):
            break
        base = reviewed_head(run, label)
    if made_commit:
        yield Step("final-suite", "run-tests", [("TESTS", run.suite)])
        yield commit_step("final-suite-commit", "final-suite: test fixes")


def stream(run, tier, name, end):
    """Yields the commit of a stream of the tier, then its checkpoint, whose review starts at end.
    Returns the commit that ends the checkpoint, or end when the stream commit is empty."""
    label = f"t{tier.number}-{name}"
    yield commit_step(label + "-commit", f"{label}: {tier.title}")
    commit = run.latest(label + "-commit")
    if commit.result == "empty":
        return end
    commits = yield from checkpoint(run, label, end)
    return commits[-1].commit if commits else commit.commit


def checkpoint(run, label, base):
    """Yields the steps of the checkpoint of label, whose review starts at base. Returns the rows of
    its fixes commit and user commit that made a commit, in order."""
    review, validate, fix = run.skill_names()
    prompt = f"/{review} {run.branch} {base} --work-dir {run.work_dir}"
    prompt += " --spec " + (run.spec or "none")
    prompt += f" --plan {run.plan_path} --label {label} --no-fetch"
    yield child_step(run, label + "-review", prompt, lambda: new_review(run, label))
    folder = review_folder(run, label)
    yield child_step(run, label + "-validate", f"/{validate} {folder}",
                     lambda: [] if summary_line(folder, "Verdicts: 0 open,") else None)
    yield child_step(run, label + "-fix", f"/{fix} --auto {folder}",
                     lambda: [] if fixes_finished(summary_line(folder, "Statuses: ")) else None)
    commands = [] if run.passed(label + "-tests") else review_tests(folder)
    if commands:
        yield Step(label + "-tests", "run-tests", [("TESTS", command) for command in commands])
    else:
        yield Step(label + "-tests", "run-tests", perform=lambda step: None, detail="TESTS: none")
    yield commit_step(label + "-fixes-commit", label + ": review fixes")
    yield Step(label + "-gate", "gate", perform=lambda step: gate(run, step, label, folder))
    if any(row.step == label + "-gate" and row.result == "stop" for row in run.log.rows):
        yield commit_step(label + "-user-commit", label + ": fixes from the user")
    return round_commits(run, label)


def commit_step(ident, message):
    return Step(ident, "commit", [("MESSAGE", message)])


def child_step(run, ident, prompt, verify):
    return Step(ident, "child", [
        ("PROMPT", prompt), ("LOG", log_file(run, ident + ".json"))], verify=verify)


def log_file(run, name):
    return os.path.join(run.work_dir, "logs", name)


def interface_file(run, tier):
    return os.path.join(run.work_dir, "interfaces", f"t{tier.number}.md")


def agent_record(run, ident):
    return os.path.join(run.work_dir, "agent-tests", ident + ".md")


def review_folder(run, label):
    """Returns the absolute path of the review directory that the label's review row records."""
    return os.path.join(run.work_dir, run.newest_ok(label + "-review").value("REVIEW"))


def round_commits(run, label):
    """Returns the rows of the label's fixes commit and user commit that made a commit."""
    rows = [run.latest(label + suffix) for suffix in ("-fixes-commit", "-user-commit")]
    return [row for row in rows if row and row.result == "ok"]


def round_ends(run, label):
    """Tells whether the final loop ends after the round of label, by the rule that the loop ends after the last round, a round without commits, or a round
    without a fixed Major row."""
    return (label == f"final-r{FINAL_ROUNDS}" or not round_commits(run, label)
            or not fixed_major(run, label))


def fixed_major(run, label):
    """Tells whether the fixes.md of the label's review has a fixed row of Major or higher severity.
    A severity outside BELOW_MAJOR counts as Major."""
    return any(severity not in BELOW_MAJOR and status == "fixed"
               for severity, status in fixes_rows(review_folder(run, label)))


def reviewed_head(run, label):
    """Returns the head that the label's review reviewed: the newest commit recorded before the row
    of that review."""
    row = run.newest_ok(label + "-review")
    return run.last_commit(run.log.rows.index(row))


def new_review(run, label):
    """Returns the REVIEW detail line of the highest-numbered review directory of the label that
    holds report.md and that no row records, or None when there is none."""
    recorded = {value for row in run.log.rows for value in row.values("REVIEW")}
    pattern = re.compile(fr"^(\d+)-{re.escape(label)}$")
    # prepare-review.sh puts the review directories in the work directory itself when its name is
    # reviews.
    named_reviews = os.path.basename(run.work_dir) == "reviews"
    reviews = run.work_dir if named_reviews else os.path.join(run.work_dir, "reviews")
    found = []
    for name in os.listdir(reviews) if os.path.isdir(reviews) else []:
        match = pattern.match(name)
        relative = name if named_reviews else "reviews/" + name
        if match and relative not in recorded and os.path.isfile(
                os.path.join(reviews, name, "report.md")):
            found.append((int(match.group(1)), relative))
    return ["REVIEW: " + max(found)[1]] if found else None


def summary(folder):
    return subprocess.run((sys.executable, os.path.join(SCRIPTS, "triage.py"), "summary", folder),
                          capture_output=True, encoding="utf-8", errors="surrogateescape")


def summary_line(folder, prefix):
    """Returns the first line of triage.py summary that starts with prefix, or None when there is
    none or the summary fails."""
    result = summary(folder)
    if result.returncode != 0:
        return None
    return next((line for line in result.stdout.split("\n") if line.startswith(prefix)), None)


def fixes_finished(statuses):
    """Tells whether a Statuses: line exists and counts no queued or in-progress row."""
    return statuses is not None and not re.search(r"\b(queued|in-progress)\b", statuses)


def needs_you(lines):
    """Returns the cells of each line under "Needs you:" in the lines of triage.py summary."""
    if "Needs you:" not in lines:
        return []
    found = lines[lines.index("Needs you:") + 1:]
    return [cells for cells in (line.split(" | ", 3) for line in found) if len(cells) == 4]


def fixes_lines(folder):
    """Returns the lines of the review's fixes.md, or no line when it is missing."""
    try:
        with open(os.path.join(folder, "fixes.md"), **ENCODING) as handle:
            return handle.read().split("\n")
    except OSError:
        return []


def fixes_rows(folder):
    """Returns (Severity, Status) for each row of the table of the review's fixes.md."""
    lines = fixes_lines(folder)
    found = []
    for line in table_lines(lines, 0) if lines and lines[0].startswith("| ID |") else []:
        cells = [cell.strip() for cell in split_row(line.rstrip())]
        if len(cells) >= 5:
            found.append((cells[2], cells[4]))
    return found


def review_tests(folder):
    """Returns the distinct commands of the - Tests: lines of the review's fixes.md, in order. A
    line's command is its text before the last " — ", without surrounding backticks."""
    commands = []
    for line in fixes_lines(folder):
        if not line.startswith("- Tests: "):
            continue
        text, dash, _ = line[len("- Tests: "):].rpartition(" — ")
        command = text.strip().strip("`").strip()
        if dash and command and command != "none" and command not in commands:
            commands.append(command)
    return commands


def gate(run, step, label, folder):
    """Returns the Stop of a gate that finds a Blocking or Major row under "Needs you", or a queued
    or in-progress row, or a failing summary. Returns None when the gate passes."""
    result = summary(folder)
    causes = []
    if result.returncode != 0:
        lines = result.stderr.strip().splitlines() or [f"exit {result.returncode}"]
        causes.append("triage.py summary failed: " + lines[-1])
    else:
        lines = result.stdout.split("\n")
        rows = [f"{cells[0]} ({cells[1]}, {cells[2]})" for cells in needs_you(lines)
                if cells[1] not in BELOW_MAJOR]
        if rows:
            causes.append(f"{', '.join(rows)} {'needs' if len(rows) == 1 else 'need'} you")
        statuses = next((line for line in lines if line.startswith("Statuses: ")), "")
        left = re.findall(r"(\d+) (queued|in-progress)\b", statuses)
        if left:
            causes.append("fixes.md holds " + " and ".join(
                f"{count} {status} row{'' if count == '1' else 's'}"
                for count, status in left))
    if not causes:
        return None
    return Stop(step.ident, f"{label} gate: {'; '.join(causes)}", folder,
                f"In {run.worktree}, run /{run.skill_names()[2]} {folder}", "gate")


def current(run, act=False):
    """Returns the first step that has not passed: a Step to perform, a Stop for next to record, or
    None when no step is left. With act, performs each step that next does itself, and appends its
    row to the log in memory."""
    for step in sequence(run):
        if isinstance(step, Stop):
            return step
        if run.passed(step.ident):
            continue
        found = attempt(run, step, run.tries(step.ident))
        if found is not step or step.perform is None or not act:
            return found
        stop = step.perform(step)
        if stop:
            return stop
        run.log.rows.append(Row(step.ident, step.attempt, "ok", "", step.detail))
    return None


def attempt(run, step, tries):
    """Returns the step at the attempt after its rows in tries, or what follows its newest row when
    that row failed. With no row in tries, returns the triage or fixtures extension that a stop
    interrupted, else the step."""
    step.attempt = len(tries) + 1
    if stopped_red(run, step):
        return rerun(run, step, tries)
    if tries:
        return after(run, step, tries)
    newest = run.latest(step.ident)
    if newest and newest.result in ("red", "mismatch", "needs-fixture"):
        return after(run, step, [newest])
    return step


def stopped_red(run, step):
    """Tells whether the newest stop or ok row of the step is a stop for red tests or a deviation.
    An agent-test step runs its test again after such a stop, so it is left out."""
    for row in reversed(run.log.rows):
        if row.step == step.ident and row.result in ("ok", "stop"):
            return (row.result == "stop" and row.value("CAUSE") in RERUN
                    and step.kind != "agent-test")
    return False


def rerun(run, step, tries):
    """Returns the step as a run-tests step with its recorded tests, or the Stop of a red row in
    tries."""
    found = step
    if step.kind != "run-tests":
        commands = next((row.values("TESTS") for row in reversed(run.log.rows)
                         if row.step == step.ident and row.values("TESTS")), [])
        found = Step(step.ident, "run-tests", [("TESTS", command) for command in commands])
        found.attempt = step.attempt
    if not tries:
        return found
    return red(run, step.ident, tries[-1], "the tests are red again after the stop",
               "; ".join(value for key, value in found.keys if key == "TESTS"))


def after(run, step, tries):
    """Returns what follows the newest row of the step, which failed: the step again, a triage
    step, a fixtures extension, or a Stop."""
    row = tries[-1]
    keys = dict(step.keys)
    if row.result == "blocked":
        return Stop(step.ident, f"{step.ident}: {'; '.join(row.values('REASON'))}",
                    keys["PLAN_FILE"], "Resolve the reason", "blocked")
    if step.kind == "probe":
        return Stop(step.ident, "probe: " + "; ".join(row.values("REASON")),
                    keys["LOG"], "Fix the cause in the settings", "probe")
    if step.kind == "find-tests":
        return Stop(step.ident, "test-commands: " + "; ".join(row.values("REASON")),
                    run.log.path, "Add the command that runs the whole suite, and the form that "
                    "runs a subset of the tests, to the project guidance, such as CLAUDE.md",
                    "test-commands")
    if step.ident == "baseline":
        failed = row.values("FAILED")
        return Stop(step.ident, "baseline: " + ("; ".join(failed) or "the suite is red"),
                    run.suite, f"Fix the failures in {run.worktree}. The changes join the first "
                               "commit", "baseline")
    if step.kind == "run-tests" or (step.kind == "tests" and row.result == "red"):
        return triage(run, step, row)
    if step.kind == "agent-test":
        if len(tries) < ATTEMPTS:
            return triage(run, step, row)
        return Stop(step.ident, f"{step.ident}: the agent test is a mismatch at attempt {ATTEMPTS}",
                    keys["OUTPUT"], f"Fix the code in {run.worktree}", "mismatch")
    if row.result == "needs-fixture":
        if [found.result for found in tries].count("needs-fixture") < ATTEMPTS:
            return extend(run, step, row)
        return Stop(step.ident, f"{step.ident}: the tests need a fixture again: "
                                f"{'; '.join(row.values('REASON'))}",
                    keys["PLAN_FILE"], "Resolve the reason", "needs-fixture")
    if len(tries) < ATTEMPTS:
        step.keys += [("TESTS", command) for command in row.values("TESTS")]
        return step
    if step.kind == "interface":
        return Stop(step.ident, f"{step.ident}: the interface agent wrote no snapshot in "
                                f"{ATTEMPTS} attempts", keys["OUTPUT"], "Check the output of the "
                                                                        "interface agent",
                    "interface")
    if step.kind == "child":
        return Stop(step.ident, f"{step.ident}: the child failed its check in {ATTEMPTS} attempts",
                    keys["LOG"], "Read the log", "child")
    return red(run, step.ident, row, f"the tests are red at attempt {ATTEMPTS}",
               "; ".join(row.values("TESTS")))


def red(run, ident, row, cause, detail):
    """Returns the Stop of a step whose tests are red at the end of their row."""
    failed = row.values("FAILED")
    reasons = ": " + "; ".join(failed) if failed else ""
    return Stop(ident, f"{ident}: {cause}{reasons}", detail, "Fix the code in "
                                                             f"{run.worktree}", "red")


def triage(run, step, row):
    """Returns what follows the red or mismatch row of a step: its triage step, the step again after
    the triage of an agent test passed, or a Stop."""
    keys = [("FOR", step.ident), ("PLAN_FILE", tier_file(run, step.ident))]
    if step.kind == "agent-test":
        commands = []
        keys.append(("RECORD", dict(step.keys)["OUTPUT"]))
    else:
        commands = row.values("TESTS") if step.kind == "tests" else [
            value for key, value in step.keys if key == "TESTS"]
        keys += [("TESTS", command) for command in commands]
    found = Step(step.ident + "-triage", "triage", keys)
    tries = run.tries_after(found.ident, row)
    found.attempt = len(tries) + 1
    newest = tries[-1] if tries else Row(found.ident, 0, "")
    if newest.result == "ok":
        return step
    if newest.result == "blocked":
        return after(run, found, tries)
    detail = "; ".join(commands) or dict(keys).get("RECORD")
    if newest.result == "deviation":
        return Stop(step.ident, f"{step.ident}: deviation: {'; '.join(newest.values('DEVIATION'))}",
            detail, f"Fix the code in {run.worktree}, or remove the case", "deviation")
    if len(tries) < ATTEMPTS:
        return found
    return red(run, step.ident, newest, f"the tests are red after {ATTEMPTS} triages",
               detail)


def extend(run, step, row):
    """Returns what follows the needs-fixture row of a tests step: its fixtures extension, or the
    tests step again once the extension passed."""
    keys = dict(step.keys)
    found = Step(f"t{keys['TIER']}-fixtures-extend", "fixtures", [
        ("TIER", keys["TIER"]), ("PLAN_FILE", keys["PLAN_FILE"]),
        ("REQUEST", "; ".join(row.values("REASON")))])
    tries = run.tries_after(found.ident, row)
    if tries and tries[-1].result == "ok":
        return step
    return attempt(run, found, tries)


def tier_file(run, ident):
    """Returns the file that holds the tier of a step ID that starts with t<n>-, else the plan."""
    match = re.match(r"t(\d+)-", ident)
    files = [tier.source.name for tier in run.plan.tiers
             if match and tier.number == int(match.group(1))]
    return files[0] if files else run.plan_path


def record_stop(run, stop, number):
    """Appends the row of the stop at attempt number, sets the Status line, and writes the log.
    Returns the row."""
    row = Row(stop.step, number, "stop", "", "\n".join((
        "REASON: " + stop.reason, "DETAIL: " + stop.detail,
        f"NEXT: {stop.what_next}. Then run /implement {run.plan_path}.",
        "CAUSE: " + stop.cause)))
    run.log.rows.append(row)
    run.log.header["Status"] = f"stopped at `{stop.step}`"
    run.log.write()
    return row


def print_stop(row):
    print("STEP=stopped")
    for key in ("REASON", "DETAIL", "NEXT"):
        print(f"{key}={row.value(key)}")


def command_next(log_path):
    run = Run(log_path)
    if run.complete:
        print("STEP=done")
        return 0
    if run.stopped:
        print_stop(run.log.rows[run.stop_index])
        return 0
    count = len(run.log.rows)
    found = current(run, act=True)
    if isinstance(found, Stop):
        print_stop(record_stop(run, found, max(1, len(run.tries(found.step)))))
        return 0
    if found is None:
        run.log.batch = final_batch(run)
        run.log.header["Status"] = "complete"
        run.log.write()
        print("STEP=done")
        return 0
    if len(run.log.rows) > count:
        run.log.write()
    keys = [("STEP", found.ident), ("KIND", found.kind), ("ATTEMPT", str(found.attempt)),
            ("WORK_DIR", run.work_dir), ("WORKTREE", run.worktree), ("SPEC", run.spec or "none"),
            ("SUBSET", run.subset)] + found.keys
    for key, value in keys:
        print(f"{key}={value}")
    return 0


def final_batch(run):
    """Returns the text of the Final Batch section, after its heading."""
    lines = ["", f"Branch `{run.branch}`, in `{run.worktree}`."]
    log = git_or_fail(run.worktree, "log", "--reverse", "--format=- `%h` %s",
                      f"{run.start}..{run.last_commit()}")
    lines += ["", "### Commits", ""] + (log.splitlines() or ["None."])
    lines += ["", "### Review Rows Below Major", ""]
    reviews = dict.fromkeys(value for row in run.log.rows if row.result == "ok"
                            for value in row.values("REVIEW"))
    below = []
    for review in reviews:
        result = summary(os.path.join(run.work_dir, review))
        rows = [" | ".join(cells) for cells in needs_you(result.stdout.split("\n"))
                if cells[1] in BELOW_MAJOR] if result.returncode == 0 else []
        if rows:
            status = review + "/status.md"
            below += [f"[{status}]({status})", ""] + ["- " + row for row in rows] + [""]
    lines += below[:-1] or ["None."]
    removed = [value for row in run.log.rows if row.step.endswith("-triage")
               for value in row.values("REMOVED")]
    lines += ["", "### Removed Test Cases", ""] + (["- " + value for value in removed] or ["None."])
    lines += ["", "### Human Tests", ""]
    agents = []
    humans = []
    for tier in run.plan.tiers:
        for entry in tier.entries:
            if entry.kind == "T" and entry.test_kind == "agent":
                if run.passed(f"t{tier.number}-{entry.ident}"):
                    agents.append(f"[{entry.ident}](agent-tests/{entry.ident}.md)")
            if entry.kind == "T" and entry.test_kind == "human":
                humans += [entry.text.split("\n")[0], ""] + [
                    f"- **{name}.** {entry.field(name).value.strip()}"
                    for name in ("Setup", "Action", "Expected")] + [""]
    lines += humans[:-1] or ["None."]
    listed = ": " + ", ".join(agents) if agents else "."
    lines += ["", "### Agent Tests", "", f"{len(agents)} passed{listed}"]
    suite = [row for row in run.log.rows if row.step in WHOLE_SUITE][-1]
    outcome = "ok" if run.passed(suite.step) else suite.result
    lines += ["", "### Last Whole-Suite Run", "", f"{suite.step}: {outcome}"]
    uncovered = [git_or_fail(run.worktree, "rev-parse", "--short", row.commit)
                 for row in uncovered_commits(run)]
    if uncovered:
        lines += ["", "### Unreviewed Commits", "", "No review covered "
                  f"{'this commit' if len(uncovered) == 1 else 'these commits'}: "
                  f"{', '.join(f'`{commit}`' for commit in uncovered)}."]
    lines += ["", "Nothing was pushed or merged."]
    return "\n".join(lines) + "\n"


def uncovered_commits(run):
    """Returns the commit rows that no review covered: the commits of
    final round 3 when its fixes.md has a fixed Blocking or Major row, and an ok
    final-suite-commit."""
    label = f"final-r{FINAL_ROUNDS}"
    rows = round_commits(run, label)
    if rows and not fixed_major(run, label):
        rows = []
    final_suite = run.latest("final-suite-commit")
    if final_suite and final_suite.result == "ok":
        rows.append(final_suite)
    return rows


def missing_lines(kind, result, detail):
    keys = [key for key, _ in detail_pairs(detail)]
    missing = [f"a {key} line" for key in RESULTS[kind][result] if key not in keys]
    if kind == "probe" and result == "ok":
        names = skill_names([value for key, value in detail_pairs(detail) if key == "SKILL"])
        missing += [f"a SKILL line for {skill}" for skill, name in zip(SKILLS, names) if not name]
    return missing


def check_step(run, step_id):
    """Returns the current Step when it is step_id. Raises Refused otherwise."""
    if run.complete:
        raise Refused("the run is complete")
    if run.stopped:
        raise Refused(f"the run is stopped at {run.log.rows[run.stop_index].step}. Run resume "
                      "first")
    found = current(run)
    if found is None:
        raise Refused("no step is left. Run next")
    if isinstance(found, Stop):
        raise Refused(f"the run stops at {found.step}. Run next to record the stop")
    if found.ident != step_id:
        raise Refused(f"the current step is {found.ident}")
    if found.perform is not None:
        raise Refused(f"next does {step_id} itself. Run next")
    return found


def check_record(run, step_id, result, detail):
    """Returns the current Step when record takes the result. Raises Refused otherwise."""
    found = check_step(run, step_id)
    if found.kind == "commit":
        raise Refused("a commit step takes no result. Run run.py commit")
    if result not in RESULTS[found.kind]:
        raise Refused(f"a {found.kind} step takes {' or '.join(RESULTS[found.kind])}")
    missing = missing_lines(found.kind, result, detail)
    if missing:
        raise Refused(f"the details lack {', '.join(missing)}")
    return found


def command_record(log_path, step_id, result):
    lines = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\n")
    detail = "\n".join(line for line in (line.removesuffix("\r") for line in lines)
                       if DETAIL_LINE.match(line))
    run = Run(log_path)
    try:
        step = check_record(run, step_id, result, detail)
    except Refused as refused:
        print(f"record refuses {result} for {step_id}, because {refused}.")
        return 1
    row = Row(step_id, step.attempt, result, "", detail)
    if result == "done":
        added = step.verify()
        row.result = "failed" if added is None else "ok"
        row.detail = "\n".join(line for line in [detail] + (added or []) if line)
    run.log.rows.append(row)
    if step_id == "probe" and result == "ok":
        names = skill_names(row.values("SKILL"))
        run.log.header["Skills"] = ", ".join(f"`{name}`" for name in names)
    if step_id == "test-commands" and result == "ok":
        run.log.header["Tests"] = f"suite `{row.value('SUITE')}`; subset `{row.value('SUBSET')}`"
    run.log.write()
    print("RESULT=" + row.result)
    return 0


def head_is_newer(run):
    """Tells whether the worktree's HEAD descends from the last recorded commit and differs from it,
    as after a commit that the user made."""
    head = git_or_fail(run.worktree, "rev-parse", "HEAD")
    last = git_or_fail(run.worktree, "rev-parse", run.last_commit() + "^{commit}")
    return head != last and git(run.worktree, "merge-base", "--is-ancestor", last,
                                head).returncode == 0


def command_commit(log_path, step_id):
    run = Run(log_path)
    try:
        step = check_step(run, step_id)
        if step.kind != "commit":
            raise Refused(f"it is a {step.kind} step. Report its result with run.py record")
    except Refused as refused:
        print(f"commit refuses {step_id}, because {refused}.")
        return 1
    git_or_fail(run.worktree, "add", "-A")
    staged = git(run.worktree, "diff", "--cached", "--quiet")
    if staged.returncode not in (0, 1):
        fail(f"git diff failed in {run.worktree}: {' '.join(staged.stderr.split())}")
    commit = ""
    if staged.returncode == 1:
        git_or_fail(run.worktree, "commit", "-q", "-m", dict(step.keys)["MESSAGE"])
        commit = git_or_fail(run.worktree, "rev-parse", "HEAD")
    elif head_is_newer(run):
        commit = git_or_fail(run.worktree, "rev-parse", "HEAD")
    row = Row(step_id, step.attempt, "ok" if commit else "empty", commit, "")
    run.log.rows.append(row)
    run.log.write()
    print("RESULT=" + row.result)
    if commit:
        print("COMMIT=" + commit)
    return 0


def command_batch(log_path):
    log = read_log(log_path)
    if log.header.get("Status") != "complete":
        print(f"batch refuses {log_path}, because the run is not complete. Run next until it "
              "prints "
              f"STEP=done.")
        return 1
    sys.stdout.write(BATCH_HEADING + "\n" + log.batch)
    return 0


def command_resume(log_path):
    run = Run(log_path)
    if run.complete:
        print("RESULT=ok")
        return 0
    number = len(run.tries("resume")) + 1
    hashes = plan_hashes(run.plan)
    stop = check_worktree(run) or check_plan_changes(run, hashes)
    if stop:
        print_stop(record_stop(run, stop, number))
        return 1
    run.log.hashes = hashes
    run.log.rows.append(Row("resume", number, "ok"))
    run.log.header["Status"] = "running"
    run.log.write()
    print("RESULT=ok")
    return 0


def resume_stop(reason, detail, what_next):
    return Stop("resume", "resume: " + reason, detail, what_next, "resume")


def check_worktree(run):
    """Returns the Stop of the first check of the worktree that fails: it is a git worktree, it is
    on the run's branch, and its HEAD descends from the last recorded commit. Else returns None."""
    top = git(run.worktree, "rev-parse", "--show-toplevel")
    found = os.path.realpath(top.stdout.strip()) if top.returncode == 0 else None
    if found != os.path.realpath(run.worktree):
        return resume_stop(f"the worktree {run.worktree} is missing, or is not a git worktree",
                           run.worktree, f"Restore the git worktree of the branch {run.branch} at "
                                         f"{run.worktree}")
    branch = git(run.worktree, "symbolic-ref", "--quiet", "--short", "HEAD")
    if branch.returncode != 0 or branch.stdout.strip() != run.branch:
        on = "the branch " + branch.stdout.strip() if branch.returncode == 0 else "no branch"
        return resume_stop(f"the worktree is on {on}, not on the run's branch "
                           f"{run.branch}", run.worktree,
                           f"In {run.worktree}, check out the branch {run.branch}")
    last = run.last_commit()
    if git(run.worktree, "merge-base", "--is-ancestor", last, "HEAD").returncode != 0:
        return resume_stop(f"the worktree's HEAD does not descend from {last}, the last commit of "
                           "the run", run.worktree, f"In {run.worktree}, reset the branch "
                                                    f"{run.branch} to {last} or to a "
                           f"commit after it")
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


# The characters that reach the child step's prompt without shell expansion or splitting.
SAFE_PROMPT_TEXT = re.compile(r"^[\w./@+-]+$")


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
        if value and not SAFE_PROMPT_TEXT.match(value):
            raise Refused(f"the {label} {value} holds a character outside letters, digits, and . / "
                          "_ @ + -. The shell would expand or split it in the child step's prompt. "
                          "Rename it")
    if git(root, "show-ref", "--verify", "--quiet", "refs/heads/" + branch).returncode == 0:
        raise Refused(f"the branch {branch} exists. Choose a new branch name")
    worktree = os.path.join(work_dir, "worktree")
    if os.path.lexists(worktree):
        raise Refused(f"{worktree} exists, so the folder may hold another run. Move the plan to a "
                      "folder without a worktree folder")
    return plan, root, start.stdout.strip()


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
    log = Log(run_log_path(plan_path), plan.title, header, [], plan_hashes(plan), "")
    log.write()
    print("RUN_LOG=" + log.path)
    return 0


COMMANDS = {
    "init": (command_init, 2, "the plan and the branch"),
    "resume": (command_resume, 1, "the run log"),
    "next": (command_next, 1, "the run log"),
    "record": (command_record, 3, "the run log, the step, and the result"),
    "commit": (command_commit, 2, "the run log and the step"),
    "batch": (command_batch, 1, "the run log"),
}


def main(argv):
    sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape")
    if not argv or argv[0] not in COMMANDS:
        problem = "run.py needs a command" if not argv else f"run.py has no command {argv[0]}"
        sys.stderr.write(f"ERROR: {problem}.\n{USAGE}\n")
        return 2
    command, wanted, names = COMMANDS[argv[0]]
    if len(argv) - 1 != wanted:
        plural = "" if wanted == 1 else "s"
        sys.stderr.write(f"ERROR: run.py {argv[0]} takes {wanted} argument{plural}, {names}, "
                         f"but got {len(argv) - 1}.\n{USAGE}\n")
        return 2
    return command(*argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
