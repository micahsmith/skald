#!/usr/bin/env python3
"""Checks the structure of a plan that write-plan wrote.

Usage: check-plan.py <plan>

For a split plan, <plan> is the index, which links each tier file.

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
SUBSECTIONS = ("Units", "Fixtures", "Tests")
KINDS = ("automated", "agent", "human")
NOUNS = {"U": "unit", "F": "fixture", "T": "test"}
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


def check_header(plan, problems):
    """Checks the title and the header lines. Returns the line of the tier table's first line, the
    table's rows, and the Spec. The line is None when the header has no tier table. The Spec is
    (line, value), with the value cleaned, or None when the Spec line is missing or malformed."""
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
    spec = None
    if "Spec" in found:
        value = clean(found["Spec"][1])
        if value == "None" or LINK.match(value):
            spec = (found["Spec"][0], value)
        else:
            problems.add(plan, found["Spec"][0],
                         "the Spec value must be None or one link, [<text>](<path of the spec>)")
    head, rows = read_table(plan, end, problems)
    return head, rows, spec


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


def check_tier(tier, problems):
    source = tier.source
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


def check_entries(tiers, problems):
    entries = [entry for tier in tiers for entry in tier.entries]
    first = {}
    for entry in entries:
        first.setdefault(entry.ident, entry)
    first_use = {}
    for entry in entries:
        if entry.kind == "T":
            for fixture in ids_in(FIXTURE_ID, entry.field("Setup")):
                first_use[fixture] = min(first_use.get(fixture, entry.tier), entry.tier)
    for entry in entries:
        if first[entry.ident] is not entry:
            problems.add(entry.source, entry.line, "the ID is already defined in tier %d. Give "
                         "this entry an unused ID" % first[entry.ident].tier, entry.ident)
        for name in FIELD_NAMES[entry.kind]:
            if not entry.field(name):
                problems.add(entry.source, entry.line, "the %s has no %s field, or the field is "
                             "empty" % (NOUNS[entry.kind], name), entry.ident)
        if entry.kind == "U":
            check_unit(entry, first, problems)
        elif entry.kind == "T":
            check_test(entry, first, problems)
        else:
            check_fixture(entry, first_use, problems)


def check_unit(unit, first, problems):
    source = unit.source
    depends = unit.field("Depends on")
    for ident in ids_in(UNIT_ID, depends):
        if ident not in first:
            problems.add(source, depends.line, "the unit depends on %s, which no entry defines"
                         % ident, unit.ident)
        elif first[ident].tier >= unit.tier:
            problems.add(source, depends.line, "the unit depends on %s, which sits in tier %d. Its "
                         "dependencies must sit in tiers before tier %d"
                         % (ident, first[ident].tier, unit.tier), unit.ident)


def check_test(test, first, problems):
    source = test.source
    kind = test.field("Kind")
    value = clean(kind.value) if kind else None
    if kind and value not in KINDS:
        problems.add(source, kind.line, 'Kind "%s" is not one of automated, agent, human' % value,
                     test.ident)
    cites = test.field("Cites")
    units = ids_in(UNIT_ID, cites)
    if cites and not units and not CRITERION_ID.search(cites.value):
        problems.add(source, cites.line, "the Cites field names no criterion, such as AC-1, and no "
                     "unit, such as U1", test.ident)
    for ident in units:
        if ident not in first:
            problems.add(source, cites.line, "the test cites %s, which no entry defines" % ident,
                         test.ident)
    cited = [first[ident] for ident in units if ident in first]
    if cited:
        latest = max(cited, key=lambda unit: unit.tier)
        if latest.tier != test.tier:
            problems.add(source, test.line, "the test sits in tier %d, but it belongs in tier %d, "
                         "the tier of %s, the latest unit it cites"
                         % (test.tier, latest.tier, latest.ident), test.ident)
    setup = test.field("Setup")
    for ident in ids_in(FIXTURE_ID, setup):
        if ident not in first:
            problems.add(source, setup.line, "the Setup names %s, which no entry defines" % ident,
                         test.ident)
        elif first[ident].tier > test.tier:
            problems.add(source, setup.line, "the Setup names %s, which tier %d defines, but the "
                         "test sits in tier %d. Define a fixture in the first tier whose tests use "
                         "it" % (ident, first[ident].tier, test.tier), test.ident)


def check_fixture(fixture, first_use, problems):
    source = fixture.source
    use = first_use.get(fixture.ident)
    if use is None:
        problems.add(source, fixture.line, "no test's Setup names the fixture. Name it in a Setup, "
                     "or delete it", fixture.ident)
    elif fixture.tier < use:
        problems.add(source, fixture.line, "the fixture is defined in tier %d, but its first use "
                     "is in tier %d. Define it in tier %d" % (fixture.tier, use, use),
                     fixture.ident)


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


def criteria_source(plan, spec, rank, problems):
    """Returns the Source that holds the criteria, and the criteria. The criteria are empty when
    the source cannot be read or holds no criterion, and a problem says why."""
    line, value = spec
    heading, end = criteria_section(plan)
    if value == "None":
        if heading is None:
            problems.add(plan, line, "the Spec is None, so the plan needs an ## Acceptance Criteria "
                         "section after the header, with its own criteria")
            return None, {}
        criteria = read_criteria(plan, heading, end)
        if not criteria:
            problems.add(plan, heading, "the Acceptance Criteria section holds no criterion. Give "
                         "each criterion a label, in the shape - **AC-1.** <statement>")
        return plan, criteria
    if heading is not None:
        problems.add(plan, heading, "the plan links a spec, so it must not hold an Acceptance "
                     "Criteria section. Coverage uses the criteria of the spec")
    source = read_spec(plan, spec, rank, problems)
    if source is None:
        return None, {}
    criteria = read_criteria(source)
    if not criteria:
        problems.add(source, 1, "the spec holds no criterion. Give each criterion a label, in the "
                     "shape - **AC-1.** <statement>")
    return source, criteria


def check_criteria(plan, spec, rank, tiers, problems):
    source, criteria = criteria_source(plan, spec, rank, problems)
    if not criteria:
        return
    where = "the plan's Acceptance Criteria section" if source is plan else "the spec"
    cited = set()
    for tier in tiers:
        for test in tier.entries:
            if test.kind != "T":
                continue
            cites = test.field("Cites")
            for ident in ids_in(CRITERION_ID, cites):
                cited.add(ident)
                if ident not in criteria:
                    problems.add(test.source, cites.line, "the test cites %s, which %s does "
                                 "not define" % (ident, where), test.ident)
    for ident, line in criteria.items():
        if ident not in cited:
            problems.add(source, line, "no test cites the criterion. Cite it in a test's Cites "
                         "field", ident)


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


def read_tier_file(source, file_number, tiers, problems):
    """Appends the tier sections of a tier file to tiers, and checks that the file holds one tier,
    whose position matches the number in the file name."""
    start = len(tiers)
    read_tiers(source, tiers)
    held = tiers[start:]
    if len(held) != 1:
        problems.add(source, 1, "the tier file holds %d tier sections, but a tier file holds "
                     "exactly one" % len(held))
    elif held[0].position != file_number:
        problems.add(source, held[0].line, "the file name numbers this tier %d, but it is tier "
                     "%d in order. Name the file after its tier" % (file_number, held[0].position),
                     held[0].ident)


def check(plan):
    problems = Problems()
    head, rows, spec = check_header(plan, problems)
    tier_files = read_tier_files(plan, problems)
    spec_rank = len(tier_files) + 1
    # Every other check spans all tiers, so a missing tier would make them report false problems.
    if any(source is None for source, _ in tier_files):
        if spec and spec[1] != "None":
            read_spec(plan, spec, spec_rank, problems)
        return problems.lines()
    tiers = []
    if tier_files:
        for number, line in numbered(plan):
            if TIER_HEADING.match(line):
                problems.add(plan, number, "the index of a split plan holds a tier section. "
                             "Move it into a tier file of its own")
        for source, file_number in tier_files:
            read_tier_file(source, file_number, tiers, problems)
    else:
        read_tiers(plan, tiers)
    if head is not None:
        check_table(plan, head, rows, tiers, problems)
    for tier in tiers:
        check_tier(tier, problems)
    check_entries(tiers, problems)
    if spec:
        check_criteria(plan, spec, spec_rank, tiers, problems)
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
