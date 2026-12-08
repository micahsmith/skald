#!/usr/bin/env python3
"""Records the validation of the issues in a review directory. The directory holds report.md, which
deep-review wrote. The script reads report.md and never writes it. It alone writes validation.md.
Commands:
  validate <dir>             Check that HEAD contains the Target commit of the report header.
                             Create validation.md, or add an open row to it for each report issue
                             that has none. Create <dir>/returns, and record each return file in
                             it. Print RETURNS=<path>, SPEC=<path>, and PLAN=<path>, then each
                             open row, then Open: <n>. SPEC and PLAN are absolute paths, or none.
  ingest   <dir> [<name>...] Record each return file in <dir>/returns, then delete it. With names,
                             record only those files. A name is a file name without `.txt`, such
                             as `LOG-2`.
  summary  <dir>             Print the count of rows per verdict, then each row that needs a
                             decision. Write nothing.
Each validator writes its return block to `<dir>/returns/<ID>.txt`. A file MUST hold one block per
row in its name and no other block. Exit codes: 0 success, 1 error, 2 usage error, 3 a rejected
return file was kept.
"""

import os
import re
import subprocess
import sys

if sys.version_info < (3, 11):
    major, minor, micro = sys.version_info[:3]
    sys.exit(
        "ERROR: triage.py needs Python 3.11 or later, "
        f"but python3 is {major}.{minor}.{micro}. Install a newer python3."
    )

RETURN_KEYS = (
    "ID", "VERDICT", "JUDGMENT", "RISK", "FOOTPRINT", "GROUP", "REASON", "FIX", "OPTIONS",
    "RECOMMEND", "DEVIATES",
)
VERDICTS = ("open", "confirmed", "confirmed-alt", "rejected", "unclear")
SEVERITIES = ("Blocking", "Major", "Suggestion", "Style")
COLUMNS = ("id", "title", "severity", "verdict", "judgment", "risk", "deviates", "footprint")
HEADER = "| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |"
DIVIDER = "| --- | --- | --- | --- | --- | --- | --- | --- |"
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


def save(path, data, old):
    if data == old:
        return
    import shutil
    import tempfile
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


def check_verdict(ret, block, id_, cites):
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
        else:
            m = re.match(r"\(?([A-Z])(?![A-Za-z])", block["RECOMMEND"])
            if not m or m.group(1) not in option_letters(block["OPTIONS"]):
                ret.reject(f"{id_}: RECOMMEND must start with the letter of one of the OPTIONS.")
    if cites and deviation(block)[0] is None:
        ret.reject(f"{id_}: DEVIATES must be no, or yes — and the document and section that the "
                   "fix contradicts, because the report header names a spec or a plan.")


class Section:
    def __init__(self, ids, title):
        self.ids = ids
        self.title = title
        self.severity = None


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
            m = re.match(r"#+ ", line)
            if m:
                level = m.end() - 1
                if level > 1:
                    in_header = False
                if level <= 3:
                    section = None
                    if level == 3 and line.startswith("### ["):
                        section = self.add_section(i)
            elif in_header:
                h = re.match(r"- \*\*(Target|Spec|Plan):\*\*(.*)", line)
                if h:
                    self.header.setdefault(h.group(1), trim(h.group(2)))
            elif section and section.severity is None:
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


def check_ancestry(sha):
    # Git runs in the current directory, because the review directory may sit in another checkout.
    try:
        result = subprocess.run(["git", "merge-base", "--is-ancestor", sha, "HEAD"],
                                capture_output=True, text=True, errors=ERRORS)
    except OSError as err:
        die(f"cannot run git: {err.strerror}. Install git, then run the command again.")
    if result.returncode != 0:
        said = flat(strip_controls(result.stderr))
        detail = f" Git says: {said}" if said and result.returncode != 1 else ""
        die(f"HEAD does not contain {sha}, the commit under review.{detail} "
            f"Check out a branch that contains {sha}, then run the command again.")


def resolve(folder, key, path):
    if path is None:
        return "none"
    full = os.path.normpath(os.path.join(folder, path))
    if not os.path.isfile(full):
        die(f"the report header names the {key.lower()} `{path}`, but '{full}' is not a file. "
            "Restore the file, then run the command again.")
    return full


class Row:
    def __init__(self, cells):
        self.cells = dict(zip(COLUMNS, cells))

    def text(self):
        return "|" + "".join(f" {self.cells[name]} |" for name in COLUMNS)

    def anchor(self):
        return first_id(self.cells["id"]).lower()


def needs_decision(row):
    cells = row.cells
    if cells["verdict"] == "unclear":
        return True
    if not cells["verdict"].startswith("confirmed"):
        return False
    return cells["judgment"] != "mechanical" or cells["risk"] == "high" or cells["deviates"] == "yes"


def shown_status(row):
    verdict = row.cells["verdict"]
    return verdict if verdict in ("open", "rejected", "unclear") else "validated"


def needs_you(row):
    shown = shown_status(row)
    return shown in ("awaiting-decision", "blocked", "unclear") or (
        shown == "validated" and needs_decision(row))


def sort_key(row):
    severity = row.cells["severity"]
    rank = SEVERITIES.index(severity) if severity in SEVERITIES else len(SEVERITIES)
    prefix, number = first_id(row.cells["id"]).split("-")
    return rank, prefix, int(number)


class Validation:
    def __init__(self, folder, required=False):
        self.path = os.path.join(folder, "validation.md")
        self.raw = None
        self.rows = []
        self.row_of = {}
        self.entries = {}
        if os.path.lexists(self.path):
            self.raw = read_bytes(self.path)
            self.parse(split_lines(self.raw.decode("utf-8", ERRORS)))
        elif required:
            die(f"no validation.md in '{folder}'. Run validate first.")

    def parse(self, lines):
        if not lines or trim(lines[0]) != HEADER:
            die(f"'{self.path}' does not start with the table header. "
                f"Restore the line '{HEADER}', then run the command again.")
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
        if len(cells) != len(COLUMNS):
            die(f"the row at line {i + 1} of '{self.path}' has {len(cells)} cells, "
                f"but the table has {len(COLUMNS)} columns. "
                "Fix the row, then run the command again.")
        row = Row(cells)
        for part in split_ids(row.cells["id"]):
            if not ID_PATTERN.fullmatch(part):
                die(f'the ID cell of the row at line {i + 1} of \'{self.path}\' holds "{part}", '
                    "which is not an ID. Fix the row, then run the command again.")
            self.row_of[part] = row
        self.rows.append(row)

    def extend(self, report):
        for section in report.sections:
            if any(id_ in self.row_of for id_ in section.ids):
                continue
            cells = [", ".join(section.ids), esc(section.title), section.severity, "open"]
            self.add_row(len(self.rows) + 2, cells + ["—"] * 4)

    def render(self):
        out = [HEADER, DIVIDER] + [row.text() for row in self.rows]
        order = [row.anchor() for row in self.rows if row.anchor() in self.entries]
        order += [anchor for anchor in self.entries if anchor not in order]
        for anchor in order:
            out += ["", f'<a id="{anchor}"></a>'] + self.entries[anchor]
        return "".join(f"{line}\n" for line in out).encode("utf-8", ERRORS)

    def save(self):
        save(self.path, self.render(), self.raw)

    def ingest(self, ret, cites):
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
            elif id_ not in self.row_of:
                ret.reject(f"{id_} has no row in validation.md. "
                           "Run validate to add a row for each issue in report.md.")
            elif block.get("VERDICT", ""):
                check_verdict(ret, block, id_, cites)
            else:
                ret.reject(f"{id_}: the block has no VERDICT line.")
        if ret.bad:
            return
        self.check_rows(ret)
        if ret.bad:
            return
        for block, id_ in zip(ret.blocks, ids):
            self.apply(block, id_, cites)

    def check_rows(self, ret):
        name = os.path.basename(ret.path).removesuffix(".txt")
        named = set()
        for part in name.split("+"):
            if part not in self.row_of:
                ret.reject(f"the file name names {part}, which has no row in validation.md.")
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
        heading = " ".join(f"[{part}]" for part in split_ids(row.cells["id"]))
        self.entries[row.anchor()] = [f"### {heading} {unescape(row.cells['title'])}"] + lines
        print(f"{id_}: {verdict}{detail}")


def return_files(returns):
    try:
        names = os.listdir(returns)
    except OSError:
        return []
    return [f"{returns}/{name}" for name in sorted(names)
            if name.endswith(".txt") and not name.startswith(".")]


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
        ret = Return(path)
        doc = Validation(folder, required=True)
        doc.ingest(ret, cites)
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
                "validation.md already holds the result, so delete the return file by hand.")
    if not found and not names and not quiet:
        print(f"No return files in '{returns}'.")
    return failed


def run_validate(folder, args):
    if args:
        usage()
    report = Report(folder)
    check_ancestry(report.target())
    spec = resolve(folder, "Spec", report.document("Spec"))
    plan = resolve(folder, "Plan", report.document("Plan"))
    doc = Validation(folder)
    doc.extend(report)
    returns = os.path.join(folder, "returns")
    try:
        os.makedirs(returns, exist_ok=True)
    except OSError:
        die(f"cannot create '{returns}'. Check that the review directory is writable.")
    doc.save()
    print(f"RETURNS={returns}")
    print(f"SPEC={spec}")
    print(f"PLAN={plan}")
    code = ingest_files(folder, [], report.cites(), quiet=True)
    open_rows = [row for row in Validation(folder).rows if row.cells["verdict"] == "open"]
    for row in open_rows:
        print(row.text())
    print(f"Open: {len(open_rows)}")
    sys.exit(code)


def run_ingest(folder, names):
    sys.exit(ingest_files(folder, names, Report(folder).cites()))


def run_summary(folder, args):
    if args:
        usage()
    rows = Validation(folder, required=True).rows
    counts = {verdict: 0 for verdict in VERDICTS}
    for row in rows:
        if row.cells["verdict"] in counts:
            counts[row.cells["verdict"]] += 1
    print("Verdicts: " + ", ".join(f"{counts[verdict]} {verdict}" for verdict in VERDICTS))
    needs = sorted((row for row in rows if needs_you(row)), key=sort_key)
    if not needs:
        print("Needs you: none")
        return
    print("Needs you:")
    for row in needs:
        cells = row.cells
        print(f"{cells['id']} | {cells['severity']} | {shown_status(row)} | {cells['title']}")


COMMANDS = {"validate": run_validate, "ingest": run_ingest, "summary": run_summary}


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
