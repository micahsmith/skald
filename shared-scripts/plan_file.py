"""Reads plan files in the format that write-plan writes."""

import os
import re
import sys

FENCE = re.compile(r"^\s*(```|~~~)")
TITLE = re.compile(r"^# Plan: .*\S")
HEADING = re.compile(r"^#{1,6}(\s|$)")
TIER_HEADING = re.compile(r"^## Tier (\d+): .+$")
ENTRY_HEADING = re.compile(r"^#### ([UFT])(\d+)\. .+$")
TABLE_HEAD = re.compile(r"^\|\s*Tier\s*\|\s*Units\s*\|\s*$")
TABLE_SEPARATOR = re.compile(r"^\|[\s|:]*-[\s|:-]*$")
WHOLE_NUMBER = re.compile(r"^[0-9]+$")
LINK = re.compile(r"^\[[^\]]*\]\(([^()\s]+)\)$")
LINK_TARGET = re.compile(r"\[[^\]]*\]\(([^()\s]+)\)")
TIER_FILE = re.compile(r"^plan-\d{4}-\d{2}-\d{2}-t(\d+)\.md$")
CRITERION = re.compile(r"^- \*\*(AC-\d+)\.\*\*")
CRITERIA_HEADING = re.compile(r"^## (?:[\d.]+\s+)?Acceptance Criteria\s*$")
UNIT_ID = re.compile(r"\bU\d+\b")
FIXTURE_ID = re.compile(r"\bF\d+\b")
CRITERION_ID = re.compile(r"\bAC-\d+\b")
HEADER_LABELS = (("Goal", "**Goal.**"), ("Spec", "**Spec.**"), ("Start branch", "**Start branch:**"))
FIELD_NAMES = {
    "U": ("Depends on", "What to build", "Interfaces"),
    "F": ("Sets up", "Inputs", "Returns"),
    "T": ("Cites", "Kind", "Setup", "Action", "Expected"),
}
FIELD_LINES = {
    kind: re.compile(r"^- \*\*(%s)\.\*\*(.*)$" % "|".join(re.escape(name) for name in names))
    for kind, names in FIELD_NAMES.items()
}


class Source:
    """A file that the check reads. Its rank orders the problem lines by file, and its lines hold
    None in place of each fenced line."""

    def __init__(self, name, rank, text):
        self.name = name
        self.rank = rank
        self.lines = unfenced(text)


class Problems:
    def __init__(self):
        self.found = []

    def add(self, source, line, message, ident=None):
        prefix = "%s:%d: " % (source.name, line)
        if ident:
            prefix += ident + ": "
        self.found.append((source.rank, line, prefix + message))

    def lines(self):
        return [text for _, _, text in sorted(self.found, key=lambda found: found[:2])]


class TableRow:
    def __init__(self, line, tier, units):
        self.line = line
        self.tier = tier
        self.units = units


class Subsection:
    def __init__(self, name, line):
        self.name = name
        self.line = line
        self.lines = []


class Field:
    def __init__(self, line, value):
        self.line = line
        self.value = value


class Entry:
    def __init__(self, kind, ident, line, tier, source):
        self.kind = kind
        self.ident = ident
        self.line = line
        self.tier = tier
        self.source = source
        self.fields = {}
        self.open_field = None

    def add_body_line(self, number, line):
        """Reads one line of the entry's body. The first line of a field name wins, and indented
        lines continue the field above them until a blank line."""
        match = FIELD_LINES[self.kind].match(line)
        if match:
            self.open_field = Field(number, match.group(2))
            self.fields.setdefault(match.group(1), self.open_field)
        elif self.open_field and line[:1].isspace() and line.strip():
            self.open_field.value += " " + line.strip()
        else:
            self.open_field = None

    def field(self, name):
        """Returns the field, or None when it is missing or empty."""
        found = self.fields.get(name)
        return found if found and found.value.strip() else None


class Tier:
    def __init__(self, position, number, line, source):
        self.position = position
        self.number = number
        self.line = line
        self.source = source
        self.subsections = []
        self.entries = []

    @property
    def ident(self):
        return "Tier %d" % self.position


def fail(message):
    sys.stderr.write("ERROR: %s\n" % message)
    sys.exit(2)


def read_plan(path):
    if os.path.isdir(path):
        fail("%s is a folder, not a plan file. Pass the path of a plan file." % path)
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except UnicodeDecodeError:
        fail("cannot read the plan %s, because it is not UTF-8 text. Save it as UTF-8." % path)
    except OSError as err:
        fail("cannot read the plan %s: %s. Pass the path of a plan file that exists."
             % (path, err.strerror or err))


def ids_in(pattern, field):
    """Returns the IDs that the field names, each once, in order. A missing field names none."""
    return list(dict.fromkeys(pattern.findall(field.value))) if field else []


def unfenced(text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    fenced = False
    result = []
    for line in lines:
        if FENCE.match(line):
            fenced = not fenced
            result.append(None)
        else:
            result.append(None if fenced else line)
    return result


def numbered(source, start=0, end=None):
    """Yields (line number, line) for each unfenced line from index start up to index end."""
    stop = len(source.lines) if end is None else end
    for index in range(start, stop):
        line = source.lines[index]
        if line is not None:
            yield index + 1, line


def is_section_end(line):
    return line.startswith("## ") or line.startswith("# ")


def clean(value):
    value = value.strip().strip("`").strip()
    if value.endswith("."):
        value = value[:-1]
    return value.strip().strip("`").strip()


def header_end(plan):
    for number, line in numbered(plan):
        if line.startswith("## "):
            return number - 1
    return len(plan.lines)


def read_header(plan, end):
    """Maps each header label found before index end to the line number and the raw value of its
    first line."""
    found = {}
    for number, line in numbered(plan, 0, end):
        for label, marker in HEADER_LABELS:
            if label not in found and line.startswith(marker):
                found[label] = (number, line[len(marker):])
    return found


def read_table(plan, end, problems):
    head = None
    for number, line in numbered(plan, 0, end):
        if TABLE_HEAD.match(line):
            head = number
            break
    if head is None:
        problems.add(plan, 1, 'the header has no tier table, which starts with "| Tier | Units |"')
        return None, []
    rows = []
    index = head
    if index < end and plan.lines[index] is not None and TABLE_SEPARATOR.match(plan.lines[index]):
        index += 1
    while index < end and plan.lines[index] is not None and plan.lines[index].startswith("|"):
        cells = plan.lines[index].strip().strip("|").split("|")
        first = cells[0].strip()
        if WHOLE_NUMBER.match(first):
            units = UNIT_ID.findall(cells[1]) if len(cells) > 1 else []
            rows.append(TableRow(index + 1, int(first), units))
        else:
            problems.add(plan, index + 1,
                         'the tier table row starts with "%s", which is not a whole number' % first)
        index += 1
    return head, rows


def read_tiers(source, tiers):
    """Appends each tier section of source to tiers. Positions continue from the tiers given."""
    tier = None
    subsection = None
    entry = None
    for number, line in numbered(source):
        if HEADING.match(line):
            entry = None
        if is_section_end(line):
            match = TIER_HEADING.match(line)
            tier = Tier(len(tiers) + 1, int(match.group(1)), number, source) if match else None
            if tier:
                tiers.append(tier)
            subsection = None
            continue
        if tier is None:
            continue
        if line.startswith("### "):
            subsection = Subsection(line[4:].strip(), number)
            tier.subsections.append(subsection)
            continue
        if subsection:
            subsection.lines.append(line)
        match = ENTRY_HEADING.match(line)
        if match:
            entry = Entry(match.group(1), match.group(1) + match.group(2), number, tier.position,
                          source)
            tier.entries.append(entry)
        elif entry:
            entry.add_body_line(number, line)


def linked_name(plan, target):
    return os.path.normpath(os.path.join(os.path.dirname(plan.name), target))


def read_linked(name, rank):
    """Returns the Source of a file that a link names, or None and the reason it cannot be read."""
    try:
        with open(name, encoding="utf-8") as handle:
            return Source(name, rank, handle.read()), None
    except UnicodeDecodeError:
        return None, "it is not UTF-8 text"
    except OSError as err:
        return None, err.strerror or str(err)


def criteria_section(plan):
    """Returns the line of the plan's Acceptance Criteria heading and the index where the section
    ends, or (None, None) when the plan has no such section."""
    for number, line in numbered(plan):
        if CRITERIA_HEADING.match(line):
            for later, text in numbered(plan, number):
                if is_section_end(text):
                    return number, later - 1
            return number, len(plan.lines)
    return None, None


def read_criteria(source, start=0, end=None):
    """Maps each criterion ID from index start up to index end to the line of its first
    definition."""
    criteria = {}
    for number, line in numbered(source, start, end):
        match = CRITERION.match(line)
        if match:
            criteria.setdefault(match.group(1), number)
    return criteria


def read_spec(plan, spec, rank, problems):
    """Returns the Source of the spec that the Spec value links, or None after a problem says why it
    cannot be read."""
    line, value = spec
    name = linked_name(plan, LINK.match(value).group(1))
    source, reason = read_linked(name, rank)
    if source is None:
        problems.add(plan, line, "cannot read the spec %s: %s. Link the spec by its path from the "
                     "plan's folder" % (name, reason))
    return source


def read_tier_files(plan, problems):
    """Returns (Source, number in the file name) for each tier file that the plan links, in link
    order, each once. The Source is None for a file that cannot be read, after a problem says
    why."""
    files = []
    seen = set()
    for number, line in numbered(plan):
        for target in LINK_TARGET.findall(line):
            match = TIER_FILE.match(os.path.basename(target))
            name = linked_name(plan, target)
            if not match or name in seen:
                continue
            seen.add(name)
            source, reason = read_linked(name, len(files) + 1)
            if source is None:
                problems.add(plan, number, "cannot read the tier file %s: %s. Link each tier file "
                             "by its path from the index's folder" % (name, reason))
            files.append((source, int(match.group(1))))
    return files
