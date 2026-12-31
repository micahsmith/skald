"""The run log, its replay, and the review steps that every flow's run.py shares. A flow subclasses
Run, and passes its class and its own commands to main.

Exit codes: 0 done, 1 refused with the reason on stdout, 2 cannot run with one ERROR: line on
stderr.
"""

import collections
import functools
import json
import math
import os
import re
import subprocess
import sys

# triage.py sits beside the link to this file, not beside its target, so the path stays unresolved.
SCRIPTS = os.path.dirname(os.path.abspath(__file__))
DETAIL_LINE = re.compile(r"^([A-Z][A-Z_]*):( |$)")
ENTRY_HEADING = re.compile(r"^### \[([A-Z]+-[0-9]+)\]")
HEADER_LINE = re.compile(r"^- \*\*([A-Za-z ]+):\*\* (.*)$")
STEP_HEAD = "| Step | Attempt | Result | Commit | Detail |"
HASH_HEAD = "| Entry | Hash |"
BATCH_HEADING = "## Final Batch"
SkillNames = collections.namedtuple("SkillNames", ("review", "validate", "fix"))
SKILLS = SkillNames(review="deep-review", validate="validate-review", fix="fix-review")
# The texts that each skill's SKILL.md MUST hold, or the probe refuses the skill as outdated: every
# option that a flow passes to the skill, and a word for a behavior that no option shows.
# assert_probe_covers_prompts in tests/flow-helpers.sh compares the options with the prompts.
PROBE_TEXTS = {
    SKILLS.review: ("--work-dir", "--base", "--spec", "--plan", "--label", "--min-sev", "--focus",
                    "--no-fetch"),
    SKILLS.validate: ("unchecked",),
    SKILLS.fix: ("--auto", "--min-sev", "--leave-choices", "declined"),
}
FINAL_ROUNDS = 3
ATTEMPTS = 2
# Severities rank Blocking, Major, Suggestion, Style. SEVERITIES in
# skills/validate-review/scripts/triage.py and the --min-sev case in
# skills/deep-review/scripts/prepare-review.sh copy this ranking, so the three copies MUST change
# together. BELOW_MAJOR MUST list every severity ranked after LOOP_FLOOR.
SEVERITIES = ("Blocking", "Major", "Suggestion", "Style")
BELOW_MAJOR = ("Suggestion", "Style")
LOOP_FLOOR = "Major"
# The --focus value of every review except two: the first round of the loop, and the one review of
# review-only mode. Those two reviews cover the whole branch, and only they review style and
# performance.
FOCUS = "LOG+SEC+COM+DES"


def rank(severity):
    return SEVERITIES.index(severity if severity in SEVERITIES else "Major")


# VERDICTS copies VERDICTS in skills/validate-review/scripts/triage.py. READY_VERDICTS copies the
# verdicts that first_status in triage.py gives a status of its own, and READY_STATUSES copies the
# statuses that shown_status shows for them. An issue with one of them is ready to fix. The copies
# MUST change together.
VERDICTS = ("open", "confirmed", "confirmed-alt", "rejected", "unclear", "unchecked")
READY_VERDICTS = ("confirmed", "confirmed-alt", "unchecked")
READY_STATUSES = ("validated", "unchecked")
# The verdicts that shown_status in triage.py shows as themselves. Every other verdict shows as
# validated. test_rank_and_verdict_copies_agree in tests/test-prepare-review.sh compares this copy
# with triage.py's.
SHOWN_AS_VERDICT = ("open", "rejected", "unclear", "unchecked")
# The shown statuses of triage.py summary that need the user. An issue without a fixes.md row also
# needs the user when its verdict is in READY_VERDICTS.
NEEDS_USER = ("unclear", "blocked", "awaiting-decision")
# The punctuation that reaches a child step's prompt without shell expansion or splitting, beside
# letters and digits.
SAFE_PUNCTUATION = "./_@+-"
SAFE_PROMPT_TEXT = re.compile(r"^[\w" + re.escape(SAFE_PUNCTUATION) + r"]+\Z")
# A prompt word may also carry a plugin prefix, as in code-skillset:deep-review. A colon is literal
# inside the double-quoted PROMPT of a child row.
WORD_PUNCTUATION = SAFE_PUNCTUATION + ":"
SAFE_PROMPT_WORD = re.compile(r"^[\w" + re.escape(WORD_PUNCTUATION) + r"]+\Z")


def prompt_rule(punctuation):
    """Returns the description of the characters that a refusal message shows."""
    return (f"a character outside letters, digits, and {' '.join(punctuation)}. The shell would "
            "expand or split it in the child step's prompt")


SAFE_PROMPT_RULE = prompt_rule(SAFE_PUNCTUATION)
# The causes of a stop after which the stopped step runs its recorded tests: red tests and
# deviations.
RERUN = ("red", "deviation")
# The results that record takes for each KIND, and the keys that each result's details MUST hold.
# A flow adds its own kinds. A probe's ok needs one SKILL line per name in SKILLS, which
# check_record checks. record writes done as ok or failed, after the step's verify.
RESULTS = {
    "probe": {"ok": (), "failed": ("REASON",)},
    "find-tests": {"ok": ("SUITE", "SUBSET"), "failed": ("REASON",)},
    "run-tests": {"ok": (), "red": ()},
    "triage": {"ok": (), "red": (), "deviation": ("DEVIATION",), "blocked": ("REASON",)},
    "child": {"done": ()},
}
ENCODING = {"encoding": "utf-8", "errors": "surrogateescape", "newline": ""}


def fail(message):
    sys.stderr.write(f"ERROR: {message}\n")
    sys.exit(2)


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
    """The run log. header maps each label of a - **Label:** line to its value. prefix is the text
    before the colon of the title line, and order lists the header labels in the order to write
    them. hashes is None for a log without a Hashes section."""

    def __init__(self, path, prefix, order, title, header, rows, hashes, batch):
        self.path = path
        self.prefix = prefix
        self.order = order
        self.title = title
        self.header = header
        self.rows = rows
        self.hashes = hashes
        self.batch = batch

    def render(self):
        labels = sorted(self.header, key=lambda label: (
            self.order.index(label) if label in self.order else len(self.order)))
        lines = [f"# {self.prefix}: {self.title}", ""]
        lines += [f"- **{label}:** {self.header[label]}" for label in labels]
        lines += ["", STEP_HEAD, "| --- | --- | --- | --- | --- |"]
        lines += [row.render() for row in self.rows]
        if self.hashes is not None:
            lines += ["", "## Hashes", "", HASH_HEAD, "| --- | --- |"]
            lines += [f"| {name} | `{digest}` |" for name, digest in self.hashes]
        lines += ["", BATCH_HEADING]
        return "\n".join(lines) + "\n" + self.batch

    def write(self):
        """Replaces the log in one step, so that a killed run.py leaves the old log or the new."""
        folder, name = os.path.split(self.path)
        temporary = os.path.join(folder, f".{name}.tmp")
        # A repository can plant a symlink at this name, and mode "x" refuses to follow one.
        try:
            os.remove(temporary)
        except FileNotFoundError:
            pass
        with open(temporary, "x", **ENCODING) as handle:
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
    """A check of a command failed. The message names the cause."""


class Stop:
    """A stop that next records. what_next is the NEXT text before "Then run"."""

    def __init__(self, step, reason, detail, what_next, cause):
        self.step = step
        self.reason = reason
        self.detail = detail
        self.what_next = what_next
        self.cause = cause


def resume_stop(reason, detail, what_next):
    return Stop("resume", "resume: " + reason, detail, what_next, "resume")


def unsafe_text_message(what, value, punctuation=SAFE_PUNCTUATION, remedy="Rename it"):
    """Returns the message that refuses a value that SAFE_PROMPT_TEXT rejects. A caller that
    checks a wider pattern passes that pattern's punctuation."""
    return f"the {what} {value} holds {prompt_rule(punctuation)}. {remedy}"


def check_log_values(log_path, pairs, command):
    """Refuses a run log that holds a value SAFE_PROMPT_TEXT rejects. pairs holds (name, value)
    tuples, and a falsy value is skipped. command is the run.py command that wrote the value."""
    for what, value in pairs:
        if value and not SAFE_PROMPT_TEXT.match(value):
            fail(f"the run log {log_path} holds a {what} with {SAFE_PROMPT_RULE}. "
                 f"Restore the value that run.py {command} wrote.")


def reviews_folder(folder):
    """Returns the reviews folder of the folder of --work-dir or --folder. The name test uses the
    physical path, as prepare-review.sh does, so that a symlink gets the same answer from both."""
    if os.path.basename(os.path.realpath(folder)) == "reviews":
        return folder
    return os.path.join(folder, "reviews")


def highest_number(folder, pattern):
    """Returns the highest number in group 1 of pattern among the directories of folder, or 0."""
    numbers = [int(match.group(1)) for match in map(pattern.match, os.listdir(folder))
               if match and os.path.isdir(os.path.join(folder, match.group(0)))]
    return max(numbers, default=0)


class Run:
    """A run log and the replay state of its rows. A flow subclasses it and provides these hooks:

    - TITLE: the prefix of the log title;
    - HEADER_ORDER: the order of the header lines;
    - RESULTS: the results that record takes for each kind;
    - tree: the WORKTREE key, and where commit runs;
    - work_dir: the WORK_DIR key, and the child's added folder;
    - reviews: the folder of the review directories;
    - reviews_after: the number at or below which a review directory is not new to the run. It
      defaults to 0;
    - start: the commit that last_commit returns when no row holds one;
    - spec: the SPEC key's path, or None;
    - the methods below that raise NotImplementedError.

    log_dir is the folder of the run log. A REVIEW detail line holds a path relative to it."""

    HEADER_ORDER = ()
    RESULTS = RESULTS
    reviews_after = 0

    def __init__(self, log_path):
        self.log = read_log(log_path, self.TITLE, self.HEADER_ORDER)
        self.log_dir = os.path.dirname(os.path.abspath(log_path))
        rows = self.log.rows
        self.stop_index = last_index(rows, lambda row: row.result == "stop")
        # A failed resume check stops no step, so attempt numbers count from the newest stop of a
        # step.
        self.reset_index = last_index(
            rows, lambda row: row.result == "stop" and row.step != "resume")
        self.resume_index = last_index(rows, lambda row: row.step == "resume")
        self.stopped = self.stop_index >= 0 and not any(
            row.step == "resume" and row.result == "ok" for row in rows[self.stop_index + 1:])

    def sequence(self):
        """Yields the steps of the run in order, and a Stop where the run cannot go on. A step's
        keys may depend on the steps before it, so a caller MUST NOT read past a step that has not
        passed."""
        raise NotImplementedError

    def review_prompt(self, label, base):
        """Returns the PROMPT of the review child of label, whose review starts at base, without the
        options that review_step appends."""
        raise NotImplementedError

    def plan_file(self, ident):
        """Returns the PLAN_FILE of the triage of the step ident."""
        raise NotImplementedError

    def resume_command(self):
        """Returns the command that resumes the run, without the period. A stop's NEXT puts it after
        "Then run ", and a refusal while stopped puts it after "Run"."""
        raise NotImplementedError

    def finish(self):
        """Runs once, when no step is left, before final_batch. A flow MAY do its completion work
        here."""

    def final_batch(self):
        """Returns the text of the Final Batch section, after its heading."""
        raise NotImplementedError

    def extend(self, step, row):
        """Returns what follows the needs-fixture row of a step."""
        raise NotImplementedError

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

    @functools.cached_property
    def skill_names(self):
        return skill_names(self.newest_ok("probe").values("SKILL"))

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


def read_log(path, prefix, order):
    """Reads the run log at path, whose title line starts with "# <prefix>: "."""
    try:
        with open(path, **ENCODING) as handle:
            text = handle.read()
    except OSError as err:
        fail(f"cannot read the run log {path}: {err.strerror or err}. Pass the RUN_LOG path that "
             "run.py printed.")
    lines = text.split("\n")
    title = f"# {prefix}: "
    if not lines[0].startswith(title) or STEP_HEAD not in lines or BATCH_HEADING not in lines:
        fail(f"{path} is not a run log that run.py wrote. Pass the RUN_LOG path that run.py "
             "printed.")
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
            if commit and not re.fullmatch(r"[0-9a-f]+", commit):
                fail(f"the run log {path} holds a Commit cell that is not a commit hash. Restore "
                     "the value that run.py wrote.")
            detail = unescape(unpad("|".join(cells[4:])))
            rows.append(Row(step, int(attempt), result, commit, detail))
    hashes = None
    if HASH_HEAD in lines:
        hashes = []
        for line in table_lines(lines, lines.index(HASH_HEAD)):
            cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
            if len(cells) == 2:
                hashes.append((cells[0], cells[1].strip("`")))
    marker = f"\n{BATCH_HEADING}\n"
    batch = text.split(marker, 1)[1] if marker in text else ""
    return Log(path, prefix, order, lines[0][len(title):], header, rows, hashes, batch)


def table_lines(lines, head):
    """Returns the body rows of the table whose head is at index head."""
    body = []
    for line in lines[head + 2:]:
        if not line.startswith("|"):
            break
        body.append(line)
    return body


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


def skill_names(values):
    """Returns the first value that names each skill of SKILLS, with or without a prefix, or None
    for a skill that no value names."""
    def first(skill):
        return next((value for value in values if value == skill or value.endswith(":" + skill)),
                    None)

    return SkillNames._make(first(skill) for skill in SKILLS)


def loop(run, labels, check_label, base):
    """Yields the shared review loop. It yields a round for each label. The review of the first
    round starts at base and has no focus. Every later review has FOCUS. The loop ends after the
    last label, after a round without a commit, or after a round without a fixed Major row. It then
    yields the polish pass of each round. It yields the final suite when a round or a polish pass
    made a commit. It yields the final check, labeled check_label, when a commit follows the head
    that the last round reviewed."""
    if not labels:
        fail("loop needs at least one round label")
    made_commit = False
    rounds = []
    for label in labels:
        focus = FOCUS if rounds else None
        rounds.append(label)
        commits = yield from checkpoint(run, label, base, floor=LOOP_FLOOR, focus=focus)
        made_commit = made_commit or bool(commits)
        if not commits or run.newest_ok(label + "-gate").value("FIXED_MAJOR") != "yes":
            break
        base = reviewed_head(run, label)
    for label in rounds:
        commits = yield from polish(run, label)
        made_commit = made_commit or bool(commits)
    if made_commit:
        yield Step("final-suite", "run-tests", [("TESTS", run.suite)])
        yield commit_step("final-suite-commit", "final-suite: test fixes")
    head = reviewed_head(run, rounds[-1])
    if run.last_commit() != head:
        yield review_step(run, check_label, head, floor=LOOP_FLOOR, focus=FOCUS)
        yield validate_step(run, check_label, review_folder(run, check_label))


def checkpoint(run, label, base, floor=None, *, focus, stop_undecided=False):
    """Yields the steps of the checkpoint of label, whose review starts at base and has focus, a
    --focus list or None. Its fix child adds no fixes.md row for an issue below floor, a severity or
    None. With stop_undecided, its gate also stops for an awaiting-decision issue of any severity.
    Returns the rows of its fixes commit and user commit that made a commit, in order."""
    yield review_step(run, label, base, focus=focus)
    folder = review_folder(run, label)
    yield validate_step(run, label, folder)
    return (yield from fix_pass(run, label, folder, prefix=label, child_ident=label + "-fix",
                                commit_ident=label + "-fixes-commit",
                                message=label + ": review fixes", floor=floor,
                                stop_undecided=stop_undecided))


def polish(run, label):
    """Yields the polish pass of the round of label when the round's gate counted a validated or
    unchecked issue, which is a confirmed or unchecked issue without a fixes.md row. The pass leaves
    each choice to the user, because no review round follows it. Returns the rows of its commits
    that made a commit."""
    # The polish child adds a fixes.md row for each validated or unchecked issue, so a recount
    # during record's replay would return 0 and drop this pass.
    if run.newest_ok(label + "-gate").value("READY") in ("", "0"):
        return []
    prefix = label + "-polish"
    folder = review_folder(run, label)
    return (yield from fix_pass(run, label, folder, prefix=prefix, child_ident=prefix,
                                commit_ident=prefix + "-commit",
                                message=label + ": polish fixes", leave_choices=True))


def fix_pass(run, label, folder, prefix, child_ident, commit_ident, message, floor=None,
             leave_choices=False, stop_undecided=False):
    """Yields the fix child of the review directory folder of label, its review tests, its commit,
    and its gate, then the user commit after a stop of the gate. The IDs of the tests, gate, and
    user commit steps start with prefix. The fix child adds no fixes.md row for an issue below
    floor, a severity or None, so those issues stay validated or unchecked. With leave_choices, the
    fix child leaves each choice awaiting-decision instead of taking the recommended option. With
    stop_undecided, the gate also stops for an awaiting-decision issue of any severity. A passing
    gate records the number of validated and unchecked issues of the directory in a READY line and
    whether fixes.md has a fixed Major row in a FIXED_MAJOR line. Returns the rows of the commit
    and the user commit that made a commit, in order."""
    option = f" --min-sev {floor}" if floor else ""
    if leave_choices:
        option += " --leave-choices"
    prompt = f"/{run.skill_names.fix} --auto{option} {folder}"
    # A pass with a floor cannot require that no issue stays validated or unchecked. Its check
    # catches a fix child that never ran only when folder has no fixes.md before the child, because
    # the Statuses: line of triage.py summary appears only once fixes.md exists.
    accept = fixes_finished if floor else fixes_complete
    yield child_step(run, child_ident, prompt,
                     lambda: [] if accept(summary_line(folder, "Statuses: ")) else None)
    commands = [] if run.passed(prefix + "-tests") else review_tests(folder)
    if commands:
        yield Step(prefix + "-tests", "run-tests", [("TESTS", command) for command in commands])
    else:
        yield Step(prefix + "-tests", "run-tests", perform=lambda step: None, detail="TESTS: none")
    yield commit_step(commit_ident, message)
    gate_id = prefix + "-gate"
    yield Step(gate_id, "gate",
               perform=lambda step: gate(run, step, prefix, folder, stop_undecided))
    user_ident = prefix + "-user-commit"
    if any(row.step == gate_id and row.result == "stop" for row in run.log.rows):
        yield commit_step(user_ident, label + ": fixes from the user")
    rows = [run.latest(ident) for ident in (commit_ident, user_ident)]
    return [row for row in rows if row and row.result == "ok"]


def review_step(run, label, base, floor=None, focus=None):
    """Returns the review child of label, whose review starts at base. floor is the lowest severity
    to report, and focus the --focus list. None leaves the option out."""
    prompt = run.review_prompt(label, base)
    if floor:
        prompt += f" --min-sev {floor}"
    if focus:
        prompt += f" --focus {focus}"
    return child_step(run, label + "-review", prompt + " --no-fetch",
                      lambda: new_review(run, label))


def validate_step(run, label, folder):
    return child_step(run, label + "-validate", f"/{run.skill_names.validate} {folder}",
                      lambda: [] if summary_line(folder, "Verdicts: 0 open,") else None)


def commit_step(ident, message):
    return Step(ident, "commit", [("MESSAGE", message)])


def child_step(run, ident, prompt, verify):
    for word in prompt.split(" "):
        if not SAFE_PROMPT_WORD.match(word):
            fail(unsafe_text_message("child prompt word", word, WORD_PUNCTUATION))
    return Step(ident, "child", [
        ("PROMPT", prompt), ("LOG", log_file(run, ident + ".json"))], verify=verify)


def child_cost(path):
    """Returns the COST value of the child whose JSON result is at path: its total_cost_usd, or
    unknown when the file holds no usable cost, as after a child that was killed."""
    try:
        with open(path, encoding="utf-8") as handle:
            result = json.load(handle)
    except (OSError, ValueError):
        return "unknown"
    cost = result.get("total_cost_usd") if isinstance(result, dict) else None
    if type(cost) not in (int, float) or not math.isfinite(cost) or cost < 0:
        return "unknown"
    return f"{cost:.4f}"


def log_file(run, name):
    return os.path.join(run.log_dir, "logs", name)


def review_folder(run, label):
    """Returns the absolute path of the review directory that the label's review row records."""
    return os.path.normpath(
        os.path.join(run.log_dir, run.newest_ok(label + "-review").value("REVIEW")))


def fixed_major(folder):
    """Tells whether the fixes.md of the review directory has a fixed row of Major or higher
    severity. A severity outside BELOW_MAJOR counts as Major."""
    return any(row.get("Severity") not in BELOW_MAJOR and row.get("Status") == "fixed"
               for row in review_table(folder, "fixes.md"))


def reviewed_head(run, label):
    """Returns the head that the label's review reviewed: the newest commit recorded before the row
    of that review."""
    row = run.newest_ok(label + "-review")
    return run.last_commit(run.log.rows.index(row))


def new_review(run, label):
    """Returns the REVIEW detail line of the highest-numbered review directory of the label that
    holds report.md, that no row records, and that is numbered above run.reviews_after, or None
    when there is none."""
    recorded = {value for row in run.log.rows for value in row.values("REVIEW")}
    pattern = re.compile(fr"^(\d+)-{re.escape(label)}$")
    found = []
    for name in os.listdir(run.reviews) if os.path.isdir(run.reviews) else []:
        match = pattern.match(name)
        if not match or int(match.group(1)) <= run.reviews_after:
            continue
        relative = os.path.relpath(os.path.join(run.reviews, name), run.log_dir)
        if relative not in recorded and os.path.isfile(
                os.path.join(run.reviews, name, "report.md")):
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


def fixes_complete(statuses):
    """Tells whether a Statuses: line passes fixes_finished and counts no row in READY_STATUSES."""
    ready = "|".join(READY_STATUSES)
    return fixes_finished(statuses) and not re.search(rf"\b({ready})\b", statuses)


def needs_you(lines):
    """Returns the cells of each line under "Needs you:" in the lines of triage.py summary."""
    if "Needs you:" not in lines:
        return []
    found = lines[lines.index("Needs you:") + 1:]
    return [cells for cells in (line.split(" | ", 3) for line in found) if len(cells) == 4]


def review_lines(folder, name):
    """Returns the lines of the review directory's file called name, or no line if it is missing."""
    try:
        with open(os.path.join(folder, name), **ENCODING) as handle:
            return handle.read().split("\n")
    except OSError:
        return []


def review_cells(line):
    """Returns the cells of a row in a file that triage.py writes. Like triage.py, it splits at each
    pipe that has no backslash before it, because triage.py escapes pipes but not backslashes."""
    return re.split(r"(?<!\\)\|", line.rstrip())[1:-1]


def review_table(folder, name):
    """Returns a list with one dict per row of the table that starts the review directory's file
    called name. Each dict maps a column name to the row's cell. A cell keeps its escaped pipes."""
    return table_rows(review_lines(folder, name))


def table_rows(lines):
    """Returns review_table's rows for the lines of a file."""
    if not lines or not lines[0].startswith("| ID |"):
        return []
    columns = [cell.strip() for cell in review_cells(lines[0])]
    return [dict(zip(columns, (cell.strip() for cell in review_cells(line))))
            for line in table_lines(lines, 0)]


def review_tests(folder):
    """Returns the distinct commands of the - Tests: lines of the review's fixes.md, in order. A
    line's command is its text before the last " — ", without surrounding backticks."""
    commands = []
    for line in review_lines(folder, "fixes.md"):
        if not line.startswith("- Tests: "):
            continue
        text, dash, _ = line[len("- Tests: "):].rpartition(" — ")
        command = text.strip().strip("`").strip()
        if dash and command and command != "none" and command not in commands:
            commands.append(command)
    return commands


def gate(run, step, prefix, folder, stop_undecided):
    """Returns the Stop of a gate that finds a Blocking or Major row under "Needs you", or a queued
    or in-progress row, or a failing summary. With stop_undecided, an awaiting-decision row of any
    severity under "Needs you" also stops the gate. Returns None when the gate passes, after it sets
    the step's detail to the number of validated and unchecked issues that triage.py summary counts
    and to whether fixes.md has a fixed Major row."""
    result = summary(folder)
    causes = []
    statuses = ""
    if result.returncode != 0:
        lines = result.stderr.strip().splitlines() or [f"exit {result.returncode}"]
        causes.append("triage.py summary failed: " + lines[-1])
    else:
        lines = result.stdout.split("\n")
        rows = [f"{cells[0]} ({cells[1]}, {cells[2]})" for cells in needs_you(lines)
                if cells[1] not in BELOW_MAJOR
                or (stop_undecided and cells[2] == "awaiting-decision")]
        if rows:
            causes.append(f"{', '.join(rows)} {'needs' if len(rows) == 1 else 'need'} you")
        statuses = next((line for line in lines if line.startswith("Statuses: ")), "")
        left = re.findall(r"(\d+) (queued|in-progress)\b", statuses)
        if left:
            causes.append("fixes.md holds " + " and ".join(
                f"{count} {status} row{'' if count == '1' else 's'}"
                for count, status in left))
    if not causes:
        found = re.findall(rf"(\d+) (?:{'|'.join(READY_STATUSES)})\b", statuses)
        # loop reads FIXED_MAJOR and polish reads READY from the round gate row, because the
        # polish pass changes fixes.md later. Nothing reads these lines of polish and tier gates.
        step.detail = (f"READY: {sum(map(int, found))}\n"
                       f"FIXED_MAJOR: {'yes' if fixed_major(folder) else 'no'}")
        return None
    return Stop(step.ident, f"{prefix} gate: {'; '.join(causes)}", folder,
                f"In {run.tree}, run /{run.skill_names.fix} {folder}", "gate")


def status_link(review):
    """Returns the lines that open a batch section: a link to the status.md of review, and a blank
    line."""
    status = review + "/status.md"
    return [f"[{status}]({status})", ""]


def recorded_reviews(run):
    """Returns the REVIEW values of the ok rows, each once, in order."""
    return list(dict.fromkeys(value for row in run.log.rows if row.result == "ok"
                              for value in row.values("REVIEW")))


def rows_below_major(run):
    """Returns the lines of the batch section "Review Rows Below Major", after its heading."""
    below = []
    for review in recorded_reviews(run):
        result = summary(os.path.join(run.log_dir, review))
        rows = [" | ".join(cells) for cells in needs_you(result.stdout.split("\n"))
                if cells[1] in BELOW_MAJOR] if result.returncode == 0 else []
        if rows:
            below += status_link(review) + ["- " + row for row in rows] + [""]
    return below[:-1] or ["None."]


def declined_section(run, tables=None):
    """Returns the lines of the batch section "Declined Issues", after its heading: for each
    recorded review with a declined issue, a link to its status.md, then its declined issues.
    tables, when given, is what review_tables returns for those reviews."""
    if tables is None:
        fixes = [(review, fix_rows(os.path.join(run.log_dir, review)))
                 for review in recorded_reviews(run)]
    else:
        fixes = [(review, rows) for review, _, rows in tables]
    lines = []
    for review, rows in fixes:
        declined = [row for row in rows if row.get("Status") == "declined"]
        if declined:
            issues = [f"- {row.get('ID')} | {row.get('Severity')} | {row.get('Title')} | "
                      f"{row.get('Reason', '—')}" for row in declined]
            lines += status_link(review) + issues + [""]
    return lines[:-1] or ["None."]


def fix_rows(folder):
    """Returns the table rows of the review's fixes.md, as review_table does. A row whose entry has
    a - Reason: line also maps Reason to that line's text."""
    lines = review_lines(folder, "fixes.md")
    reasons = {}
    ident = None
    for line in lines:
        heading = ENTRY_HEADING.match(line)
        if heading:
            ident = heading.group(1)
        elif ident and line.startswith("- Reason: "):
            reasons[ident] = line[len("- Reason: "):]
    rows = table_rows(lines)
    for row in rows:
        if first_id(row) in reasons:
            row["Reason"] = reasons[first_id(row)]
    return rows


def first_id(row):
    """Returns the first ID of a row from review_table."""
    return row.get("ID", "").split(",")[0].strip()


def is_design_level(row):
    """Tells whether the fix of a validation.md row departs from the spec or the plan, or is a
    design decision. Copies is_design_level in skills/validate-review/scripts/triage.py."""
    return row.get("Deviates") == "yes" or row.get("Judgment") == "design"


def last_suite_section(run, steps):
    """Returns the lines of the batch's Last Whole-Suite Run section. The newest row of steps
    always belongs to a passed step, because the batch comes only after every step passed."""
    suite = [row for row in run.log.rows if row.step in steps][-1]
    return ["", "### Last Whole-Suite Run", "", f"{suite.step}: ok"]


def costs_section(run):
    """Returns the lines of the batch's Child Session Costs section, from the COST value of every
    child row, failed attempts included. Costs are grouped by the last word of the step ID, such as
    review."""
    costs = {}
    for row in run.log.rows:
        for value in row.values("COST"):
            costs.setdefault(row.step.rsplit("-", 1)[-1], []).append(value)
    lines = ["", "### Child Session Costs", ""]
    if not costs:
        return lines + ["None recorded."]

    def total(values):
        known = [float(value) for value in values if value != "unknown"]
        sessions = f"{len(values)} session{'' if len(values) == 1 else 's'}"
        missing = len(values) - len(known)
        return f"${sum(known):.2f}, {sessions}" + (f", {missing} without a cost" if missing else "")

    lines += [f"- {kind}: {total(values)}" for kind, values in costs.items()]
    return lines + [f"- total: {total([value for values in costs.values() for value in values])}"]


def final_check_issues(run, label, where, rows=None):
    """Returns the lines of the batch section "Final Check Issues", after its heading: the
    confirmed, unclear, and unchecked issues at Major or above of the review directory of label,
    those that pass is_design_level first, and the command that fixes them, which ends with where.
    rows, when given, are the validation rows of that review and spare the read of its
    validation.md."""
    review = run.newest_ok(label + "-review").value("REVIEW")
    if not review:
        return ["None."]
    folder = review_folder(run, label)
    if rows is None:
        rows = review_table(folder, "validation.md")
    issues = [f"- {row.get('ID')} | {row.get('Severity')} | {row.get('Verdict')} | "
              f"{row.get('Title')}"
              for row in sorted(rows, key=lambda row: not is_design_level(row))
              if row.get("Verdict") in READY_VERDICTS + ("unclear",)
              and row.get("Severity") not in BELOW_MAJOR]
    if not issues:
        return ["None."]
    return status_link(review) + issues + [
        "", f"Run /{run.skill_names.fix} {folder} {where}."]


def review_tables(run, reviews):
    """Returns one (review, validation rows, fixes rows) tuple for each REVIEW value in reviews,
    reading each file once. The validation rows come from review_table, the fixes rows from
    fix_rows."""
    tables = []
    for review in reviews:
        folder = os.path.join(run.log_dir, review)
        tables.append((review, review_table(folder, "validation.md"), fix_rows(folder)))
    return tables


def reviews_section(tables):
    """Returns the lines of the batch section "Reviews", after its heading. tables comes from
    review_tables. Each review gets a line with a link to its status.md and its review_counts."""
    lines = [f"- [{os.path.basename(review)}]({review}/status.md): {review_counts(rows)}"
             for review, rows, _ in tables]
    return lines or ["None."]


def review_counts(rows):
    """Returns the nonzero counts of the validation.md rows of a review, by severity
    in the order of SEVERITIES, then by verdict in the order of VERDICTS, as "1 Major; 1
    confirmed". A severity outside SEVERITIES counts as Major."""
    if not rows:
        return "no issues"
    severities = [SEVERITIES[rank(row.get("Severity"))] for row in rows]
    verdicts = [row.get("Verdict") for row in rows]

    def counts(names, found):
        tally = collections.Counter(found)
        return ", ".join(f"{tally[name]} {name}" for name in names if tally[name])

    return "; ".join(part for part in (counts(SEVERITIES, severities), counts(VERDICTS, verdicts))
                     if part)


def issues_section(tables):
    """Returns the lines of the batch section "Issues That Need You", after its heading. tables
    comes from review_tables. Each review with open_issues gets a link to its status.md, then
    those issues."""
    lines = []
    for review, validation, fixes in tables:
        issues = open_issues(validation, fixes)
        if issues:
            lines += status_link(review) + issues + [""]
    return lines[:-1] or ["None."]


def open_issues(validation, fixes):
    """Returns the line "- <ID> | <Severity> | <shown status> | <title>" of each issue of a review,
    given its validation.md and fixes.md rows, that needs the user: a shown status in NEEDS_USER, or
    a verdict in READY_VERDICTS without a fixes.md row. Issues that pass is_design_level come
    first. Within each part, issues come in the order of SEVERITIES, then of validation.md. The
    shown status follows shown_status in skills/validate-review/scripts/triage.py."""
    statuses = {}
    for row in fixes:
        for ident in row.get("ID", "").split(","):
            statuses.setdefault(ident.strip(), row.get("Status"))
    found = []
    for row in validation:
        verdict = row.get("Verdict")
        status = statuses.get(first_id(row))
        shown = status or (verdict if verdict in SHOWN_AS_VERDICT else "validated")
        if shown in NEEDS_USER or (status is None and verdict in READY_VERDICTS):
            severity = row.get("Severity")
            line = f"- {row.get('ID')} | {severity} | {shown} | {row.get('Title')}"
            found.append(((not is_design_level(row), rank(severity)), line))
    return [line for _, line in sorted(found, key=lambda pair: pair[0])]


def current(run, act=False):
    """Returns the first step that has not passed: a Step to perform, a Stop for next to record, or
    None when no step is left. With act, performs each step that next does itself, and appends its
    row to the log in memory."""
    for step in run.sequence():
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
        detail = keys["PLAN_FILE"]
        if detail == "none":
            detail = "; ".join(value for key, value in step.keys if key == "TESTS") or detail
        return Stop(step.ident, f"{step.ident}: {'; '.join(row.values('REASON'))}",
                    detail, "Resolve the reason", "blocked")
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
                    run.suite, f"Fix the failures in {run.tree}. The changes join the first "
                               "commit", "baseline")
    if step.kind == "run-tests" or (step.kind == "tests" and row.result == "red"):
        return triage(run, step, row)
    if step.kind == "agent-test":
        if len(tries) < ATTEMPTS:
            return triage(run, step, row)
        return Stop(step.ident, f"{step.ident}: the agent test is a mismatch at attempt {ATTEMPTS}",
                    keys["OUTPUT"], f"Fix the code in {run.tree}", "mismatch")
    if row.result == "needs-fixture":
        if [found.result for found in tries].count("needs-fixture") < ATTEMPTS:
            return run.extend(step, row)
        return Stop(step.ident,
                    f"{step.ident}: the tests need a fixture again: "
                    f"{'; '.join(row.values('REASON'))}",
                    keys["PLAN_FILE"],
                    "Resolve the reason",
                    "needs-fixture")
    if len(tries) < ATTEMPTS:
        step.keys += [("TESTS", command) for command in row.values("TESTS")]
        return step
    if step.kind == "interface":
        return Stop(step.ident,
                    f"{step.ident}: the interface agent wrote no snapshot in {ATTEMPTS} attempts",
                    keys["OUTPUT"],
                    "Check the output of the interface agent",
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
    return Stop(ident,
                f"{ident}: {cause}{reasons}",
                detail,
                f"Fix the code in {run.tree}",
                "red")


def triage(run, step, row):
    """Returns what follows the red or mismatch row of a step: its triage step, the step again after
    the triage of an agent test passed, or a Stop."""
    keys = [("FOR", step.ident), ("PLAN_FILE", run.plan_file(step.ident))]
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
        return Stop(step.ident,
                    f"{step.ident}: deviation: {'; '.join(newest.values('DEVIATION'))}",
                    detail,
                    f"Fix the code in {run.tree}, or remove the case",
                    "deviation")
    if len(tries) < ATTEMPTS:
        return found
    return red(run, step.ident, newest, f"the tests are red after {ATTEMPTS} triages",
               detail)


def record_stop(run, stop, number):
    """Appends the row of the stop at attempt number, sets the Status line, and writes the log.
    Returns the row."""
    row = Row(stop.step, number, "stop", "", "\n".join((
        "REASON: " + stop.reason, "DETAIL: " + stop.detail,
        f"NEXT: {stop.what_next}. Then run {run.resume_command()}.",
        "CAUSE: " + stop.cause)))
    run.log.rows.append(row)
    run.log.header["Status"] = f"stopped at `{stop.step}`"
    run.log.write()
    return row


def print_stop(row):
    print("STEP=stopped")
    for key in ("REASON", "DETAIL", "NEXT"):
        print(f"{key}={row.value(key)}")


def command_next(run_class, log_path):
    run = run_class(log_path)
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
        run.finish()
        run.log.batch = run.final_batch()
        run.log.header["Status"] = "complete"
        run.log.write()
        print("STEP=done")
        return 0
    if len(run.log.rows) > count:
        run.log.write()
    keys = [("STEP", found.ident), ("KIND", found.kind), ("ATTEMPT", str(found.attempt)),
            ("WORK_DIR", run.work_dir), ("WORKTREE", run.tree), ("SPEC", run.spec or "none"),
            ("SUBSET", run.subset)] + found.keys
    for key, value in keys:
        print(f"{key}={value}")
    return 0


def missing_lines(run, kind, result, detail):
    keys = [key for key, _ in detail_pairs(detail)]
    return [f"a {key} line" for key in run.RESULTS[kind][result] if key not in keys]


def check_step(run, step_id):
    """Returns the current Step when it is step_id. Raises Refused otherwise."""
    if run.complete:
        raise Refused("the run is complete")
    if run.stopped:
        raise Refused(f"the run is stopped at {run.log.rows[run.stop_index].step}. Run "
                      f"{run.resume_command()} first")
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
    if result not in run.RESULTS[found.kind]:
        raise Refused(f"a {found.kind} step takes {' or '.join(run.RESULTS[found.kind])}")
    missing = missing_lines(run, found.kind, result, detail)
    probed = found.kind == "probe" and result == "ok"
    if probed:
        names = skill_names([value for key, value in detail_pairs(detail) if key == "SKILL"])
        missing += [f"a SKILL line for {skill}" for skill, name in zip(SKILLS, names) if not name]
    if missing:
        raise Refused(f"the details lack {', '.join(missing)}")
    if probed:
        for name in names:
            if not SAFE_PROMPT_WORD.match(name):
                raise Refused(unsafe_text_message("skill name", ascii(name)[:80], WORD_PUNCTUATION,
                                                  remedy="Disable the plugin that provides this skill"))
    return found


def command_record(run_class, log_path, step_id, result):
    lines = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\n")
    detail = "\n".join(line for line in (line.removesuffix("\r") for line in lines)
                       if DETAIL_LINE.match(line))
    run = run_class(log_path)
    try:
        step = check_record(run, step_id, result, detail)
    except Refused as refused:
        print(f"record refuses {result} for {step_id}, because {refused}.")
        return 1
    row = Row(step_id, step.attempt, result, "", detail)
    if result == "done":
        added = step.verify()
        row.result = "failed" if added is None else "ok"
        # The next attempt of a child overwrites its log, so the row keeps the cost.
        cost = ["COST: " + child_cost(dict(step.keys)["LOG"])] if step.kind == "child" else []
        row.detail = "\n".join(line for line in [detail] + (added or []) + cost if line)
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
    """Tells whether the tree's HEAD descends from the last recorded commit and differs from it, as
    after a commit that the user made."""
    head = git_or_fail(run.tree, "rev-parse", "HEAD")
    last = git_or_fail(run.tree, "rev-parse", run.last_commit() + "^{commit}")
    return head != last and git(run.tree, "merge-base", "--is-ancestor", last,
                                head).returncode == 0


def command_commit(run_class, log_path, step_id):
    run = run_class(log_path)
    try:
        step = check_step(run, step_id)
        if step.kind != "commit":
            raise Refused(f"it is a {step.kind} step. Report its result with run.py record")
    except Refused as refused:
        print(f"commit refuses {step_id}, because {refused}.")
        return 1
    git_or_fail(run.tree, "add", "-A")
    staged = git(run.tree, "diff", "--cached", "--quiet")
    if staged.returncode not in (0, 1):
        fail(f"git diff failed in {run.tree}: {' '.join(staged.stderr.split())}")
    commit = ""
    if staged.returncode == 1:
        git_or_fail(run.tree, "commit", "-q", "-m", dict(step.keys)["MESSAGE"])
        commit = git_or_fail(run.tree, "rev-parse", "HEAD")
    elif head_is_newer(run):
        commit = git_or_fail(run.tree, "rev-parse", "HEAD")
    row = Row(step_id, step.attempt, "ok" if commit else "empty", commit, "")
    run.log.rows.append(row)
    run.log.write()
    print("RESULT=" + row.result)
    if commit:
        print("COMMIT=" + commit)
    return 0


def command_batch(run_class, log_path):
    log = read_log(log_path, run_class.TITLE, run_class.HEADER_ORDER)
    if log.header.get("Status") != "complete":
        print(f"batch refuses {log_path}, because the run is not complete. "
              "Run next until it prints STEP=done.")
        return 1
    sys.stdout.write(BATCH_HEADING + "\n" + log.batch)
    return 0


COMMANDS = {
    "next": (command_next, 1, "the run log"),
    "record": (command_record, 3, "the run log, the step, and the result"),
    "commit": (command_commit, 2, "the run log and the step"),
    "batch": (command_batch, 1, "the run log"),
}


def main(run_class, commands, usage, argv):
    """Runs the command that argv names. commands maps each of the flow's own command names to its
    function, its number of arguments, and the names of those arguments. A number of None passes
    every argument, for the command to check. A command of COMMANDS gets run_class before its
    arguments."""
    sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape")
    table = {name: (functools.partial(function, run_class), wanted, names)
             for name, (function, wanted, names) in COMMANDS.items()}
    table.update(commands)
    if not argv or argv[0] not in table:
        problem = "run.py needs a command" if not argv else f"run.py has no command {argv[0]}"
        sys.stderr.write(f"ERROR: {problem}.\n{usage}\n")
        return 2
    command, wanted, names = table[argv[0]]
    if wanted is not None and len(argv) - 1 != wanted:
        plural = "" if wanted == 1 else "s"
        sys.stderr.write(f"ERROR: run.py {argv[0]} takes {wanted} argument{plural}, {names}, "
                         f"but got {len(argv) - 1}.\n{usage}\n")
        return 2
    return command(*argv[1:])
