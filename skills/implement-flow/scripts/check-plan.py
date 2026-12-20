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
        f"ERROR: check-plan.py needs Python 3.11 or later, but python3 is "
        f"{sys.version_info[0]}.{sys.version_info[1]}.{sys.version_info[2]}. "
        "Install a newer python3.\n"
    )
    sys.exit(2)

sys.dont_write_bytecode = True

from plan_file import (
    CRITERION_ID,
    FIELD_NAMES,
    FIXTURE_ID,
    HEADER_LABELS,
    LINK,
    TIER_HEADING,
    TITLE,
    UNIT_ID,
    Problems,
    Source,
    clean,
    criteria_section,
    fail,
    header_end,
    ids_in,
    numbered,
    read_criteria,
    read_header,
    read_plan,
    read_spec,
    read_table,
    read_tier_files,
    read_tiers,
)

USAGE = "Usage: check-plan.py <plan>"
SUBSECTIONS = ("Units", "Fixtures", "Tests")
KINDS = ("automated", "agent", "human")
NOUNS = {"U": "unit", "F": "fixture", "T": "test"}


def check_header(plan, problems):
    """Checks the title and the header lines. Returns the line of the tier table's first line, the
    table's rows, and the Spec. The line is None when the header has no tier table. The Spec is
    (line, value), with the value cleaned, or None when the Spec line is missing or malformed."""
    if not plan.lines or plan.lines[0] is None or not TITLE.match(plan.lines[0]):
        problems.add(plan, 1, 'line 1 must be the title "# Plan: <feature>"')
    end = header_end(plan)
    found = read_header(plan, end)
    for label, marker in HEADER_LABELS:
        if label not in found:
            problems.add(plan, 1, f"the header has no {label} line, which starts with {marker}")
    if "Goal" in found and not found["Goal"][1].strip():
        problems.add(plan, found["Goal"][0], "the Goal is empty. Write one sentence after "
                                             "**Goal.**")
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
                problems.add(plan, row.line, f"the tier table lists tier {row.tier}, but the unit "
                                             "sits in "
                             f"tier {unit_tiers[unit]}", unit)
        if not 1 <= row.tier <= len(tiers):
            problems.add(plan, row.line, f"the tier table lists tier {row.tier}, but the plan has "
                                         "no tier "
                         f"section {row.tier}", f"Tier {row.tier}")
    for unit, position in unit_tiers.items():
        if unit not in listed:
            problems.add(plan, head, f"the unit sits in tier {position}, but no tier table row "
                                     "lists it", unit)


def check_tier(tier, problems):
    source = tier.source
    if tier.number != tier.position:
        problems.add(source, tier.line, f"the heading numbers this tier {tier.number}, but it is "
                                        f"tier {tier.position} in "
                     f"order", tier.ident)
    names = [subsection.name for subsection in tier.subsections]
    for name in SUBSECTIONS:
        if name not in names:
            problems.add(source, tier.line, f"the tier has no ### {name} subsection", tier.ident)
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
            problems.add(source, subsection.line, "the tier holds the extra subsection ### "
                                                  f"{subsection.name}. A "
                         f"tier holds only Units, Fixtures, and Tests", tier.ident)
        elif subsection.name == "Fixtures" and not any(
            line.startswith("#### ") or line.strip() == "None." for line in subsection.lines
        ):
            problems.add(source, subsection.line, "the Fixtures subsection is empty. Write the "
                                                  "line "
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
            problems.add(entry.source, entry.line, "the ID is already defined in tier "
                                                   f"{first[entry.ident].tier}. Give "
                         f"this entry an unused ID", entry.ident)
        for name in FIELD_NAMES[entry.kind]:
            if not entry.field(name):
                problems.add(entry.source, entry.line, f"the {NOUNS[entry.kind]} has no {name} "
                                                       "field, or the field is "
                             f"empty", entry.ident)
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
            problems.add(source, depends.line, f"the unit depends on {ident}, which no entry "
                                               "defines", unit.ident)
        elif first[ident].tier >= unit.tier:
            problems.add(source, depends.line, f"the unit depends on {ident}, which sits in tier "
                                               f"{first[ident].tier}. Its "
                         f"dependencies must sit in tiers before tier {unit.tier}", unit.ident)


def check_test(test, first, problems):
    source = test.source
    kind = test.field("Kind")
    value = clean(kind.value) if kind else None
    if kind and value not in KINDS:
        problems.add(source, kind.line, f'Kind "{value}" is not one of automated, agent, human',
                     test.ident)
    cites = test.field("Cites")
    units = ids_in(UNIT_ID, cites)
    if cites and not units and not CRITERION_ID.search(cites.value):
        problems.add(source, cites.line, "the Cites field names no criterion, such as AC-1, and no "
                     "unit, such as U1", test.ident)
    for ident in units:
        if ident not in first:
            problems.add(source, cites.line, f"the test cites {ident}, which no entry defines",
                         test.ident)
    cited = [first[ident] for ident in units if ident in first]
    if cited:
        latest = max(cited, key=lambda unit: unit.tier)
        if latest.tier != test.tier:
            problems.add(source, test.line, f"the test sits in tier {test.tier}, but it belongs in "
                                            f"tier {latest.tier}, "
                         f"the tier of {latest.ident}, the latest unit it cites", test.ident)
    setup = test.field("Setup")
    for ident in ids_in(FIXTURE_ID, setup):
        if ident not in first:
            problems.add(source, setup.line, f"the Setup names {ident}, which no entry defines",
                         test.ident)
        elif first[ident].tier > test.tier:
            problems.add(source, setup.line, f"the Setup names {ident}, which tier "
                                             f"{first[ident].tier} defines, but the "
                         f"test sits in tier {test.tier}. Define a fixture in the first tier whose "
                         "tests use it", test.ident)


def check_fixture(fixture, first_use, problems):
    source = fixture.source
    use = first_use.get(fixture.ident)
    if use is None:
        problems.add(source, fixture.line, "no test's Setup names the fixture. Name it in a Setup, "
                     "or delete it", fixture.ident)
    elif fixture.tier < use:
        problems.add(source, fixture.line, f"the fixture is defined in tier {fixture.tier}, but "
                                           "its first use "
                     f"is in tier {use}. Define it in tier {use}",
                     fixture.ident)


def criteria_source(plan, spec, rank, problems):
    """Returns the Source that holds the criteria, and the criteria. The criteria are empty when
    the source cannot be read or holds no criterion, and a problem says why."""
    line, value = spec
    heading, end = criteria_section(plan)
    if value == "None":
        if heading is None:
            problems.add(plan, line, "the Spec is None, so the plan needs an ## Acceptance "
                                     "Criteria "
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
                    problems.add(test.source, cites.line, f"the test cites {ident}, which {where} "
                                                          "does "
                                 f"not define", test.ident)
    for ident, line in criteria.items():
        if ident not in cited:
            problems.add(source, line, "no test cites the criterion. Cite it in a test's Cites "
                         "field", ident)


def read_tier_file(source, file_number, tiers, problems):
    """Appends the tier sections of a tier file to tiers, and checks that the file holds one tier,
    whose position matches the number in the file name."""
    start = len(tiers)
    read_tiers(source, tiers)
    held = tiers[start:]
    if len(held) != 1:
        problems.add(source, 1, f"the tier file holds {len(held)} tier sections, but a tier file "
                                "holds "
                     f"exactly one")
    elif held[0].position != file_number:
        problems.add(source, held[0].line, f"the file name numbers this tier {file_number}, but it "
                                           "is tier "
                     f"{held[0].position} in order. Name the file after its tier",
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
        fail(f"check-plan.py takes one argument, the plan file, but got {len(argv)}. {USAGE}")
    lines = check(Source(argv[0], 0, read_plan(argv[0])))
    for line in lines:
        print(line)
    return 1 if lines else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
