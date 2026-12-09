#!/usr/bin/env python3
"""Checks the structure of a plan that write-plan wrote.

Usage: check-plan.py <plan>

Prints one line per problem on stdout, as <file>:<line>: <message>. A message about a unit,
fixture, test, criterion, or tier starts with its ID and a colon. Exit codes: 0 no problem, 1 at
least one problem, 2 the script cannot run, with the cause on stderr.
"""

import sys

if sys.version_info < (3, 11):
    sys.stderr.write(
        "ERROR: check-plan.py needs Python 3.11 or later, but python3 is %d.%d.%d. "
        "Install a newer python3.\n" % tuple(sys.version_info[:3])
    )
    sys.exit(2)

import os
import re

USAGE = "Usage: check-plan.py <plan>"
FENCE = re.compile(r"^\s*(```|~~~)")
TITLE = re.compile(r"^# Plan: .*\S")
TIER_HEADING = re.compile(r"^## Tier (\d+): .+$")
ENTRY_HEADING = re.compile(r"^#### ([UFT])(\d+)\. .+$")
TABLE_HEAD = re.compile(r"^\|\s*Tier\s*\|\s*Units\s*\|\s*$")
TABLE_SEPARATOR = re.compile(r"^\|[\s|:]*-[\s|:-]*$")
WHOLE_NUMBER = re.compile(r"^[0-9]+$")
LINK = re.compile(r"^\[[^\]]*\]\([^()\s]+\)$")
UNIT_ID = re.compile(r"\bU\d+\b")
HEADER_LABELS = (("Goal", "**Goal.**"), ("Spec", "**Spec.**"), ("Start branch", "**Start branch:**"))
SUBSECTIONS = ("Units", "Fixtures", "Tests")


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


class Entry:
    def __init__(self, kind, ident, line):
        self.kind = kind
        self.ident = ident
        self.line = line


class Tier:
    def __init__(self, position, number, line):
        self.position = position
        self.number = number
        self.line = line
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


def check_header(plan, problems):
    """Checks the title and the header lines. Returns the line of the tier table's first line and
    the table's rows. The line is None when the header has no tier table."""
    if not plan.lines or plan.lines[0] is None or not TITLE.match(plan.lines[0]):
        problems.add(plan, 1, 'line 1 must be the title "# Plan: <feature>"')
    end = header_end(plan)
    found = {}
    for number, line in numbered(plan, 0, end):
        for label, marker in HEADER_LABELS:
            if label not in found and line.startswith(marker):
                found[label] = (number, line[len(marker):])
    for label, marker in HEADER_LABELS:
        if label not in found:
            problems.add(plan, 1, "the header has no %s line, which starts with %s" % (label, marker))
    if "Goal" in found and not found["Goal"][1].strip():
        problems.add(plan, found["Goal"][0], "the Goal is empty. Write one sentence after **Goal.**")
    if "Spec" in found:
        value = clean(found["Spec"][1])
        if value != "None" and not LINK.match(value):
            problems.add(plan, found["Spec"][0],
                         "the Spec value must be None or one link, [<text>](<path of the spec>)")
    return read_table(plan, end, problems)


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
    for number, line in numbered(source):
        if is_section_end(line):
            match = TIER_HEADING.match(line)
            tier = Tier(len(tiers) + 1, int(match.group(1)), number) if match else None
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
            tier.entries.append(Entry(match.group(1), match.group(1) + match.group(2), number))


def check_table(plan, head, rows, tiers, problems):
    unit_tiers = {}
    for tier in tiers:
        for entry in tier.entries:
            if entry.kind == "U" and entry.ident not in unit_tiers:
                unit_tiers[entry.ident] = tier.position
    listed = set()
    for row in rows:
        for unit in row.units:
            listed.add(unit)
            if unit not in unit_tiers:
                problems.add(plan, row.line, "the tier table lists a unit that no entry defines",
                             unit)
            elif unit_tiers[unit] != row.tier:
                problems.add(plan, row.line, "the tier table lists tier %d, but the unit sits in "
                             "tier %d" % (row.tier, unit_tiers[unit]), unit)
        if not 1 <= row.tier <= len(tiers):
            problems.add(plan, row.line, "the tier table lists tier %d, but the plan has no tier "
                         "section %d" % (row.tier, row.tier), "Tier %d" % row.tier)
    for unit, position in unit_tiers.items():
        if unit not in listed:
            problems.add(plan, head, "the unit sits in tier %d, but no tier table row lists it"
                         % position, unit)


def check_tier(source, tier, problems):
    if tier.number != tier.position:
        problems.add(source, tier.line, "the heading numbers this tier %d, but it is tier %d in "
                     "order" % (tier.number, tier.position), tier.ident)
    names = [subsection.name for subsection in tier.subsections]
    for name in SUBSECTIONS:
        if name not in names:
            problems.add(source, tier.line, "the tier has no ### %s subsection" % name, tier.ident)
    known = [name for name in names if name in SUBSECTIONS]
    if len(known) != len(set(known)) or known != sorted(known, key=SUBSECTIONS.index):
        problems.add(source, tier.line, "the tier must hold each subsection once, in the order "
                     "Units, Fixtures, Tests", tier.ident)
    kinds = {entry.kind for entry in tier.entries}
    if "U" not in kinds:
        problems.add(source, tier.line, "the tier holds no unit", tier.ident)
    if "T" not in kinds:
        problems.add(source, tier.line, "the tier holds no test", tier.ident)
    for subsection in tier.subsections:
        if subsection.name not in SUBSECTIONS:
            problems.add(source, subsection.line, "the tier holds the extra subsection ### %s. A "
                         "tier holds only Units, Fixtures, and Tests" % subsection.name, tier.ident)
        elif subsection.name == "Fixtures" and not any(
            line.startswith("#### ") or line.strip() == "None." for line in subsection.lines
        ):
            problems.add(source, subsection.line, "the Fixtures subsection is empty. Write the line "
                         "None. when the tier defines no fixture", tier.ident)


def check(plan):
    problems = Problems()
    head, rows = check_header(plan, problems)
    tiers = []
    read_tiers(plan, tiers)
    if head is not None:
        check_table(plan, head, rows, tiers, problems)
    for tier in tiers:
        check_tier(plan, tier, problems)
    return problems.lines()


def main(argv):
    if len(argv) != 1:
        fail("check-plan.py takes one argument, the plan file, but got %d. %s" % (len(argv), USAGE))
    lines = check(Source(argv[0], 0, read_plan(argv[0])))
    for line in lines:
        print(line)
    return 1 if lines else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
