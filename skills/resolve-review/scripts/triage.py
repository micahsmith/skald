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
                             note= replaces the note, but keeps the retry marker and the text
                             after it, behind the new text. note+= appends the text to the note
                             after a space, or replaces the note when it holds only the
                             placeholder `—`.
  start  <report> <free>     Start up to <free> fixer units. <free> is a positive whole number.
                             A unit is a set of queued rows linked by group, or one queued row. A
                             unit starts only when it shares no file with an in-progress row or an
                             earlier started unit. A unit with a row that names no file starts
                             alone, and only when no row is in-progress. Set each started row to
                             in-progress. Print each unit's return path, model, and the files,
                             note, and fix of each row, then the count of rows still queued.
The returns directory is the report path without `.md`, plus `.returns`. Each subagent writes
its return block to `<returns directory>/<ID>.txt`. A fixer unit of several rows uses the first ID
of each row, joined with `+`, as in `LOG-2+LOG-3.txt`. A file MUST hold one block per row in its
name and no other block.
"""

import os
import re
import sys

if sys.version_info < (3, 11):
    major, minor, micro = sys.version_info[:3]
    sys.exit(
        "ERROR: triage.py needs Python 3.11 or later, "
        f"but python3 is {major}.{minor}.{micro}. Install a newer python3."
    )

RETURN_KEYS = (
    "ID", "VERDICT", "JUDGMENT", "RISK", "FOOTPRINT", "GROUP", "REASON", "FIX", "OPTIONS",
    "RECOMMEND", "STATUS", "FILES", "TESTS", "NOTE", "NEEDS",
)
COLUMNS = ("id", "title", "verdict", "judgment", "risk", "status", "files", "note")
HEADER = "| ID | Title | Verdict | Judgment | Risk | Status | Files Touched | Note |"
DIVIDER = "| --- | --- | --- | --- | --- | --- | --- | --- |"
RETRY = "Retry after a blocked return. The first fixer wrote:"
ID_PATTERN = re.compile(r"(?<![A-Z])[A-Z]+-[0-9]+")
# Surrogate escapes carry bytes that are not UTF-8 through unchanged.
ERRORS = "surrogateescape"


def usage():
    sys.stderr.write(__doc__)
    sys.exit(2)


def die(message):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


CONTROL_CHARS = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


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


def split_row(line):
    line = trim(line)
    if line.startswith("|"):
        line = line[1:]
    if len(line) > 1 and line.endswith("|") and line[-2] != "\\":
        line = line[:-1]
    return [trim(cell) for cell in re.split(r"(?<!\\)\|", line)]


def normalize_paths(value):
    if trim(value).lower() == "none":
        return ""
    out = []
    for path in value.split(","):
        path = trim(path.replace("`", ""))
        while path.startswith("./"):
            path = path[2:]
        path = re.sub(r":[0-9]+(-[0-9]+)?\Z", "", path)
        if path:
            out.append(f"`{path}`")
    return ", ".join(out)


def code_spans(cell):
    return re.findall(r"`([^`]+)`", cell)


def bad_path(value):
    for path in code_spans(normalize_paths(value)):
        if path.startswith("/") or re.search(r"[ \t]", path):
            return path
    return ""


def union_files(cell):
    return ", ".join(f"`{path}`" for path in dict.fromkeys(code_spans(cell)))


def unescape(s):
    return s.replace("\\|", "|")


def row_files(row):
    return set(code_spans(unescape(row.cells["files"])))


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
        return "|" + "".join(f" {self.cells[name]} |" for name in COLUMNS)


class Section:
    def __init__(self, start, ids, title):
        self.start = start
        self.end = start
        self.ids = ids
        self.title = title
        self.validation = None
        self.resolution = None
        self.dirty = False


def field_keyword(block, key):
    return trim(re.sub(r"[`*]", "", block.get(key, "").lower()))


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


def new_row(section):
    ids = ", ".join(section.ids)
    return Row([ids, esc(section.title), "—", "—", "—", "open", "—", "—"])


def note_prefix(row):
    note = row.cells["note"]
    return "" if note in ("—", "") else f"{note} "


def check_validation(ret, block, id_):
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
    missing = block.get("OPTIONS", "") == "" or block.get("RECOMMEND", "") == ""
    if judgment == "choice" and missing:
        ret.reject(f"{id_}: OPTIONS and RECOMMEND are required, because the judgment is choice.")


def check_fix(ret, block, id_):
    status = field_keyword(block, "STATUS")
    if status not in ("fixed", "blocked"):
        ret.reject(f"{id_}: STATUS must be fixed or blocked.")
        return
    if block.get("NOTE", "") == "":
        ret.reject(f"{id_}: NOTE is empty.")
    files = block.get("FILES", "")
    if status == "fixed" and normalize_paths(files) == "" and trim(files).lower() != "none":
        ret.reject(f"{id_}: FILES is empty, but the status is fixed.")
    bad = bad_path(block.get("NEEDS", ""))
    if bad:
        ret.reject(f'{id_}: NEEDS entry "{bad}" must be one path relative to the repository root.')


class Report:
    def __init__(self, path):
        self.path = path
        self.raw = read_bytes(path)
        self.lines = split_lines(self.raw.decode("utf-8", ERRORS))
        self.incode = [False] * len(self.lines)
        self.rows = []
        self.row_of = {}
        self.sections = []
        self.sec_of = {}
        self.summary_line = self.summary_end = None
        self.triage_line = self.triage_end = None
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
                if (self.triage_line is not None and self.triage_end is None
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
                if self.summary_line is not None and self.summary_end is None:
                    self.summary_end = i - 1
                if self.triage_line is not None and self.triage_end is None:
                    self.triage_end = i - 1
                if re.fullmatch(r"## Summary[ \t]*", line):
                    self.summary_line = i
                if re.fullmatch(r"## Triage[ \t]*", line):
                    self.triage_line = i
            if level == 3 and line.startswith("### ["):
                section = self.add_section(i)
        if section:
            section.end = last
        if self.summary_line is not None and self.summary_end is None:
            self.summary_end = last
        if self.triage_line is not None and self.triage_end is None:
            self.triage_end = last

    def add_row(self, i):
        cells = split_row(self.lines[i])
        if len(cells) != len(COLUMNS):
            die(f"the triage row at line {i + 1} has {len(cells)} cells, "
                f"but the table has {len(COLUMNS)} columns. "
                "Fix the row, then run the command again.")
        row = Row(cells, i)
        self.rows.append(row)
        for part in row.cells["id"].split(","):
            part = trim(part)
            if not ID_PATTERN.fullmatch(part):
                die(f'the ID cell of the triage row at line {i + 1} holds "{part}", '
                    "which is not an ID. Fix the row, then run the command again.")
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
            die(f'the heading at line {i + 1} is not in the form "### [ID] [ID] title", '
                "with each ID in its own brackets and one space between. "
                "Fix the heading, then run the command again.")
        section = Section(i, ids, title)
        self.sections.append(section)
        for id_ in ids:
            self.sec_of[id_] = section
        return section

    def validation_line(self, row, key):
        section = self.sec_of.get(first_id(row.cells["id"]))
        if section:
            in_validation = False
            for i in range(section.start, section.end + 1):
                line = self.lines[i]
                if self.incode[i]:
                    in_validation = False
                elif line.startswith("- **Validation:**"):
                    in_validation = True
                elif in_validation and re.match(rf"[ \t]+- {key}: ", line):
                    return line
                elif not re.match(r"[ \t]+[^ \t]", line):
                    in_validation = False
        return ""

    def group_text(self, row):
        line = self.validation_line(row, "Group")
        if line:
            return line
        # Reports from the old skill keep the group in the Note cell. Other IDs in the note are
        # unrelated. Text after the retry marker comes from a fixer, so it never names a group.
        m = re.search(r"Group:[^.]*", row.cells["note"].split(RETRY)[0])
        return m.group(0) if m else ""

    def load(self):
        if self.triage_line is not None:
            for i in range(self.triage_line + 1, self.triage_end + 1):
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
            if self.summary_line is None:
                die('the report has no "## Summary" section, '
                    "so the triage table has no place to go. "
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
            group = ids_in(self.group_text(row), row.cells["id"])
            if group:
                print(f"  group: {group}")
        print(f"Done: {done['fixed']} fixed, {done['rejected']} rejected, "
              f"{done['skipped']} skipped.")

    def ingest(self, ret):
        if self.triage_line is None:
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
                ret.reject(f"block {n} has no ID.")
            elif id_ not in self.row_of or id_ not in self.sec_of:
                ret.reject(f"{id_} has no row in the triage table, or no issue heading. "
                           f"Add a `### [{id_}]` heading for it, or run load to list the rows.")
            elif block.get("VERDICT", ""):
                check_validation(ret, block, id_)
            elif block.get("STATUS", ""):
                check_fix(ret, block, id_)
            else:
                ret.reject(f"{id_}: the block has neither a VERDICT nor a STATUS line.")
        if ret.bad:
            return
        self.check_rows(ret)
        if ret.bad:
            return
        for block, id_ in zip(ret.blocks, ids):
            if block.get("VERDICT", ""):
                self.apply_validation(block, id_)
            else:
                self.apply_fix(block, id_)

    def check_rows(self, ret):
        name = os.path.basename(ret.path).removesuffix(".txt")
        named = set()
        for part in name.split("+"):
            if part not in self.row_of:
                ret.reject(f"the file name names {part}, which has no row in the triage table.")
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

    def apply_validation(self, block, id_):
        row = self.row_of[id_]
        section = self.sec_of[id_]
        if row.cells["status"] != "open":
            print(f"{id_}: ignored, because its status is {row.cells['status']}, not open.")
            return
        verdict = field_keyword(block, "VERDICT")
        judgment = field_keyword(block, "JUDGMENT")
        risk = field_keyword(block, "RISK")
        row.cells["verdict"] = verdict
        validation = (f"- **Validation:** {verdict}\n"
                      f"  - Evidence: {flat(block.get('REASON', ''))}")
        confirmed = verdict.startswith("confirmed")
        if confirmed:
            row.cells["judgment"] = judgment
            row.cells["risk"] = risk
            row.cells["files"] = esc(normalize_paths(block.get("FOOTPRINT", "")))
            if judgment == "mechanical" and risk != "high":
                status = "queued"
            else:
                status = "awaiting-decision"
            if verdict == "confirmed-alt":
                validation += f"\n  - Fix: {flat(block.get('FIX', ''))}"
            if judgment == "choice":
                validation += (f"\n  - Options: {format_options(block.get('OPTIONS', ''))}"
                               f"\n  - Recommend: {flat(block.get('RECOMMEND', ''))}")
            group = ids_in(block.get("GROUP", ""), row.cells["id"])
            if group:
                validation += f"\n  - Group: {group}"
        else:
            status = verdict
            section.resolution = f"- **Resolution:** {verdict}"
        row.cells["status"] = status
        row.dirty = True
        section.validation = validation
        section.dirty = True
        detail = f", {judgment}, {risk}" if confirmed else ""
        print(f"{id_}: {verdict}{detail} -> {status}")

    def apply_fix(self, block, id_):
        row = self.row_of[id_]
        section = self.sec_of[id_]
        if row.cells["status"] not in ("queued", "fixed", "in-progress"):
            print(f"{id_}: ignored, because its status is {row.cells['status']}, "
                  "not queued, fixed, or in-progress.")
            return
        status = field_keyword(block, "STATUS")
        tests = flat(block.get("TESTS", "")) or "not run"
        note = flat(block.get("NOTE", ""))
        needs = normalize_paths(block.get("NEEDS", ""))
        have = set(code_spans(row.cells["files"]))
        added = ", ".join(f"`{path}`" for path in code_spans(needs) if path not in have)
        if status == "fixed":
            files = normalize_paths(block.get("FILES", ""))
            row.cells["status"] = "fixed"
            row.cells["files"] = esc(union_files(f"{row.cells['files']}, {files}")) or "—"
            section.resolution = (f"- **Resolution:** fixed\n  - Changed: {files or 'none'}.\n"
                                  f"  - Tests: {tests}\n  - Note: {note}")
            print(f"{id_}: fixed")
        elif added:
            row.cells["status"] = "queued"
            row.cells["files"] = esc(union_files(f"{row.cells['files']}, {needs}"))
            print(f"{id_}: queued, with {added} added to the footprint")
        elif RETRY not in row.cells["note"]:
            row.cells["status"] = "queued"
            row.cells["note"] = note_prefix(row) + esc(f"{RETRY} {note}")
            print(f"{id_}: queued for one retry on the session default model. {note}")
        else:
            row.cells["status"] = "blocked"
            resolution = f"- **Resolution:** blocked\n  - Reason: {note}"
            if not re.search(r"(^|— *)not run", tests):
                resolution += f"\n  - Tests: {tests}"
            section.resolution = resolution
            print(f"{id_}: blocked. {note}")
        row.dirty = True
        section.dirty = True

    def set_status(self, id_, status, reason):
        row = self.row_of[id_]
        section = self.sec_of[id_]
        row.cells["status"] = status
        if status in ("skipped", "blocked"):
            section.resolution = (f"- **Resolution:** {status}\n"
                                  f"  - Reason: {flat(reason)}")
        else:
            section.resolution = ""
        row.dirty = True
        section.dirty = True

    def queued_units(self):
        queued = [row for row in self.rows if row.cells["status"] == "queued"]
        parent = {row: row for row in queued}

        def find(row):
            while parent[row] is not row:
                parent[row] = parent[parent[row]]
                row = parent[row]
            return row

        for row in queued:
            for id_ in ids_in(self.group_text(row), row.cells["id"]).split(", "):
                partner = self.row_of.get(id_)
                if partner in parent:
                    parent[find(partner)] = find(row)
        units = {}
        for row in queued:
            units.setdefault(find(row), []).append(row)
        return list(units.values())

    def pick_units(self, free):
        running = [row for row in self.rows if row.cells["status"] == "in-progress"]
        busy = set()
        for row in running:
            if not row_files(row):
                return []
            busy |= row_files(row)
        chosen = []
        for unit in self.queued_units():
            if len(chosen) == free:
                break
            files = set().union(*(row_files(row) for row in unit))
            if any(not row_files(row) for row in unit):
                if not running and not chosen:
                    chosen.append(unit)
                    break
            elif not files & busy:
                chosen.append(unit)
                busy |= files
        return chosen

    def show_unit(self, unit, returns):
        name = "+".join(first_id(row.cells["id"]) for row in unit)
        retry = any(RETRY in row.cells["note"] for row in unit)
        print(f"UNIT {name}")
        print(f"  return: {returns}/{name}.txt")
        print(f"  model: {'session default' if retry else 'mid-size'}")
        for row in unit:
            before, marker, after = row.cells["note"].partition(RETRY)
            print(f"  {row.cells['id']}")
            print(f"    files: {unescape(row.cells['files'])}")
            print(f"    note: {unescape(trim(before)) or '—'}")
            if marker:
                print(f"    first fixer: {unescape(trim(after))}")
            fix = self.validation_line(row, "Fix")
            if row.cells["verdict"] == "confirmed-alt" and fix:
                print(f"    fix: {unescape(trim(fix.split('Fix:', 1)[1]))}")

    def start(self, returns, free):
        if self.triage_line is None:
            die("the report has no triage table. Run load first.")
        queued = sum(1 for row in self.rows if row.cells["status"] == "queued")
        if not queued:
            print("No queued rows.")
            return
        chosen = self.pick_units(free)
        if not chosen:
            print("No queued unit can start until an in-progress fixer returns.")
            print(f"Queued: {queued}")
            return
        for unit in chosen:
            for row in unit:
                id_ = first_id(row.cells["id"])
                if id_ not in self.sec_of:
                    die(f"{id_} has no issue heading, so its resolution block has no place to "
                        f"go. Add a `### [{id_}]` heading for it, or run load to list the rows.")
        for unit in chosen:
            for row in unit:
                self.set_status(first_id(row.cells["id"]), "in-progress", "")
        self.save()
        for unit in chosen:
            self.show_unit(unit, returns)
        print(f"Queued: {queued - sum(len(unit) for unit in chosen)}")

    def set_row(self, id_, status, note, note_mode, reason):
        if self.triage_line is None:
            die("the report has no triage table. Run load first.")
        if id_ not in self.row_of:
            die(f"{id_} has no row in the triage table. Run load to list the rows.")
        row = self.row_of[id_]
        if status:
            if id_ not in self.sec_of:
                die(f"{id_} has no issue heading, so its resolution block has no place to go. "
                    f"Add a `### [{id_}]` heading for it, or run load to list the rows.")
            if status == "in-progress" and row.cells["status"] not in (
                    "queued", "fixed", "in-progress"):
                die(f"{id_} is {row.cells['status']}, so it cannot start. "
                    "Only a row that is queued, fixed, or in-progress can start.")
            self.set_status(id_, status, reason)
        if note_mode == "append":
            if flat(note):
                row.cells["note"] = note_prefix(row) + esc(flat(note))
        elif note_mode == "replace":
            old_note = row.cells["note"]
            kept = RETRY + old_note.partition(RETRY)[2] if RETRY in old_note else ""
            text = esc(flat(note))
            row.cells["note"] = " ".join(part for part in (text, kept) if part) or "—"
        row.dirty = True
        print(f"{row.cells['id']}: {row.cells['status']} | {row.cells['note']}")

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
                    old_validation += f"\n{line}"
                else:
                    old_resolution += f"\n{line}"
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
        return "".join(f"{line}\n" for line in out)

    def save(self):
        data = self.render().encode("utf-8", ERRORS)
        if data == self.raw:
            return
        import shutil
        import tempfile
        folder = os.path.dirname(self.path) or "."
        try:
            fd, tmp = tempfile.mkstemp(prefix=f"{os.path.basename(self.path)}.", dir=folder)
        except OSError:
            die(f"cannot create a temporary file next to '{self.path}'. "
                "Check that its folder is writable.")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            try:
                os.chown(tmp, -1, os.stat(self.path).st_gid)
            except OSError:
                pass
            shutil.copymode(self.path, tmp)
            os.replace(tmp, self.path)
        except OSError as err:
            os.unlink(tmp)
            die(f"cannot replace '{self.path}': {err.strerror}. "
                "Check that its folder is writable.")


def read_stdin():
    return strip_controls(sys.stdin.buffer.read().decode("utf-8", ERRORS)).rstrip("\n")


def return_files(returns):
    try:
        names = os.listdir(returns)
    except OSError:
        return []
    return [f"{returns}/{name}" for name in sorted(names)
            if name.endswith(".txt") and not name.startswith(".")]


def run_load(report, returns, args):
    if args:
        usage()
    try:
        os.makedirs(returns, exist_ok=True)
    except OSError:
        die(f"cannot create '{returns}'. Check that the report's folder is writable.")
    print(f"RETURNS={returns}")
    doc = Report(report)
    doc.load()
    doc.save()


def run_ingest(report, returns, names):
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
        ret = Return(path)
        doc = Report(report)
        doc.ingest(ret)
        if ret.bad:
            print(f"ERROR: kept '{path}'. Run its subagent again, then run ingest again.",
                  file=sys.stderr)
            failed = 3
            continue
        doc.save()
        try:
            os.remove(path)
        except OSError as err:
            die(f"cannot delete '{path}': {err.strerror}. "
                "The report already holds the result, so delete the return file by hand.")
    if not found and not names:
        print(f"No return files in '{returns}'.")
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
            die(f"unknown setting '{arg}'. Use status=, note=, note+=, or reason=.")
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
            die(f"status={status} needs reason=<text> for the resolution block.")
    else:
        die(f"status '{status}' is not queued, in-progress, skipped, or blocked.")
    doc = Report(report)
    doc.set_row(id_, status, note, note_mode, reason)
    doc.save()


def run_start(report, returns, args):
    if len(args) != 1:
        usage()
    if not re.fullmatch(r"[0-9]+", args[0]) or int(args[0]) == 0:
        die(f"'{args[0]}' is not a positive whole number. "
            "Pass the cap on fixers minus the fixers still running.")
    Report(report).start(returns, int(args[0]))


def main(args):
    sys.stdout.reconfigure(encoding="utf-8", errors=ERRORS)
    sys.stderr.reconfigure(encoding="utf-8", errors=ERRORS)
    if len(args) < 2 or not args[0] or not args[1]:
        usage()
    command, report, rest = args[0], args[1], args[2:]
    if not os.path.isfile(report):
        die(f"no report at '{report}'. Pass the path of a deep-review report.")
    returns = f"{report.removesuffix('.md')}.returns"
    if command == "load":
        run_load(report, returns, rest)
    elif command == "ingest":
        run_ingest(report, returns, rest)
    elif command == "set":
        run_set(report, rest)
    elif command == "start":
        run_start(report, returns, rest)
    else:
        usage()


if __name__ == "__main__":
    main(sys.argv[1:])
