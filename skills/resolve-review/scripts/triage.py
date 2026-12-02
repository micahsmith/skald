#!/usr/bin/env python3
"""Keeps the triage table and the issue blocks of a deep-review report. Commands:
  load   <report>            Add the triage table if the report has none. Otherwise add an open
                             row inside the table for each issue that lacks one. Create the
                             returns directory. Print each row that is not fixed, rejected, or
                             skipped. When the issue names a group, print `  group: <IDs>` under
                             its row. <IDs> are the other IDs of the group, joined with `, `.
                             The group comes from the `- Group:` line of the issue's Validation
                             block, or else from a `Group:` sentence in the row's Note.
  ingest <report> [<name>...] Record each return file in the returns directory, then delete it.
                             With names, record only those files. A name is a file name without
                             `.txt`, such as `LOG-2` or `LOG-2+LOG-3`.
  set    <report> <ID> [status=<status>] [note=<text>|note+=<text>] [reason=<text>]
                             <status> is queued, in-progress, skipped, or blocked. skipped and
                             blocked need a reason, which the resolution block records.
                             A value of `-` reads that text from stdin. Pass free text this way,
                             through a heredoc with a quoted delimiter, so the shell expands
                             nothing in it. Only one of note=, note+=, and reason= may be `-`.
                             note= replaces the note. note+= appends the text to the note after a
                             space, or replaces the note when it holds only the placeholder `—`.
The returns directory is the report path without `.md`, plus `.returns`. Each subagent writes
its return block to `<returns directory>/<ID>.txt`. A fixer unit of several rows uses the first ID
of each row, joined with `+`, as in `LOG-2+LOG-3.txt`. A file MUST hold one block per row in its
name and no other block.
"""

import os
import re
import shutil
import sys
import tempfile

if sys.version_info < (3, 11):
    sys.exit(
        "ERROR: triage.py needs Python 3.11 or later, but python3 is %d.%d.%d. Install a newer python3."
        % sys.version_info[:3]
    )

RETURN_KEYS = (
    "ID", "VERDICT", "JUDGMENT", "RISK", "FOOTPRINT", "GROUP", "REASON", "FIX", "OPTIONS",
    "RECOMMEND", "STATUS", "FILES", "TESTS", "NOTE", "NEEDS",
)
COLUMNS = ("id", "title", "verdict", "judgment", "risk", "status", "files", "note")
HEADER = "| ID | Title | Verdict | Judgment | Risk | Status | Files Touched | Note |"
DIVIDER = "| --- | --- | --- | --- | --- | --- | --- | --- |"
RETRY = "Retry after a blocked return. The first fixer wrote:"
ID_PATTERN = re.compile(r"[A-Z]+-[0-9]+")
# Surrogate escapes carry bytes that are not UTF-8 through unchanged.
ERRORS = "surrogateescape"


def usage():
    sys.stderr.write(__doc__)
    sys.exit(2)


def die(message):
    print("ERROR: " + message, file=sys.stderr)
    sys.exit(1)


def trim(s):
    return s.strip(" \t\r")


def flat(s):
    return trim(re.sub(r"[\r\n]+", " ", s))


def esc(s):
    return s.replace("|", "\\|")


def split_lines(text):
    # str.splitlines() would also split at \r, which can end a report line.
    lines = text.split("\n")
    if lines[-1] == "":
        lines.pop()
    return lines


def read_text(path):
    with open(path, "rb") as f:
        return f.read().decode("utf-8", ERRORS)


def split_row(line):
    line = trim(line)
    if line.startswith("|"):
        line = line[1:]
    if len(line) > 1 and line.endswith("|") and line[-2] != "\\":
        line = line[:-1]
    return [trim(cell) for cell in re.split(r"(?<!\\)\|", line)]


def ticks(value):
    if trim(value).lower() == "none":
        return ""
    out = []
    for path in value.split(","):
        path = trim(path.replace("`", ""))
        while path.startswith("./"):
            path = path[2:]
        path = re.sub(r":[0-9]+(-[0-9]+)?\Z", "", path)
        if path:
            out.append("`" + path + "`")
    return ", ".join(out)


def tokens(cell):
    return re.findall(r"`([^`]+)`", cell)


def bad_path(value):
    for path in tokens(ticks(value)):
        if path.startswith("/") or re.search(r"[ \t]", path):
            return path
    return ""


def union_files(cell):
    return ", ".join("`" + path + "`" for path in dict.fromkeys(tokens(cell)))


def ids_in(text, own):
    seen = {trim(part) for part in own.split(",")}
    out = []
    for id_ in ID_PATTERN.findall(text):
        if id_ not in seen:
            seen.add(id_)
            out.append(id_)
    return ", ".join(out)


def first_id(cell):
    return trim(cell.split(",")[0])


def options(text):
    out = []
    for line in text.split("\n"):
        line = re.sub(r"^[-*][ \t]+", "", trim(line))
        if not line:
            continue
        if re.match(r"[A-Z][.)]", line):
            line = "(" + line[0] + ") " + trim(line[2:])
        out.append(line)
    return " ".join(out)


def keep_changed(new, old):
    if not re.search(r"\n[ \t]+- Changed:", old):
        return new
    if new == "":
        return old
    kept = [line for line in old.split("\n")[1:] if not re.match(r"[ \t]+- Reason:", line)]
    return "\n".join([new] + kept)


def fence_opens(line):
    m = re.match(r"[ \t]*(`{3,}|~{3,})", line)
    if not m:
        return None
    char = line[m.start(1)]
    if char == "`" and "`" in line[m.end(1):]:
        return None
    return char, m.start(1), m.end(1) - m.start(1)


def fence_closes(line, fence):
    m = re.fullmatch(r"[ \t]*(`{3,}|~{3,})[ \t\r]*", line)
    if not m:
        return False
    char, indent, length = fence
    return line[m.start(1)] == char and m.start(1) <= indent and m.end(1) - m.start(1) >= length


class Row:
    def __init__(self, cells, line=None):
        self.cells = dict(zip(COLUMNS, cells))
        self.line = line
        self.dirty = False

    def text(self):
        return "|" + "".join(" " + self.cells[name] + " |" for name in COLUMNS)


class Section:
    def __init__(self, start, ids, title):
        self.start = start
        self.end = start
        self.ids = ids
        self.title = title
        self.validation = None
        self.resolution = None
        self.dirty = False


class Return:
    def __init__(self, path):
        self.path = path
        self.bad = False
        self.blocks = []
        key = None
        for line in split_lines(read_text(path)):
            if re.match(r"[ \t]*(```|~~~)", line):
                continue
            m = re.match(r"([A-Z]+):", line)
            if m:
                if m.group(1) not in RETURN_KEYS:
                    self.reject("unknown key " + m.group(1)
                                + ": in the return block. Use only the keys in the return format.")
                    continue
                key = m.group(1)
                if key == "ID" or not self.blocks:
                    self.blocks.append({})
                self.blocks[-1][key] = trim(line[m.end():])
            elif key and trim(line):
                block = self.blocks[-1]
                old = block.get(key, "")
                joint = "" if old == "" else "\n" if key == "OPTIONS" else " "
                block[key] = old + joint + trim(line)

    def reject(self, message):
        print("ERROR: " + self.path + ": " + message, file=sys.stderr)
        self.bad = True


def word(block, key):
    return trim(re.sub(r"[`*]", "", block.get(key, "").lower()))


class Report:
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            self.raw = f.read()
        self.lines = split_lines(self.raw.decode("utf-8", ERRORS))
        self.incode = [False] * len(self.lines)
        self.rows = []
        self.row_of = {}
        self.sections = []
        self.sec_of = {}
        self.summary = self.summary_end = None
        self.triage = self.triage_end = None
        self.table_after = None
        self.rows_after = None
        self.new_rows = []
        self.index()

    def index(self):
        fence = None
        section = None
        last = len(self.lines) - 1
        for i, line in enumerate(self.lines):
            if fence:
                self.incode[i] = True
                if fence_closes(line, fence):
                    fence = None
                continue
            fence = fence_opens(line)
            if fence:
                self.incode[i] = True
                continue
            m = re.match(r"#+ ", line)
            if not m:
                if (self.triage is not None and self.triage_end is None
                        and re.match(r"\|[ \t]*[A-Z]+-[0-9]+", line)):
                    self.add_row(i)
                continue
            level = m.end() - 1
            if level > 3:
                continue
            if section:
                section.end = i - 1
                section = None
            if level <= 2:
                if self.summary is not None and self.summary_end is None:
                    self.summary_end = i - 1
                if self.triage is not None and self.triage_end is None:
                    self.triage_end = i - 1
                if re.fullmatch(r"## Summary[ \t]*", line):
                    self.summary = i
                if re.fullmatch(r"## Triage[ \t]*", line):
                    self.triage = i
            if level == 3 and line.startswith("### ["):
                section = self.add_section(i)
        if section:
            section.end = last
        if self.summary is not None and self.summary_end is None:
            self.summary_end = last
        if self.triage is not None and self.triage_end is None:
            self.triage_end = last

    def add_row(self, i):
        cells = split_row(self.lines[i])
        if len(cells) != len(COLUMNS):
            die("the triage row at line %d has %d cells, but the table has 8 columns. "
                "Fix the row, then run the command again." % (i + 1, len(cells)))
        row = Row(cells, i)
        self.rows.append(row)
        for part in row.cells["id"].split(","):
            part = trim(part)
            if not ID_PATTERN.fullmatch(part):
                die('the ID cell of the triage row at line %d holds "%s", which is not an ID. '
                    "Fix the row, then run the command again." % (i + 1, part))
            self.row_of[part] = row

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
            die('the heading at line %d is not in the form "### [ID] [ID] title", with each ID in its '
                "own brackets and one space between. Fix the heading, then run the command again."
                % (i + 1))
        section = Section(i, ids, title)
        self.sections.append(section)
        for id_ in ids:
            self.sec_of[id_] = section
        return section

    def group_of(self, row):
        section = self.sec_of.get(first_id(row.cells["id"]))
        if section:
            in_validation = False
            for i in range(section.start, section.end + 1):
                line = self.lines[i]
                if self.incode[i]:
                    in_validation = False
                elif line.startswith("- **Validation:**"):
                    in_validation = True
                elif in_validation and re.match(r"[ \t]+- Group: ", line):
                    return line
                elif not re.match(r"[ \t]+[^ \t]", line):
                    in_validation = False
        # Reports from the old skill keep the group in the Note cell. Other IDs in the note are
        # unrelated.
        m = re.search(r"Group:[^.]*", row.cells["note"])
        return m.group(0) if m else ""

    def has_changed(self, section):
        return any(not self.incode[i] and re.match(r"[ \t]+- Changed:", self.lines[i])
                   for i in range(section.start, section.end + 1))

    def load(self):
        if self.triage is not None:
            for i in range(self.triage + 1, self.triage_end + 1):
                if not self.incode[i] and self.lines[i].startswith("|"):
                    self.rows_after = i
            for section in self.sections:
                if any(id_ in self.row_of for id_ in section.ids):
                    continue
                if self.rows_after is None:
                    die("the triage table has no header row, so new rows have no place to go. "
                        "Fix the table, then run the command again.")
                row = new_row(section)
                self.rows.append(row)
                self.new_rows.append(row)
                for id_ in section.ids:
                    self.row_of[id_] = row
        else:
            if self.summary is None:
                die('the report has no "## Summary" section, so the triage table has no place to go. '
                    "Check that the file is a deep-review report.")
            if not self.sections:
                die('the report has no issues. Each issue starts with a "### [ID]" heading.')
            self.rows = [new_row(section) for section in self.sections]
            self.table_after = self.summary_end
        done = {"fixed": 0, "rejected": 0, "skipped": 0}
        for row in self.rows:
            status = row.cells["status"]
            if status in done:
                done[status] += 1
                continue
            print(row.text())
            group = ids_in(self.group_of(row), row.cells["id"])
            if group:
                print("  group: " + group)
        print("Done: %d fixed, %d rejected, %d skipped."
              % (done["fixed"], done["rejected"], done["skipped"]))

    def ingest(self, ret):
        if self.triage is None:
            die("the report has no triage table. Run load first.")
        if not ret.blocks:
            ret.reject("the file holds no return block. A block starts with an ID: line.")
            return
        ids = []
        for n, block in enumerate(ret.blocks, 1):
            m = ID_PATTERN.search(block.get("ID", ""))
            id_ = m.group(0) if m else ""
            ids.append(id_)
            if not id_:
                ret.reject("block %d has no ID." % n)
            elif id_ not in self.row_of or id_ not in self.sec_of:
                ret.reject(id_ + " has no row in the triage table, or no issue heading.")
            elif block.get("VERDICT", ""):
                check_validation(ret, block, id_)
            elif block.get("STATUS", ""):
                check_fix(ret, block, id_)
            else:
                ret.reject(id_ + ": the block has neither a VERDICT nor a STATUS line.")
        if ret.bad:
            return
        self.check_rows(ret)
        if ret.bad:
            return
        applied = set()
        for block, id_ in zip(ret.blocks, ids):
            if block.get("VERDICT", ""):
                self.apply_validation(block, id_)
            else:
                self.apply_fix(block, id_, applied)

    def check_rows(self, ret):
        name = re.sub(r"\.txt\Z", "", ret.path.rsplit("/", 1)[-1])
        named = set()
        for part in name.split("+"):
            if part not in self.row_of:
                ret.reject("the file name names " + part + ", which has no row in the triage table.")
                return
            named.add(self.row_of[part])
        got = set()
        for n, block in enumerate(ret.blocks, 1):
            row = None
            for id_ in ID_PATTERN.findall(block.get("ID", "")):
                if id_ not in self.row_of:
                    continue
                if row is not None and row is not self.row_of[id_]:
                    ret.reject("block %d has an ID: line that spans more than one row. "
                               "Write one block per row." % n)
                    return
                row = self.row_of[id_]
            if row is not None:
                got.add(row)
        if got - named:
            ret.reject("the file holds a block for a row that its name does not list.")
        elif named - got:
            ret.reject("the file holds no block for a row that its name lists.")

    def apply_validation(self, block, id_):
        row = self.row_of[id_]
        section = self.sec_of[id_]
        if row.cells["status"] != "open":
            print("%s: ignored, because its status is %s, not open." % (id_, row.cells["status"]))
            return
        verdict = word(block, "VERDICT")
        judgment = word(block, "JUDGMENT")
        risk = word(block, "RISK")
        row.cells["verdict"] = verdict
        validation = "- **Validation:** " + verdict + "\n  - Evidence: " + flat(block.get("REASON", ""))
        confirmed = verdict.startswith("confirmed")
        if confirmed:
            row.cells["judgment"] = judgment
            row.cells["risk"] = risk
            row.cells["files"] = esc(ticks(block.get("FOOTPRINT", "")))
            status = "queued" if judgment == "mechanical" and risk != "high" else "awaiting-decision"
            if verdict == "confirmed-alt":
                validation += "\n  - Fix: " + flat(block.get("FIX", ""))
            if judgment == "choice":
                validation += ("\n  - Options: " + options(block.get("OPTIONS", ""))
                               + "\n  - Recommend: " + flat(block.get("RECOMMEND", "")))
            group = ids_in(block.get("GROUP", ""), row.cells["id"])
            if group:
                validation += "\n  - Group: " + group
        else:
            status = verdict
            section.resolution = "- **Resolution:** " + verdict
        row.cells["status"] = status
        row.dirty = True
        section.validation = validation
        section.dirty = True
        print(id_ + ": " + verdict + (", " + judgment + ", " + risk if confirmed else "") + " -> " + status)

    def apply_fix(self, block, id_, applied):
        row = self.row_of[id_]
        section = self.sec_of[id_]
        if row in applied:
            return
        applied.add(row)
        if row.cells["status"] != "in-progress":
            print("%s: ignored, because its status is %s, not in-progress." % (id_, row.cells["status"]))
            return
        status = word(block, "STATUS")
        tests = flat(block.get("TESTS", "")) or "not run"
        note = flat(block.get("NOTE", ""))
        needs = ticks(block.get("NEEDS", ""))
        have = set(tokens(row.cells["files"]))
        added = ", ".join("`" + path + "`" for path in tokens(needs) if path not in have)
        if status == "fixed":
            files = ticks(block.get("FILES", ""))
            row.cells["status"] = "fixed"
            if self.has_changed(section):
                row.cells["files"] = esc(union_files(row.cells["files"] + ", " + files))
            else:
                row.cells["files"] = esc(files) if files else "—"
            section.resolution = ("- **Resolution:** fixed\n  - Changed: " + (files or "none")
                                  + ".\n  - Tests: " + tests + "\n  - Note: " + note)
            print(id_ + ": fixed")
        elif added:
            row.cells["status"] = "queued"
            row.cells["files"] = esc(union_files(row.cells["files"] + ", " + needs))
            print(id_ + ": queued, with " + added + " added to the footprint")
        elif RETRY not in row.cells["note"]:
            row.cells["status"] = "queued"
            row.cells["note"] = note_prefix(row) + esc(RETRY + " " + note)
            print(id_ + ": queued for one retry on the session default model. " + note)
        else:
            row.cells["status"] = "blocked"
            resolution = "- **Resolution:** blocked\n  - Reason: " + note
            if not re.search(r"(^|— *)not run", tests):
                resolution += "\n  - Tests: " + tests
            section.resolution = resolution
            print(id_ + ": blocked. " + note)
        row.dirty = True
        section.dirty = True

    def set_row(self, id_, status, note, note_mode, reason):
        if self.triage is None:
            die("the report has no triage table. Run load first.")
        if id_ not in self.row_of:
            die(id_ + " has no row in the triage table. Run load to list the rows.")
        row = self.row_of[id_]
        if status:
            if id_ not in self.sec_of:
                die(id_ + " has no issue heading, so its resolution block has no place to go.")
            section = self.sec_of[id_]
            row.cells["status"] = status
            if status in ("skipped", "blocked"):
                section.resolution = "- **Resolution:** " + status + "\n  - Reason: " + flat(reason)
            else:
                section.resolution = ""
            section.dirty = True
        if note_mode == "append":
            if flat(note):
                row.cells["note"] = note_prefix(row) + esc(flat(note))
        elif note_mode == "replace":
            row.cells["note"] = esc(flat(note)) if flat(note) else "—"
        row.dirty = True
        print(row.cells["id"] + ": " + row.cells["status"] + " | " + row.cells["note"])

    def section_lines(self, section):
        body = []
        old_validation = old_resolution = ""
        block = None
        for i in range(section.start, section.end + 1):
            line = self.lines[i]
            if not self.incode[i] and line.startswith("- **Validation:**"):
                block = "validation"
                old_validation = line
            elif not self.incode[i] and line.startswith("- **Resolution:**"):
                block = "resolution"
                old_resolution = line
            elif block and re.match(r"[ \t]+[^ \t]", line):
                if block == "validation":
                    old_validation += "\n" + line
                else:
                    old_resolution += "\n" + line
            else:
                block = None
                body.append(line)
        while body and trim(body[-1]) == "":
            body.pop()
        validation = old_validation if section.validation is None else section.validation
        resolution = (old_resolution if section.resolution is None
                      else keep_changed(section.resolution, old_resolution))
        if (validation or resolution) and not (body and body[-1].startswith("- ")):
            body.append("")
        if validation:
            body.append(validation)
        if resolution:
            body.append(resolution)
        if section.end < len(self.lines) - 1:
            body.append("")
        return body

    def table_lines(self):
        out = [] if trim(self.lines[self.table_after]) == "" else [""]
        return out + ["## Triage", "", HEADER, DIVIDER] + [row.text() for row in self.rows] + [""]

    def render(self):
        row_at = {row.line: row for row in self.rows if row.dirty}
        section_at = {section.start: section for section in self.sections if section.dirty}
        out = []
        i = 0
        while i < len(self.lines):
            if i in row_at:
                out.append(row_at[i].text())
            elif i in section_at:
                out.extend(self.section_lines(section_at[i]))
                i = section_at[i].end
            else:
                out.append(self.lines[i])
            if i == self.table_after:
                out.extend(self.table_lines())
            if i == self.rows_after:
                out.extend(row.text() for row in self.new_rows)
            i += 1
        return "".join(line + "\n" for line in out)

    def save(self):
        data = self.render().encode("utf-8", ERRORS)
        if data == self.raw:
            return
        folder = os.path.dirname(self.path) or "."
        try:
            fd, tmp = tempfile.mkstemp(prefix=os.path.basename(self.path) + ".", dir=folder)
        except OSError:
            die("cannot create a temporary file next to '%s'. Check that its folder is writable."
                % self.path)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            shutil.copymode(self.path, tmp)
            os.replace(tmp, self.path)
        except OSError as err:
            os.unlink(tmp)
            die("cannot replace '%s': %s. Check that its folder is writable." % (self.path, err.strerror))


def new_row(section):
    return Row([", ".join(section.ids), esc(section.title), "—", "—", "—", "open", "—", "—"])


def note_prefix(row):
    note = row.cells["note"]
    return "" if note in ("—", "") else note + " "


def check_validation(ret, block, id_):
    verdict = word(block, "VERDICT")
    judgment = word(block, "JUDGMENT")
    risk = word(block, "RISK")
    if verdict not in ("confirmed", "confirmed-alt", "rejected", "unclear"):
        ret.reject(id_ + ": VERDICT must be confirmed, confirmed-alt, rejected, or unclear.")
        return
    if block.get("REASON", "") == "":
        ret.reject(id_ + ": REASON is empty.")
    if not verdict.startswith("confirmed"):
        return
    if judgment not in ("mechanical", "choice", "design"):
        ret.reject(id_ + ": JUDGMENT must be mechanical, choice, or design.")
    if risk not in ("low", "medium", "high"):
        ret.reject(id_ + ": RISK must be low, medium, or high.")
    footprint = block.get("FOOTPRINT", "")
    if ticks(footprint) == "":
        ret.reject(id_ + ": FOOTPRINT is empty.")
    bad = bad_path(footprint)
    if bad:
        ret.reject(id_ + ': FOOTPRINT entry "' + bad + '" must be one path relative to the repository root.')
    if verdict == "confirmed-alt" and block.get("FIX", "") == "":
        ret.reject(id_ + ": FIX is empty, but the verdict is confirmed-alt.")
    if judgment == "choice" and (block.get("OPTIONS", "") == "" or block.get("RECOMMEND", "") == ""):
        ret.reject(id_ + ": OPTIONS and RECOMMEND are required, because the judgment is choice.")


def check_fix(ret, block, id_):
    status = word(block, "STATUS")
    if status not in ("fixed", "blocked"):
        ret.reject(id_ + ": STATUS must be fixed or blocked.")
        return
    if block.get("NOTE", "") == "":
        ret.reject(id_ + ": NOTE is empty.")
    files = block.get("FILES", "")
    if status == "fixed" and ticks(files) == "" and trim(files).lower() != "none":
        ret.reject(id_ + ": FILES is empty, but the status is fixed.")
    bad = bad_path(block.get("NEEDS", ""))
    if bad:
        ret.reject(id_ + ': NEEDS entry "' + bad + '" must be one path relative to the repository root.')


def read_stdin():
    return sys.stdin.buffer.read().decode("utf-8", ERRORS).rstrip("\n")


def return_files(returns):
    try:
        names = os.listdir(returns)
    except OSError:
        return []
    return [returns + "/" + name for name in sorted(names)
            if name.endswith(".txt") and not name.startswith(".")]


def run_load(report, returns, args):
    if args:
        usage()
    try:
        os.makedirs(returns, exist_ok=True)
    except OSError:
        die("cannot create '%s'. Check that the report's folder is writable." % returns)
    print("RETURNS=" + returns)
    doc = Report(report)
    doc.load()
    doc.save()


def run_ingest(report, returns, names):
    for name in names:
        if not re.fullmatch(r"[A-Za-z0-9+-]+", name):
            die("'%s' is not a return file name. Pass names like LOG-2 or LOG-2+LOG-3." % name)
    paths = [returns + "/" + name + ".txt" for name in names] if names else return_files(returns)
    found = False
    failed = 0
    for path in paths:
        if not os.path.isfile(path):
            if names:
                print("ERROR: no return file '%s'." % path, file=sys.stderr)
                failed = failed or 1
            continue
        found = True
        ret = Return(path)
        doc = Report(report)
        doc.ingest(ret)
        if ret.bad:
            print("ERROR: kept '%s'. Run its subagent again, then run ingest again." % path, file=sys.stderr)
            failed = 3
            continue
        doc.save()
        os.remove(path)
    if not found and not names:
        print("No return files in '%s'." % returns)
    sys.exit(failed)


def run_set(report, args):
    if not args or not args[0] or len(args) < 2:
        usage()
    id_ = args[0]
    status = note = reason = ""
    note_mode = None
    for arg in args[1:]:
        if arg.startswith("status="):
            status = arg[len("status="):]
        elif arg.startswith("note="):
            note = arg[len("note="):]
            note_mode = "replace"
        elif arg.startswith("note+="):
            note = arg[len("note+="):]
            note_mode = "append"
        elif arg.startswith("reason="):
            reason = arg[len("reason="):]
        else:
            die("unknown setting '%s'. Use status=, note=, note+=, or reason=." % arg)
    if note == "-" and reason == "-":
        die("only one of note=, note+=, and reason= may be - (stdin).")
    if note == "-":
        note = read_stdin()
    if reason == "-":
        reason = read_stdin()
    if status in ("", "queued", "in-progress"):
        if reason:
            die("reason= applies only to status=skipped or status=blocked.")
    elif status in ("skipped", "blocked"):
        if not reason:
            die("status=%s needs reason=<text> for the resolution block." % status)
    else:
        die("status '%s' is not queued, in-progress, skipped, or blocked." % status)
    doc = Report(report)
    doc.set_row(id_, status, note, note_mode, reason)
    doc.save()


def main(args):
    sys.stdout.reconfigure(encoding="utf-8", errors=ERRORS)
    sys.stderr.reconfigure(encoding="utf-8", errors=ERRORS)
    if len(args) < 2 or not args[0] or not args[1]:
        usage()
    command, report, rest = args[0], args[1], args[2:]
    if not os.path.isfile(report):
        die("no report at '%s'. Pass the path of a deep-review report." % report)
    returns = (report[:-3] if report.endswith(".md") else report) + ".returns"
    if command == "load":
        run_load(report, returns, rest)
    elif command == "ingest":
        run_ingest(report, returns, rest)
    elif command == "set":
        run_set(report, rest)
    else:
        usage()


if __name__ == "__main__":
    main(sys.argv[1:])
