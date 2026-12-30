#!/usr/bin/env python3
"""Records the validation and the fixes of the issues in a review directory. The directory holds
report.md, which deep-review wrote. The script reads report.md and never writes it. It alone writes
validation.md, fixes.md, and status.md. Each command that changes validation.md or fixes.md then
rewrites status.md, which shows people the state of every issue.
Commands:
  validate <dir>             Check that HEAD contains the Target commit of the report header.
                             Create validation.md, or add an open row to it for each report issue
                             that has none. Create <dir>/returns, and record each return file in
                             it. Then give each open issue with the policy style the verdict
                             unchecked, and the files of its Location as its footprint. Print
                             RETURNS=<path>, SPEC=<path>, and PLAN=<path>, then the open rows under
                             the label of their policy: behavior:, design:, or performance:. A
                             label without rows is left out. End with Open: <n>. SPEC and PLAN are
                             absolute paths, or none.
  fix      <dir> [--auto] [--leave-choices] [--min-sev <severity>]
                             Check that every report issue has a verdict in validation.md, that
                             HEAD contains the Target commit, and that each path on the Spec and
                             Plan header lines is a file. Create fixes.md, or add a row to it for
                             each issue that has none, with its first status. An unchecked issue
                             starts as queued. --auto queues more rows. With --leave-choices,
                             --auto leaves each choice awaiting-decision. --min-sev adds rows only
                             for the issues whose severity ranks at or above <severity>. The ranks
                             are Blocking, Major, Suggestion, then Style, and any other severity
                             ranks as Major. A later fix without --min-sev adds the rows left out.
                             Create <dir>/returns, and record each return file in it. Set each
                             in-progress row to queued, and add `Partial fix may exist.` to its note
                             when git shows a change in its files. Print RETURNS=<path>,
                             SPEC=<path>, and PLAN=<path>, then each part that has rows:
                             Approvals:, Choices:, Not Fixed:, Discuss:, and Queued:. Print
                             `  group: <IDs>` under a row whose issue names a group. End with
                             Done: <n> fixed, <n> skipped. SPEC and PLAN are absolute paths, or
                             none.
  ingest   <dir> [<name>...] Record each return file in <dir>/returns, then delete it. A block
                             with VERDICT: goes to validation.md, and a block with STATUS: goes to
                             fixes.md. With names, record only those files. A name is a file name
                             without `.txt`, such as `LOG-2` or `LOG-2+LOG-3`. STATUS: declined is
                             accepted only for an unchecked issue without a decision, and only when
                             FILES names no path. Its NOTE is the reason, which the entry records.
  set      <dir> <ID> [status=<status>] [decision=<text>] [note=<text>|note+=<text>]
           [reason=<text>]   Change one row of fixes.md. <status> is queued, in-progress, skipped,
                             or blocked. skipped and blocked need a reason, which the entry
                             records. status=queued on a declined row needs a non-empty
                             decision=. decision= sets the Decision cell and the entry's Decision
                             line. A value of `-` reads that text from stdin. Pass free text this
                             way, through a heredoc with a quoted delimiter, so the shell expands
                             nothing in it. Only one of decision=, note=, note+=, and reason= may
                             be `-`. note= replaces the note, but keeps the retry marker and the
                             text after it, behind the new text. note+= appends the text to the
                             note after a space, or replaces the note when it holds only `—`.
  start    <dir> <free>      Start up to <free> fixer units. <free> is a positive whole number.
                             A unit is a set of queued rows linked by the Group lines of
                             validation.md, or one queued row. A unit starts only when it shares
                             no file with an in-progress row or an earlier started unit. A unit
                             with a row that names no file starts alone, and only when no row is
                             in-progress. Set each started row to in-progress. Print each unit's
                             return path and model, and the files, note, decision, and fix of each
                             row, then the count of rows still queued. A row whose fixer may
                             decline it also gets the line `verdict: unchecked`.
  summary  <dir>             Print the count of rows per verdict, and per status when fixes.md
                             exists. Then print each row that needs you, first the rows that
                             deviate from the spec or the plan or have the judgment design. Write
                             nothing.
  render   <dir>             Write status.md from report.md, validation.md, and fixes.md. Without
                             validation.md, write nothing.
Each subagent writes its return block to `<dir>/returns/<ID>.txt`. A fixer unit of several rows
uses the first ID of each row, joined with `+`, as in `LOG-2+LOG-3.txt`. A file MUST hold one block
per row in its name and no other block.

Each ID prefix gives a policy: DES gives design, PERF gives performance, STY gives style, and any
other prefix gives behavior. An issue with several IDs gets the first of behavior, design,
performance, and style that its IDs give.

Exit codes: 0 success, 1 error, 2 usage error, 3 a rejected return file was kept.
"""

import collections
import functools
import os
import re
import shutil
import subprocess
import sys
import tempfile

if sys.version_info < (3, 11):
    major, minor, micro = sys.version_info[:3]
    sys.exit(
        "ERROR: triage.py needs Python 3.11 or later, "
        f"but python3 is {major}.{minor}.{micro}. Install a newer python3."
    )

RETURN_KEYS = (
    "ID", "VERDICT", "JUDGMENT", "RISK", "FOOTPRINT", "GROUP", "REASON", "FIX", "OPTIONS",
    "RECOMMEND", "DEVIATES", "STATUS", "FILES", "TESTS", "NEEDS", "NOTE",
)
# VERDICTS in shared-scripts/flow.py copies this list, so the two copies MUST change together.
VERDICTS = ("open", "confirmed", "confirmed-alt", "rejected", "unclear", "unchecked")
STATUSES = (
    "open", "validated", "unchecked", "queued", "awaiting-decision", "in-progress", "fixed",
    "blocked", "declined", "skipped", "rejected", "unclear",
)
WITH_REASON = ("skipped", "blocked", "declined")
# The order decides the policy of an issue that several categories raised: the first one wins.
POLICIES = ("behavior", "design", "performance", "style")
# The Issue Format section and the argument hint of skills/deep-review/SKILL.md, the --focus check
# in skills/deep-review/scripts/prepare-review.sh, and the matching rules of
# skills/merge-review/SKILL.md name these prefixes too, so the copies MUST change together.
POLICY_OF_PREFIX = {"DES": "design", "PERF": "performance", "STY": "style"}
# Severities rank Blocking, Major, Suggestion, Style. SEVERITIES and BELOW_MAJOR in
# shared-scripts/flow.py and the --min-sev case in skills/deep-review/scripts/prepare-review.sh copy
# this ranking, so the copies MUST change together.
SEVERITIES = ("Blocking", "Major", "Suggestion", "Style")
PARTS = ("Approvals:", "Choices:", "Not Fixed:", "Discuss:", "Queued:")
RETRY = "Retry after a blocked return. The first fixer wrote:"
PARTIAL = "Partial fix may exist."
# A return file name lists every row of its unit, and file systems limit a name to 255 bytes.
SAME_FILES_CAP = 10
NOTICE = ("Generated by the triage script from report.md, validation.md, and fixes.md. "
          "Edits to this file are overwritten.")
ID_PATTERN = re.compile(r"(?<![A-Z])[A-Z]+-[0-9]+")
# Surrogate escapes carry bytes that are not UTF-8 through unchanged.
ERRORS = "surrogateescape"


def usage():
    sys.stderr.write(__doc__)
    sys.exit(2)


def die(message, code=1):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(code)


CONTROL_CHARS = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
CELL_SEPARATOR = re.compile(r"(?<!\\)\|")
FENCE_OPEN = re.compile(r"[ \t]*(`{3,}|~{3,})")
FENCE_CLOSE = re.compile(r"[ \t]*(`{3,}|~{3,})[ \t\r]*")
RETURN_FENCE = re.compile(r"[ \t]*(```|~~~)")
RETURN_KEY = re.compile(r"([A-Z]+):")
HEADING = re.compile(r"#+ ")
FIELD = re.compile(r"(?:- )?\*\*([^*]+):\*\*(.*)")
# A number after a comma counts as a line number only when it ends its entry, so 2fa.py stays a
# path.
LINE_NUMBERS = re.compile(r":[0-9][-0-9: –\t\xa0]*(?:,\s*[0-9][-0-9: –\t\xa0]*)*(?=,|\Z)")


def trim(s):
    return s.strip(" \t\r")


def flat(s):
    return trim(re.sub(r"[\r\n]+", " ", s))


def esc(s):
    return s.replace("|", "\\|")


def unescape(s):
    return s.replace("\\|", "|")


def split_lines(text):
    # str.splitlines() would also split at \r, which can end a report line.
    lines = text.split("\n")
    if lines[-1] == "":
        lines.pop()
    return lines


def read_bytes(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as err:
        die(f"cannot read '{path}': {err.strerror}. Check that the file is readable.")


def strip_controls(text):
    return CONTROL_CHARS.sub("", text)


def read_text(path):
    return strip_controls(read_bytes(path).decode("utf-8", ERRORS))


def read_stdin():
    return strip_controls(sys.stdin.buffer.read().decode("utf-8", ERRORS)).rstrip("\n")


def save(path, data, old):
    """Writes data to path, unless data equals old. Returns whether it wrote."""
    if data == old:
        return False
    folder = os.path.dirname(path) or "."
    try:
        fd, tmp = tempfile.mkstemp(prefix=f"{os.path.basename(path)}.", dir=folder)
    except OSError:
        die(f"cannot create a temporary file next to '{path}'. Check that its folder is writable.")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        if old is None:
            # mkstemp creates the file as 0600, but a new artifact gets the default mode.
            umask = os.umask(0)
            os.umask(umask)
            os.chmod(tmp, 0o666 & ~umask)
        else:
            try:
                os.chown(tmp, -1, os.stat(path).st_gid)
            except OSError:
                pass
            shutil.copymode(path, tmp)
        os.replace(tmp, path)
    except OSError as err:
        os.unlink(tmp)
        die(f"cannot replace '{path}': {err.strerror}. Check that its folder is writable.")
    return True


def split_row(line):
    line = trim(line)
    if line.startswith("|"):
        line = line[1:]
    if len(line) > 1 and line.endswith("|") and line[-2] != "\\":
        line = line[:-1]
    return [trim(cell) for cell in CELL_SEPARATOR.split(line)]


def normalize_paths(value):
    if trim(value).lower() == "none":
        return ""
    out = []
    # Line numbers go before the split, because a list such as a.sh:5, 7 holds commas.
    for path in LINE_NUMBERS.sub("", value.replace("`", "")).split(","):
        path = trim(path)
        while path.startswith("./"):
            path = path[2:]
        if path:
            out.append(f"`{path}`")
    return ", ".join(out)


def code_spans(cell):
    return re.findall(r"`([^`]+)`", cell)


def union_files(cell):
    return ", ".join(f"`{path}`" for path in dict.fromkeys(code_spans(cell)))


def bad_path(value):
    for path in code_spans(normalize_paths(value)):
        if path.startswith("/") or re.search(r"[ \t]", path):
            return path
    return ""


def ids_in(text, own):
    seen = {trim(part) for part in own.split(",")}
    out = []
    for id_ in ID_PATTERN.findall(text):
        if id_ not in seen:
            seen.add(id_)
            out.append(id_)
    return ", ".join(out)


def split_ids(cell):
    return [trim(part) for part in cell.split(",")]


def first_id(cell):
    return split_ids(cell)[0]


def policy(ids):
    """Returns the policy of the issue whose ID cell is `ids`."""
    return min((POLICY_OF_PREFIX.get(id_.split("-")[0], "behavior") for id_ in split_ids(ids)),
               key=POLICIES.index)


def format_options(text):
    out = []
    for line in text.split("\n"):
        line = re.sub(r"^[-*][ \t]+", "", trim(line))
        if not line:
            continue
        if re.match(r"[A-Z][.)]", line):
            line = f"({line[0]}) {trim(line[2:])}"
        out.append(line)
    return " ".join(out)


def option_letters(text):
    return set(re.findall(r"^[ \t]*(?:[-*][ \t]+)?\(?([A-Z])[.)]", text, re.M))


def recommended_letter(text):
    m = re.match(r"\(?([A-Z])(?![A-Za-z])", text)
    return m.group(1) if m else ""


def fence_opens(line):
    m = FENCE_OPEN.match(line)
    if not m:
        return None
    char = line[m.start(1)]
    if char == "`" and "`" in line[m.end(1):]:
        return None
    return char, m.start(1), m.end(1) - m.start(1)


def fence_closes(line, fence):
    m = FENCE_CLOSE.fullmatch(line)
    if not m:
        return False
    char, indent, length = fence
    return line[m.start(1)] == char and m.start(1) <= indent and m.end(1) - m.start(1) >= length


def keyword(text):
    return trim(re.sub(r"[`*]", "", text.lower()))


def field_keyword(block, key):
    return keyword(block.get(key, ""))


def deviation(block):
    """Returns ("no", "") or ("yes", citation) for the block's DEVIATES value, or (None, "")."""
    value = flat(block.get("DEVIATES", ""))
    if keyword(value) == "no":
        return "no", ""
    m = re.fullmatch(r"yes[ \t]*[—-][ \t]*(.*)", value, re.IGNORECASE)
    if m and trim(m.group(1)):
        return "yes", trim(m.group(1))
    return None, ""


class Return:
    def __init__(self, path):
        self.path = path
        self.bad = False
        self.blocks = []
        key = None
        for line in split_lines(read_text(path)):
            if RETURN_FENCE.match(line):
                continue
            m = RETURN_KEY.match(line)
            if m:
                if m.group(1) not in RETURN_KEYS:
                    self.reject(f"unknown key {m.group(1)}: in the return block. "
                                "Use only the keys in the return format.")
                    continue
                key = m.group(1)
                if key == "ID" or not self.blocks:
                    self.blocks.append({})
                self.blocks[-1][key] = trim(line[m.end():])
            elif key and trim(line):
                block = self.blocks[-1]
                old = block.get(key, "")
                if old == "":
                    joint = ""
                elif key == "OPTIONS":
                    joint = "\n"
                else:
                    joint = " "
                block[key] = old + joint + trim(line)

    def reject(self, message):
        print(f"ERROR: {self.path}: {message}", file=sys.stderr)
        self.bad = True


class Section:
    def __init__(self, ids, title):
        self.ids = ids
        self.title = title
        self.severity = None
        self.body = []


def location_text(lines):
    """Returns the text of the Location field among an issue's `lines`. The field ends at the next
    field, or at a blank line after its first text."""
    text = ""
    inside = False
    for line in lines:
        field = FIELD.match(line)
        if field:
            if text:
                break
            inside = field.group(1) == "Location"
            line = field.group(2)
        elif text and not trim(line):
            break
        if inside:
            text = trim(f"{text} {trim(line)}")
    return text


class Report:
    def __init__(self, folder):
        self.path = os.path.join(folder, "report.md")
        if not os.path.isfile(self.path):
            die(f"no report.md in '{folder}'. Pass a review directory that deep-review made.")
        self.lines = split_lines(read_text(self.path))
        self.header = {}
        self.sections = []
        self.index()

    def index(self):
        fence = None
        section = None
        in_header = True
        for i, line in enumerate(self.lines):
            if fence:
                if fence_closes(line, fence):
                    fence = None
                continue
            fence = fence_opens(line)
            if fence:
                continue
            m = HEADING.match(line)
            if m:
                level = m.end() - 1
                if level > 1:
                    in_header = False
                elif in_header and line.startswith("# Review:"):
                    self.header.setdefault("Label", trim(line[len("# Review:"):]))
                if level <= 3:
                    section = None
                    if level == 3 and line.startswith("### ["):
                        section = self.add_section(i)
            elif in_header:
                h = re.match(r"- \*\*(Date|Target|Base|Spec|Plan):\*\*(.*)", line)
                if h:
                    self.header.setdefault(h.group(1), trim(h.group(2)))
            elif section:
                section.body.append(line)
                if section.severity is None:
                    s = re.match(r"- \*\*Severity:\*\*(.*)", line)
                    if s:
                        section.severity = esc(flat(s.group(1)))
        for section in self.sections:
            section.severity = section.severity or "—"

    def add_section(self, i):
        rest = self.lines[i][4:]
        ids = []
        while True:
            m = re.match(r"\[([A-Z]+-[0-9]+)\]", rest)
            if not m:
                break
            ids.append(m.group(1))
            rest = rest[m.end():]
            if not rest.startswith(" ["):
                break
            rest = rest[1:]
        title = trim(rest)
        if not ids or not re.match(r"[ \t]", rest) or not title or re.match(r"[\[/,;&]", title):
            die(f'the heading at line {i + 1} of report.md is not in the form '
                '"### [ID] [ID] title", with each ID in its own brackets and one space between. '
                "Fix the heading, then run the command again.")
        section = Section(ids, title)
        self.sections.append(section)
        return section

    def target(self):
        value = self.header.get("Target")
        if value is None:
            die("report.md has no '- **Target:**' header line. Reports from before review "
                "directories are not supported. Run deep-review again to make a new review.")
        m = re.search(r" at `([0-9a-fA-F]{4,40})`\Z", value)
        if not m:
            die(f"the Target line of the report header is '{value}', which does not end with "
                "at `<short sha>`. Run deep-review again to make a new review.")
        return m.group(1)

    def document(self, key):
        """Returns the path that the header's Spec or Plan line holds, or None for none."""
        value = self.header.get(key, "none")
        if value == "none":
            return None
        m = re.fullmatch(r"`([^`]+)`", value)
        if not m:
            die(f"the {key} line of the report header is '{value}', but it must hold a path in "
                "backticks or the word none. Fix the line, then run the command again.")
        return m.group(1)

    def cites(self):
        return self.document("Spec") is not None or self.document("Plan") is not None


# Git runs in the current directory, because the review directory may sit in another checkout.
def git(*args):
    try:
        return subprocess.run(["git", *args], capture_output=True, text=True, errors=ERRORS)
    except OSError as err:
        die(f"cannot run git: {err.strerror}. Install git, then run the command again.")


@functools.cache
def repo_root():
    """Returns the root of the repository, with its links resolved."""
    return os.path.realpath(git("rev-parse", "--show-toplevel").stdout.rstrip("\n"))


def real_path(path):
    """Returns `path`, which is relative to the repository root, with its links resolved."""
    return os.path.relpath(os.path.realpath(os.path.join(repo_root(), path)), repo_root())


def check_ancestry(sha):
    result = git("merge-base", "--is-ancestor", sha, "HEAD")
    if result.returncode != 0:
        said = flat(strip_controls(result.stderr))
        detail = f" Git says: {said}" if said and result.returncode != 1 else ""
        die(f"HEAD does not contain {sha}, the commit under review.{detail} "
            f"Check out a branch that contains {sha}, then run the command again.")


def changed(paths):
    if not paths:
        return False
    result = git("status", "--porcelain", "--", *(f":(top,literal){path}" for path in sorted(paths)))
    # A failed git status counts as a change, because the note it adds is only a warning.
    return result.returncode != 0 or result.stdout.strip() != ""


def location_files(location):
    """Returns two lists of the files that the Location text names: the paths in its backticked
    spans, and the paths anywhere in its text, which count only when no span names a tracked file.
    Each file resolves through its links, and the returned paths are relative to the repository
    root."""
    spans = [path for span in code_spans(location) for path in code_spans(normalize_paths(span))]
    # normalize_paths splits only at commas, so it finds no path in a Markdown link.
    words = [LINE_NUMBERS.sub("", word) for word in re.split(r"[\s,`()\[\]]+", location)]
    return existing_files(spans), existing_files(words)


def existing_files(names):
    paths = []
    for name in names:
        path = os.path.normpath(name)
        if path.startswith(("/", "../")):
            continue
        target = real_path(path)
        if os.path.isfile(os.path.join(repo_root(), target)):
            paths.append(target)
    return paths


def tracked_files(paths):
    """Returns which of `paths`, each relative to the repository root, git tracks."""
    # git ls-files without a path lists every tracked file.
    if not paths:
        return set()
    result = git("ls-files", "-z", "--full-name", "--",
                 *(f":(top,literal){path}" for path in sorted(paths)))
    return set(result.stdout.split("\0"))


def resolve(folder, key, path):
    if path is None:
        return "none"
    full = os.path.normpath(os.path.join(folder, path))
    if not os.path.isfile(full):
        die(f"the report header names the {key.lower()} `{path}`, but '{full}' is not a file. "
            "Restore the file, then run the command again.")
    return full


class Row:
    def __init__(self, columns, cells):
        self.columns = columns
        self.cells = dict(zip(columns, cells))

    def text(self):
        return "|" + "".join(f" {self.cells[name]} |" for name in self.columns)

    def anchor(self):
        return first_id(self.cells["id"]).lower()

    def heading(self):
        ids = " ".join(f"[{part}]" for part in split_ids(self.cells["id"]))
        return f"### {ids} {unescape(self.cells['title'])}"


def row_files(row):
    return {real_path(path) for path in code_spans(unescape(row.cells["files"]))}


def note_prefix(row):
    note = row.cells["note"]
    return "" if note in ("—", "") else f"{note} "


def first_status(row, auto, letter=""):
    """Returns the first fixes.md status for validation row `row`, and the option letter that
    --auto decides for a choice, or ""."""
    cells = row.cells
    if cells["verdict"] == "unchecked":
        return "queued", ""
    if not cells["verdict"].startswith("confirmed"):
        return cells["verdict"], ""
    judgment = cells["judgment"]
    if is_design_level(row):
        return "awaiting-decision", ""
    if judgment == "mechanical" and (auto or cells["risk"] != "high"):
        return "queued", ""
    if judgment == "choice" and auto and letter:
        return "queued", letter
    return "awaiting-decision", ""


def needs_decision(row):
    return row.cells["verdict"] == "unclear" or first_status(row, False)[0] == "awaiting-decision"


def shown_status(row, fixes_row):
    """Returns the shown status of an issue from its validation row and its fixes row. Either
    may be None."""
    if fixes_row is not None:
        return fixes_row.cells["status"]
    verdict = row.cells["verdict"] if row else "open"
    return verdict if verdict in ("open", "rejected", "unclear", "unchecked") else "validated"


def needs_you(row, shown):
    return shown in ("awaiting-decision", "blocked", "unclear") or (
        shown == "validated" and needs_decision(row))


def may_decline(row, validation):
    vrow = validation.row_of.get(first_id(row.cells["id"]))
    return (vrow is not None and vrow.cells["verdict"] == "unchecked"
            and row.cells["decision"] == "—")


def is_design_level(row):
    """Returns whether the fix of validation row `row` departs from the spec or the plan, or is a
    design decision. is_design_level in shared-scripts/flow.py copies this rule, so the two copies
    MUST change together."""
    return row is not None and (
        row.cells["deviates"] == "yes" or row.cells["judgment"] == "design")


def rank(severity):
    return SEVERITIES.index(severity if severity in SEVERITIES else "Major")


def below_floor(severity, floor):
    """Returns whether `severity` ranks below `floor`. A severity outside SEVERITIES ranks as
    Major. A floor of None holds nothing back."""
    if floor is None:
        return False
    return rank(severity) > SEVERITIES.index(floor)


def sort_key(severity, id_):
    prefix, number = id_.split("-")
    return rank(severity), prefix, int(number)


class Table:
    """A file that holds a table with one row per issue, then one entry per row. Subclasses set
    NAME, COLUMNS, HEADER, MISSING, and ADD_ROWS."""

    def __init__(self, folder, required=False):
        self.path = os.path.join(folder, self.NAME)
        self.raw = None
        self.rows = []
        self.row_of = {}
        self.entries = {}
        if os.path.lexists(self.path):
            self.raw = read_bytes(self.path)
            self.parse(split_lines(self.raw.decode("utf-8", ERRORS)))
        elif required:
            die(f"no {self.NAME} in '{folder}'. {self.MISSING}")

    def parse(self, lines):
        if not lines or trim(lines[0]) != self.HEADER:
            die(f"'{self.path}' does not start with the table header. "
                f"Restore the line '{self.HEADER}', then run the command again.")
        i = 2
        while i < len(lines) and lines[i].startswith("|"):
            self.add_row(i, split_row(lines[i]))
            i += 1
        anchor = None
        for line in lines[i:]:
            m = re.fullmatch(r'<a id="([^"]+)"></a>', trim(line))
            if m:
                anchor = m.group(1)
                self.entries[anchor] = []
            elif anchor is not None:
                self.entries[anchor].append(line)
        for body in self.entries.values():
            while body and trim(body[-1]) == "":
                body.pop()

    def add_row(self, i, cells):
        if len(cells) != len(self.COLUMNS):
            die(f"the row at line {i + 1} of '{self.path}' has {len(cells)} cells, "
                f"but the table has {len(self.COLUMNS)} columns. "
                "Fix the row, then run the command again.")
        row = Row(self.COLUMNS, cells)
        for part in split_ids(row.cells["id"]):
            if not ID_PATTERN.fullmatch(part):
                die(f'the ID cell of the row at line {i + 1} of \'{self.path}\' holds "{part}", '
                    "which is not an ID. Fix the row, then run the command again.")
            self.row_of[part] = row
        self.rows.append(row)
        return row

    def render(self):
        divider = "|" + " --- |" * len(self.COLUMNS)
        out = [self.HEADER, divider] + [row.text() for row in self.rows]
        anchors = [row.anchor() for row in self.rows]
        order = [anchor for anchor in anchors if anchor in self.entries]
        seen = set(order)
        order += [anchor for anchor in self.entries if anchor not in seen]
        for anchor in order:
            out += ["", f'<a id="{anchor}"></a>'] + self.entries[anchor]
        return "".join(f"{line}\n" for line in out).encode("utf-8", ERRORS)

    def save(self):
        if save(self.path, self.render(), self.raw):
            render_status(os.path.dirname(self.path))

    def values(self, id_, key):
        """Returns the text after `- <key>: ` in each line of the entry of the row that holds
        `id_`."""
        row = self.row_of.get(id_)
        if row is None:
            return []
        prefix = f"- {key}: "
        return [line[len(prefix):] for line in self.entries.get(row.anchor(), [])
                if line.startswith(prefix)]

    def value(self, id_, key):
        return (self.values(id_, key) or [""])[0]

    def ingest(self, ret, *context):
        ids = []
        for n, block in enumerate(ret.blocks, 1):
            m = ID_PATTERN.search(block.get("ID", ""))
            id_ = m.group(0) if m else ""
            ids.append(id_)
            if not id_:
                ret.reject(f"block {n} has no ID.")
            elif id_ not in self.row_of:
                ret.reject(f"{id_} has no row in {self.NAME}. {self.ADD_ROWS}")
            else:
                self.check(ret, block, id_, *context)
        if ret.bad:
            return
        self.check_rows(ret)
        if ret.bad:
            return
        for block, id_ in zip(ret.blocks, ids):
            self.apply(block, id_, *context)

    def check_rows(self, ret):
        name = os.path.basename(ret.path).removesuffix(".txt")
        named = set()
        for part in name.split("+"):
            if part not in self.row_of:
                ret.reject(f"the file name names {part}, which has no row in {self.NAME}.")
                return
            named.add(self.row_of[part])
        got = set()
        for n, block in enumerate(ret.blocks, 1):
            row = None
            for id_ in ID_PATTERN.findall(block.get("ID", "")):
                if id_ not in self.row_of:
                    continue
                if row is not None and row is not self.row_of[id_]:
                    ret.reject(f"block {n} has an ID: line that spans more than one row. "
                               "Write one block per row.")
                    return
                row = self.row_of[id_]
            if row is not None:
                if row in got:
                    ret.reject(f"block {n} repeats a row that an earlier block covers. "
                               "Write one block per row.")
                    return
                got.add(row)
        if got - named:
            ret.reject("the file holds a block for a row that its name does not list.")
        elif named - got:
            ret.reject("the file holds no block for a row that its name lists.")


class Validation(Table):
    NAME = "validation.md"
    COLUMNS = ("id", "title", "severity", "verdict", "judgment", "risk", "deviates", "footprint")
    HEADER = "| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |"
    MISSING = "Run validate-review first."
    ADD_ROWS = "Run validate to add a row for each issue in report.md."

    def extend(self, report):
        for section in report.sections:
            if any(id_ in self.row_of for id_ in section.ids):
                continue
            cells = [", ".join(section.ids), esc(section.title), section.severity, "open"]
            self.add_row(len(self.rows) + 2, cells + ["—"] * 4)

    def mark_unchecked(self, report):
        """Gives each open row with the policy style the verdict unchecked."""
        rows = [row for row in self.rows
                if row.cells["verdict"] == "open" and policy(row.cells["id"]) == "style"]
        if not rows:
            return
        body_of = {id_: section.body for section in report.sections for id_ in section.ids}
        named = [location_files(location_text(body_of.get(first_id(row.cells["id"]), [])))
                 for row in rows]
        tracked = tracked_files({path for spans, words in named for path in spans + words})
        for row, (spans, words) in zip(rows, named):
            paths = ([path for path in spans if path in tracked]
                     or [path for path in words if path in tracked])
            footprint = union_files(", ".join(f"`{path}`" for path in paths))
            row.cells["verdict"] = "unchecked"
            row.cells["footprint"] = esc(footprint) or "—"

    def check(self, ret, block, id_, cites):
        verdict = field_keyword(block, "VERDICT")
        judgment = field_keyword(block, "JUDGMENT")
        risk = field_keyword(block, "RISK")
        if verdict not in ("confirmed", "confirmed-alt", "rejected", "unclear"):
            ret.reject(f"{id_}: VERDICT must be confirmed, confirmed-alt, rejected, or unclear.")
            return
        if block.get("REASON", "") == "":
            ret.reject(f"{id_}: REASON is empty.")
        if not verdict.startswith("confirmed"):
            return
        if judgment not in ("mechanical", "choice", "design"):
            ret.reject(f"{id_}: JUDGMENT must be mechanical, choice, or design.")
        if risk not in ("low", "medium", "high"):
            ret.reject(f"{id_}: RISK must be low, medium, or high.")
        footprint = block.get("FOOTPRINT", "")
        if normalize_paths(footprint) == "":
            ret.reject(f"{id_}: FOOTPRINT is empty.")
        bad = bad_path(footprint)
        if bad:
            ret.reject(f'{id_}: FOOTPRINT entry "{bad}" must be one path '
                       "relative to the repository root.")
        if verdict == "confirmed-alt" and block.get("FIX", "") == "":
            ret.reject(f"{id_}: FIX is empty, but the verdict is confirmed-alt.")
        if judgment == "choice":
            if block.get("OPTIONS", "") == "" or block.get("RECOMMEND", "") == "":
                ret.reject(f"{id_}: OPTIONS and RECOMMEND are required, "
                           "because the judgment is choice.")
            elif recommended_letter(block["RECOMMEND"]) not in option_letters(block["OPTIONS"]):
                ret.reject(f"{id_}: RECOMMEND must start with the letter of one of the OPTIONS.")
        if cites and deviation(block)[0] is None:
            ret.reject(f"{id_}: DEVIATES must be no, or yes — and the document and section that "
                       "the fix contradicts, because the report header names a spec or a plan.")

    def apply(self, block, id_, cites):
        row = self.row_of[id_]
        if row.cells["verdict"] != "open":
            print(f"{id_}: ignored, because its verdict is {row.cells['verdict']}, not open.")
            return
        verdict = field_keyword(block, "VERDICT")
        row.cells["verdict"] = verdict
        lines = [f"- Evidence: {flat(block.get('REASON', ''))}"]
        detail = ""
        if verdict.startswith("confirmed"):
            judgment = field_keyword(block, "JUDGMENT")
            risk = field_keyword(block, "RISK")
            deviates, citation = deviation(block) if cites else ("—", "")
            row.cells["judgment"] = judgment
            row.cells["risk"] = risk
            row.cells["deviates"] = deviates
            row.cells["footprint"] = esc(normalize_paths(block.get("FOOTPRINT", "")))
            group = ids_in(block.get("GROUP", ""), row.cells["id"])
            if group:
                lines.append(f"- Group: {group}")
            if verdict == "confirmed-alt":
                lines.append(f"- Fix: {flat(block.get('FIX', ''))}")
            if judgment == "choice":
                lines.append(f"- Options: {format_options(block.get('OPTIONS', ''))}")
                lines.append(f"- Recommend: {flat(block.get('RECOMMEND', ''))}")
            if deviates == "yes":
                lines.append(f"- Deviates: yes — {citation}")
            detail = f", {judgment}, {risk}"
        self.entries[row.anchor()] = [row.heading()] + lines
        print(f"{id_}: {verdict}{detail}")


def drop_outcome(lines):
    """Removes each Reason line, and the Tests line directly before it."""
    out = []
    for line in lines:
        if line.startswith("- Reason:"):
            if out and out[-1].startswith("- Tests:"):
                out.pop()
            continue
        out.append(line)
    return out


class Fixes(Table):
    NAME = "fixes.md"
    COLUMNS = ("id", "title", "severity", "decision", "status", "files", "note")
    HEADER = "| ID | Title | Severity | Decision | Status | Files Touched | Note |"
    MISSING = "Run fix first."
    ADD_ROWS = "Run fix to add a row for each issue that has a verdict."

    def entry(self, row):
        return self.entries.setdefault(row.anchor(), [row.heading()])

    def extend(self, validation, auto, leave_choices, floor):
        for vrow in validation.rows:
            ids = split_ids(vrow.cells["id"])
            if (vrow.cells["verdict"] == "open" or any(id_ in self.row_of for id_ in ids)
                    or below_floor(vrow.cells["severity"], floor)):
                continue
            letter = "" if leave_choices else recommended_letter(
                validation.value(ids[0], "Recommend"))
            status, letter = first_status(vrow, auto, letter)
            cells = vrow.cells
            row = self.add_row(len(self.rows) + 2, [
                cells["id"], cells["title"], cells["severity"],
                f"auto: {letter}" if letter else "—", status, cells["footprint"], "—"])
            entry = [row.heading()]
            if letter:
                entry.append(f"- Decision: auto: {letter} (recommended)")
            self.entries[row.anchor()] = entry

    def set_status(self, row, status, reason="", tests=""):
        row.cells["status"] = status
        entry = drop_outcome(self.entry(row))
        if status in WITH_REASON:
            if tests:
                entry.append(f"- Tests: {tests}")
            entry.append(f"- Reason: {flat(reason)}")
        self.entries[row.anchor()] = entry

    def set_decision(self, row, text):
        text = flat(text)
        row.cells["decision"] = esc(text) or "—"
        entry = [line for line in self.entry(row) if not line.startswith("- Decision:")]
        if text:
            entry.insert(1, f"- Decision: {text}")
        self.entries[row.anchor()] = entry

    def check(self, ret, block, id_, validation):
        status = field_keyword(block, "STATUS")
        if may_decline(self.row_of[id_], validation):
            allowed = ("fixed", "blocked", "declined")
            expected = "fixed, blocked, or declined."
        else:
            allowed = ("fixed", "blocked")
            expected = ("fixed or blocked. A fixer may decline only an issue with the verdict "
                        "unchecked and no decision.")
        if status not in allowed:
            ret.reject(f"{id_}: STATUS must be {expected}")
            return
        if block.get("NOTE", "") == "":
            ret.reject(f"{id_}: NOTE is empty.")
        files = block.get("FILES", "")
        named = normalize_paths(files)
        if status == "fixed" and not named and trim(files).lower() != "none":
            ret.reject(f"{id_}: FILES is empty, but the status is fixed.")
        if status == "declined" and named:
            ret.reject(f"{id_}: FILES names {named}, but the status is declined. Undo those "
                       "edits, then return FILES: none.")
        bad = bad_path(block.get("NEEDS", ""))
        if bad:
            ret.reject(f'{id_}: NEEDS entry "{bad}" must be one path '
                       "relative to the repository root.")

    def apply(self, block, id_, _validation):
        row = self.row_of[id_]
        cells = row.cells
        if cells["status"] not in ("queued", "fixed", "in-progress"):
            print(f"{id_}: ignored, because its status is {cells['status']}, "
                  "not queued, fixed, or in-progress.")
            return
        status = field_keyword(block, "STATUS")
        tests = flat(block.get("TESTS", "")) or "not run"
        note = flat(block.get("NOTE", ""))
        needs = normalize_paths(block.get("NEEDS", ""))
        touched = unescape(cells["files"])
        have = set(code_spans(touched))
        added = ", ".join(f"`{path}`" for path in code_spans(needs) if path not in have)
        if status == "fixed":
            files = normalize_paths(block.get("FILES", ""))
            self.set_status(row, "fixed")
            cells["files"] = esc(union_files(f"{touched}, {files}")) or "—"
            self.entry(row).extend(
                [f"- Changed: {files or 'none'}", f"- Tests: {tests}", f"- Note: {note}"])
            print(f"{id_}: fixed")
        elif status == "declined":
            self.entries[row.anchor()] = [row.heading()]
            self.set_status(row, "declined", note)
            print(f"{id_}: declined. {note}")
        elif added:
            self.set_status(row, "queued")
            cells["files"] = esc(union_files(f"{touched}, {needs}"))
            print(f"{id_}: queued, with {added} added to the footprint")
        elif RETRY not in cells["note"]:
            self.set_status(row, "queued")
            cells["note"] = note_prefix(row) + esc(f"{RETRY} {note}")
            print(f"{id_}: queued for one retry on the session default model. {note}")
        else:
            ran = "" if re.search(r"(^|— *)not run", tests) else tests
            self.set_status(row, "blocked", note, ran)
            print(f"{id_}: blocked. {note}")

    def reset_stale(self):
        for row in self.rows:
            if row.cells["status"] != "in-progress":
                continue
            self.set_status(row, "queued")
            if PARTIAL not in row.cells["note"] and changed(row_files(row)):
                row.cells["note"] = note_prefix(row) + PARTIAL

    def show_parts(self, validation):
        parts = {label: [] for label in PARTS}
        done = {"fixed": 0, "skipped": 0}
        for row in self.rows:
            status = row.cells["status"]
            vrow = validation.row_of.get(first_id(row.cells["id"]))
            judgment = vrow.cells["judgment"] if vrow else "—"
            if status in done:
                done[status] += 1
            elif status == "awaiting-decision":
                if is_design_level(vrow) or judgment not in ("mechanical", "choice"):
                    parts["Discuss:"].append(row)
                elif judgment == "mechanical":
                    parts["Approvals:"].append(row)
                else:
                    parts["Choices:"].append(row)
            elif status in ("rejected", "unclear", "blocked", "declined"):
                parts["Not Fixed:"].append(row)
            elif status == "queued":
                parts["Queued:"].append(row)
        for label, rows in parts.items():
            if not rows:
                continue
            print(label)
            for row in rows:
                print(row.text())
                group = validation.value(first_id(row.cells["id"]), "Group")
                if group:
                    print(f"  group: {group}")
        print(f"Done: {done['fixed']} fixed, {done['skipped']} skipped.")

    def set(self, id_, status, decision, note, note_mode, reason):
        row = self.row_of.get(id_)
        if row is None:
            die(f"{id_} has no row in fixes.md. {self.ADD_ROWS}")
        if status == "in-progress" and row.cells["status"] not in (
                "queued", "fixed", "in-progress"):
            die(f"{id_} is {row.cells['status']}, so it cannot start. "
                "Only a row that is queued, fixed, or in-progress can start.")
        if status == "queued" and row.cells["status"] == "declined" and not flat(decision or ""):
            die(f"{id_} is declined, so status=queued needs decision=<text> to record the "
                "override.")
        if status:
            self.set_status(row, status, reason)
        if decision is not None:
            self.set_decision(row, decision)
        if note_mode == "append":
            if flat(note):
                row.cells["note"] = note_prefix(row) + esc(flat(note))
        elif note_mode == "replace":
            old = row.cells["note"]
            kept = RETRY + old.partition(RETRY)[2] if RETRY in old else ""
            row.cells["note"] = " ".join(part for part in (esc(flat(note)), kept) if part) or "—"
        print(row.text())

    def queued_units(self, validation):
        queued = [row for row in self.rows if row.cells["status"] == "queued"]
        parent = {row: row for row in queued}

        def find(row):
            while parent[row] is not row:
                parent[row] = parent[parent[row]]
                row = parent[row]
            return row

        for row in queued:
            for id_ in ID_PATTERN.findall(validation.value(first_id(row.cells["id"]), "Group")):
                partner = self.row_of.get(id_)
                if partner in parent:
                    parent[find(partner)] = find(row)
        size = collections.Counter(find(row) for row in queued)
        open_with = {}
        for row in queued:
            files = frozenset(row_files(row))
            # A row without files runs alone, so it joins no other row here.
            if not files or not may_decline(row, validation):
                continue
            root, target = find(row), find(open_with.setdefault(files, row))
            if root is target:
                continue
            if size[target] + size[root] > SAME_FILES_CAP:
                open_with[files] = row
            else:
                parent[root] = target
                size[target] += size[root]
        units = {}
        for row in queued:
            units.setdefault(find(row), []).append(row)
        return list(units.values())

    def pick_units(self, validation, free):
        running = [row for row in self.rows if row.cells["status"] == "in-progress"]
        busy = set()
        for row in running:
            files = row_files(row)
            if not files:
                return []
            busy |= files
        chosen = []
        for unit in self.queued_units(validation):
            if len(chosen) == free:
                break
            row_sets = [row_files(row) for row in unit]
            files = set().union(*row_sets)
            if not all(row_sets):
                if not running and not chosen:
                    chosen.append(unit)
                    break
            elif not files & busy:
                chosen.append(unit)
                busy |= files
        return chosen

    def show_unit(self, unit, validation, returns):
        name = "+".join(first_id(row.cells["id"]) for row in unit)
        retry = any(RETRY in row.cells["note"] for row in unit)
        print(f"UNIT {name}")
        print(f"  return: {returns}/{name}.txt")
        print(f"  model: {'session default' if retry else 'mid-size'}")
        for row in unit:
            cells = row.cells
            before, marker, after = cells["note"].partition(RETRY)
            print(f"  {cells['id']}")
            print(f"    files: {unescape(cells['files'])}")
            print(f"    note: {unescape(trim(before)) or '—'}")
            if marker:
                print(f"    first fixer: {unescape(trim(after))}")
            if cells["decision"] != "—":
                print(f"    decision: {unescape(cells['decision'])}")
            if may_decline(row, validation):
                print("    verdict: unchecked")
            id_ = first_id(cells["id"])
            vrow = validation.row_of.get(id_)
            if vrow and vrow.cells["verdict"] == "confirmed-alt":
                print(f"    fix: {validation.value(id_, 'Fix')}")

    def start(self, validation, returns, free):
        queued = sum(1 for row in self.rows if row.cells["status"] == "queued")
        if not queued:
            print("No queued rows.")
            return
        chosen = self.pick_units(validation, free)
        if not chosen:
            print("No queued unit can start until an in-progress fixer returns.")
            print(f"Queued: {queued}")
            return
        for unit in chosen:
            for row in unit:
                self.set_status(row, "in-progress")
        self.save()
        for unit in chosen:
            self.show_unit(unit, validation, returns)
        print(f"Queued: {queued - sum(len(unit) for unit in chosen)}")


def return_files(returns):
    try:
        names = os.listdir(returns)
    except OSError:
        return []
    return [f"{returns}/{name}" for name in sorted(names)
            if name.endswith(".txt") and not name.startswith(".")]


def ingest_return(folder, ret, cites):
    """Records the return in validation.md or fixes.md, and returns that file, or None when the
    return is rejected. Neither file is saved."""
    if not ret.blocks:
        ret.reject("the file holds no return block. A block starts with an ID: line.")
        return None
    kinds = set()
    unsorted = False
    for n, block in enumerate(ret.blocks, 1):
        kind = {key for key in ("VERDICT", "STATUS") if key in block}
        if not kind:
            ret.reject(f"block {n} has neither a VERDICT nor a STATUS line.")
            unsorted = True
        kinds |= kind
    if len(kinds) > 1:
        ret.reject("the file holds both VERDICT and STATUS lines. Write the return of a validator "
                   "and the return of a fixer to separate files.")
        unsorted = True
    if unsorted:
        return None
    if kinds == {"STATUS"}:
        doc = Fixes(folder, required=True)
        doc.ingest(ret, Validation(folder))
    else:
        doc = Validation(folder, required=True)
        doc.ingest(ret, cites)
    return None if ret.bad else doc


def ingest_files(folder, names, cites, quiet=False):
    """Records the return files, and returns the exit code."""
    returns = os.path.join(folder, "returns")
    for name in names:
        if not re.fullmatch(r"[A-Za-z0-9+-]+", name):
            die(f"'{name}' is not a return file name. Pass names like LOG-2 or LOG-2+LOG-3.")
    paths = [f"{returns}/{name}.txt" for name in names] if names else return_files(returns)
    found = False
    failed = 0
    for path in paths:
        if not os.path.isfile(path):
            if names:
                print(f"ERROR: no return file '{path}'.", file=sys.stderr)
                failed = failed or 1
            continue
        found = True
        doc = ingest_return(folder, Return(path), cites)
        if doc is None:
            print(f"ERROR: kept '{path}'. Run its subagent again, then run ingest again.",
                  file=sys.stderr)
            failed = 3
            continue
        doc.save()
        try:
            os.remove(path)
        except OSError as err:
            die(f"cannot delete '{path}': {err.strerror}. "
                f"{doc.NAME} already holds the result, so delete the return file by hand.")
    if not found and not names and not quiet:
        print(f"No return files in '{returns}'.")
    return failed


def make_returns(folder):
    returns = os.path.join(folder, "returns")
    try:
        os.makedirs(returns, exist_ok=True)
    except OSError:
        die(f"cannot create '{returns}'. Check that the review directory is writable.")
    return returns


def run_validate(folder, args):
    if args:
        usage()
    report = Report(folder)
    check_ancestry(report.target())
    spec = resolve(folder, "Spec", report.document("Spec"))
    plan = resolve(folder, "Plan", report.document("Plan"))
    doc = Validation(folder)
    doc.extend(report)
    returns = make_returns(folder)
    leftovers = return_files(returns)
    if leftovers:
        doc.save()
    print(f"RETURNS={returns}")
    print(f"SPEC={spec}")
    print(f"PLAN={plan}")
    code = 0
    # Leftover returns go in first, so that a verdict from an earlier session is kept.
    if leftovers:
        code = ingest_files(folder, [], report.cites(), quiet=True)
        doc = Validation(folder)
    doc.mark_unchecked(report)
    doc.save()
    open_rows = [row for row in doc.rows if row.cells["verdict"] == "open"]
    for name in POLICIES:
        rows = [row for row in open_rows if policy(row.cells["id"]) == name]
        if rows:
            print(f"{name}:")
        for row in rows:
            print(row.text())
    print(f"Open: {len(open_rows)}")
    sys.exit(code)


def fix_options(args):
    """Returns the --auto flag, the --leave-choices flag, and the --min-sev floor, or None, from the
    arguments of fix."""
    auto = False
    leave_choices = False
    floor = None
    rest = list(args)
    while rest:
        arg = rest.pop(0)
        if arg == "--auto" and not auto:
            auto = True
        elif arg == "--leave-choices" and not leave_choices:
            leave_choices = True
        elif arg == "--min-sev" and floor is None:
            names = ", ".join(SEVERITIES[:-1]) + f", or {SEVERITIES[-1]}"
            if not rest:
                die(f"--min-sev needs a severity: {names}.", 2)
            floor = rest.pop(0)
            if floor not in SEVERITIES:
                die(f"'{floor}' is not a severity. Pass {names} to --min-sev, "
                    "spelled exactly.", 2)
        else:
            usage()
    return auto, leave_choices, floor


def run_fix(folder, args):
    auto, leave_choices, floor = fix_options(args)
    report = Report(folder)
    validation = Validation(folder)
    if validation.raw is None:
        die(f"no validation.md in '{folder}'. Run validate-review on this review directory first.")
    unvalidated = []
    for section in report.sections:
        rows = [validation.row_of[id_] for id_ in section.ids if id_ in validation.row_of]
        if not rows or rows[0].cells["verdict"] == "open":
            unvalidated.append(section.ids[0])
    if unvalidated:
        die(f"these issues have no verdict in validation.md: {', '.join(unvalidated)}. "
            "Run validate-review on this review directory, then run fix again.")
    check_ancestry(report.target())
    spec = resolve(folder, "Spec", report.document("Spec"))
    plan = resolve(folder, "Plan", report.document("Plan"))
    fixes = Fixes(folder)
    fixes.extend(validation, auto, leave_choices, floor)
    returns = make_returns(folder)
    fixes.save()
    print(f"RETURNS={returns}")
    print(f"SPEC={spec}")
    print(f"PLAN={plan}")
    # Leftover returns go in first, so that a fixer that finished is not reset to queued.
    code = ingest_files(folder, [], report.cites(), quiet=True)
    fixes = Fixes(folder, required=True)
    fixes.reset_stale()
    fixes.save()
    fixes.show_parts(validation)
    sys.exit(code)


def run_ingest(folder, names):
    sys.exit(ingest_files(folder, names, Report(folder).cites()))


def run_set(folder, args):
    if len(args) < 2 or not args[0]:
        usage()
    id_ = args[0]
    settings = {}
    note_mode = None
    for arg in args[1:]:
        key, sep, value = arg.partition("=")
        if not sep or key not in ("status", "decision", "note", "note+", "reason"):
            die(f"unknown setting '{arg}'. Use status=, decision=, note=, note+=, or reason=.")
        if key.startswith("note"):
            note_mode = "append" if key == "note+" else "replace"
            key = "note"
        settings[key] = value
    piped = [key for key in ("decision", "note", "reason") if settings.get(key) == "-"]
    if len(piped) > 1:
        die("only one of decision=, note=, note+=, and reason= may be - (stdin).")
    if piped:
        settings[piped[0]] = read_stdin()
    status = settings.get("status", "")
    reason = settings.get("reason", "")
    if status in ("", "queued", "in-progress"):
        if reason:
            die("reason= applies only to status=skipped or status=blocked.")
    elif status in ("skipped", "blocked"):
        if not flat(reason):
            die(f"status={status} needs reason=<text> for the entry in fixes.md.")
    else:
        die(f"status '{status}' is not queued, in-progress, skipped, or blocked.")
    doc = Fixes(folder, required=True)
    doc.set(id_, status, settings.get("decision"), settings.get("note", ""), note_mode, reason)
    doc.save()


def run_start(folder, args):
    if len(args) != 1:
        usage()
    if not re.fullmatch(r"[0-9]+", args[0]) or int(args[0]) == 0:
        die(f"'{args[0]}' is not a positive whole number. "
            "Pass the cap on fixers minus the fixers still running.")
    fixes = Fixes(folder, required=True)
    fixes.start(Validation(folder, required=True), os.path.join(folder, "returns"), int(args[0]))


def run_summary(folder, args):
    if args:
        usage()
    rows = Validation(folder, required=True).rows
    fixes = Fixes(folder)
    counts = {verdict: 0 for verdict in VERDICTS}
    for row in rows:
        if row.cells["verdict"] in counts:
            counts[row.cells["verdict"]] += 1
    print("Verdicts: " + ", ".join(f"{counts[verdict]} {verdict}" for verdict in VERDICTS))
    shown = {}
    for row in rows:
        shown[row] = shown_status(row, fixes.row_of.get(first_id(row.cells["id"])))
    if fixes.raw is not None:
        tally = {status: 0 for status in STATUSES}
        for status in shown.values():
            tally[status] = tally.get(status, 0) + 1
        print("Statuses: " + (", ".join(f"{n} {status}" for status, n in tally.items() if n)
                              or "none"))
    needs = sorted((row for row in rows if needs_you(row, shown[row])),
                   key=lambda row: (not is_design_level(row),
                                    *sort_key(row.cells["severity"], first_id(row.cells["id"]))))
    if not needs:
        print("Needs you: none")
        return
    print("Needs you:")
    for row in needs:
        cells = row.cells
        print(f"{cells['id']} | {cells['severity']} | {shown[row]} | {cells['title']}")


class Issue:
    """One issue of report.md, with its validation.md row and its fixes.md row, each or None."""

    def __init__(self, section, validation, fixes):
        self.section = section
        self.row = next((validation.row_of[id_] for id_ in section.ids
                         if id_ in validation.row_of), None)
        self.fixes_row = next((fixes.row_of[id_] for id_ in section.ids
                               if id_ in fixes.row_of), None)
        self.shown = shown_status(self.row, self.fixes_row)
        self.needs_you = needs_you(self.row, self.shown)


def status_detail(issue, validation, fixes):
    shown = issue.shown
    id_ = issue.section.ids[0]
    cells = issue.row.cells if issue.row else {}
    if shown == "awaiting-decision" or (shown == "validated" and needs_decision(issue.row)):
        if cells.get("judgment") == "choice":
            return (f"options: {validation.value(id_, 'Options')}; "
                    f"recommend: {validation.value(id_, 'Recommend')}")
        reasons = [reason for reason, applies in (
            ("deviates", cells.get("deviates") == "yes"),
            ("design", cells.get("judgment") == "design"),
            ("high risk", cells.get("risk") == "high")) if applies]
        return f"needs a decision: {', '.join(reasons)}" if reasons else ""
    if shown == "fixed":
        files = union_files(", ".join(fixes.values(id_, "Changed")))
        return f"changed: {files or 'none'}"
    if shown in ("rejected", "unclear"):
        return f"reason: {validation.value(id_, 'Evidence')}"
    if shown in WITH_REASON:
        return f"reason: {fixes.value(id_, 'Reason')}"
    if shown == "queued" and issue.fixes_row.cells["decision"] != "—":
        return f"decision: {unescape(issue.fixes_row.cells['decision'])}"
    return ""


def status_entry(issue, validation, fixes):
    section, row, fixes_row = issue.section, issue.row, issue.fixes_row
    cells = row.cells if row else {}
    verdict = cells.get("verdict", "open")
    fields = [unescape(section.severity)]
    if verdict != "open":
        fields.append(verdict)
    if verdict.startswith("confirmed"):
        fields.append(cells["judgment"])
    if cells.get("deviates") == "yes":
        fields.append("deviates")
    detail = status_detail(issue, validation, fixes)
    fields.append(f"**{issue.shown}**" + (f" — {detail}" if detail else ""))
    if row is not None and row.anchor() in validation.entries:
        fields.append(f"[validation](validation.md#{row.anchor()})")
    if fixes_row is not None:
        fields.append(f"[fixes](fixes.md#{fixes_row.anchor()})")
    ids = " ".join(f"[{id_}]" for id_ in section.ids)
    return [f"### {ids} {section.title}", " · ".join(fields)]


def render_status(folder):
    """Writes status.md. Returns False, and writes nothing, when validation.md is missing."""
    validation = Validation(folder)
    if validation.raw is None:
        return False
    report = Report(folder)
    fixes = Fixes(folder)
    issues = sorted((Issue(section, validation, fixes) for section in report.sections),
                    key=lambda issue: sort_key(issue.section.severity, issue.section.ids[0]))
    needs = sorted((issue for issue in issues if issue.needs_you),
                   key=lambda issue: not is_design_level(issue.row))
    others = [issue for issue in issues if not issue.needs_you]
    if any(issue.row is None or issue.row.cells["verdict"] == "open" for issue in issues):
        stage = "validating"
    elif any(row.cells["status"] in ("queued", "in-progress") for row in fixes.rows):
        stage = "fixing"
    elif fixes.raw is None or any(issue.fixes_row is None for issue in issues):
        stage = "validated"
    elif needs:
        stage = "waiting"
    else:
        stage = "done"
    files = [f"[{name}]({name}.md)" for name in ("report", "validation", "fixes")
             if os.path.isfile(os.path.join(folder, f"{name}.md"))]
    header = report.header
    lines = [f"# Status: {header.get('Label', '—')}", "", NOTICE, "",
             f"- **Stage:** {stage}",
             f"- **Target:** {header.get('Target', '—')}",
             f"- **Base:** {header.get('Base', '—')}",
             f"- **Date:** {header.get('Date', '—')}",
             f"- **Files:** {' · '.join(files)}"]
    for title, part in (("Needs you", needs), ("All other issues", others)):
        lines += ["", f"## {title}"]
        if not part:
            lines += ["", "None."]
        for issue in part:
            lines += [""] + status_entry(issue, validation, fixes)
    path = os.path.join(folder, "status.md")
    old = read_bytes(path) if os.path.lexists(path) else None
    save(path, "".join(f"{line}\n" for line in lines).encode("utf-8", ERRORS), old)
    return True


def run_render(folder, args):
    if args:
        usage()
    if not render_status(folder):
        print("No validation.md, so no status.md.")


COMMANDS = {
    "validate": run_validate, "fix": run_fix, "ingest": run_ingest, "set": run_set,
    "start": run_start, "summary": run_summary, "render": run_render,
}


def main(args):
    sys.stdout.reconfigure(encoding="utf-8", errors=ERRORS)
    sys.stderr.reconfigure(encoding="utf-8", errors=ERRORS)
    if len(args) < 2 or args[0] not in COMMANDS or not args[1]:
        usage()
    if not os.path.isdir(args[1]):
        die(f"no review directory at '{args[1]}'. Pass the folder that holds report.md.")
    COMMANDS[args[0]](os.path.realpath(args[1]), args[2:])


if __name__ == "__main__":
    main(sys.argv[1:])
