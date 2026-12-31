//! Checks the structure of a plan that the write-plan skill wrote.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use crate::output::{Exit, Output};
use crate::plan::{
    Entry, HEADER_LABELS, Kind, Problems, Source, TableRow, Tier, TierFile, clean,
    criteria_section, criterion_id, fixture_id, header_end, link_target, read_criteria,
    read_header, read_plan, read_spec, read_table, read_tier_files, read_tiers, tier_heading,
    unit_id,
};
use crate::text::re;

/// How usage texts and messages name this command.
pub const NAME: &str = "skald check-plan";
const SUBSECTIONS: [&str; 3] = ["Units", "Fixtures", "Tests"];
const KINDS: [&str; 3] = ["automated", "agent", "human"];

/// The Spec value of the header, cleaned.
struct Spec {
    line: usize,
    value: String,
}

struct Header {
    /// The line of the tier table's head.
    table: Option<usize>,
    rows: Vec<TableRow>,
    /// `None` when the Spec line is missing or malformed.
    spec: Option<Spec>,
}

fn check_header(plan: &Source, problems: &mut Problems) -> Header {
    if !plan
        .line(0)
        .is_some_and(|line| re!(r"^# Plan: .*\S").is_match(line))
    {
        problems.add(plan, 1, "line 1 must be the title \"# Plan: <feature>\"");
    }
    let end = header_end(plan);
    let found = read_header(plan, end);
    for (label, marker) in HEADER_LABELS {
        if !found.contains_key(label) {
            let message = format!("the header has no {label} line, which starts with {marker}");
            problems.add(plan, 1, message);
        }
    }
    if let Some((line, value)) = found.get("Goal")
        && value.trim().is_empty()
    {
        let message = "the Goal is empty. Write one sentence after **Goal.**";
        problems.add(plan, *line, message);
    }
    let mut spec = None;
    if let Some((line, value)) = found.get("Spec") {
        let value = clean(value);
        if value == "None" || link_target(&value).is_some() {
            spec = Some(Spec { line: *line, value });
        } else {
            problems.add(
                plan,
                *line,
                "the Spec value must be None or one link, [<text>](<path of the spec>)",
            );
        }
    }
    let (table, rows) = read_table(plan, end, problems);
    Header { table, rows, spec }
}

fn check_table(
    plan: &Source,
    head: usize,
    rows: &[TableRow],
    tiers: &[Tier],
    problems: &mut Problems,
) {
    let mut unit_tiers: Vec<(&str, usize)> = Vec::new();
    let mut tier_of: HashMap<&str, usize> = HashMap::new();
    for entry in tiers.iter().flat_map(|tier| &tier.entries) {
        if entry.kind == Kind::Unit && !tier_of.contains_key(entry.ident.as_str()) {
            tier_of.insert(&entry.ident, entry.tier);
            unit_tiers.push((&entry.ident, entry.tier));
        }
    }
    let mut listed = HashSet::new();
    for row in rows {
        for unit in &row.units {
            listed.insert(unit.as_str());
            match tier_of.get(unit.as_str()) {
                None => problems.add_for(
                    plan,
                    row.line,
                    unit,
                    "the tier table lists a unit that no entry defines",
                ),
                Some(tier) if *tier as u64 != row.tier => problems.add_for(
                    plan,
                    row.line,
                    unit,
                    format!(
                        "the tier table lists tier {}, but the unit sits in tier {tier}",
                        row.tier
                    ),
                ),
                Some(_) => {}
            }
        }
        if row.tier < 1 || row.tier > tiers.len() as u64 {
            problems.add_for(
                plan,
                row.line,
                &format!("Tier {}", row.tier),
                format!(
                    "the tier table lists tier {0}, but the plan has no tier section {0}",
                    row.tier
                ),
            );
        }
    }
    for (unit, tier) in unit_tiers {
        if !listed.contains(unit) {
            let message = format!("the unit sits in tier {tier}, but no tier table row lists it");
            problems.add_for(plan, head, unit, message);
        }
    }
}

fn check_tier(tier: &Tier, problems: &mut Problems) {
    let source = &tier.source;
    let ident = tier.ident();
    if tier.number != tier.position as u64 {
        problems.add_for(
            source,
            tier.line,
            &ident,
            format!(
                "the heading numbers this tier {}, but it is tier {} in order",
                tier.number, tier.position
            ),
        );
    }
    let position = |name: &str| SUBSECTIONS.iter().position(|known| *known == name);
    let known: Vec<usize> = tier
        .subsections
        .iter()
        .filter_map(|subsection| position(&subsection.name))
        .collect();
    for (index, name) in SUBSECTIONS.iter().enumerate() {
        if !known.contains(&index) {
            let message = format!("the tier has no ### {name} subsection");
            problems.add_for(source, tier.line, &ident, message);
        }
    }
    if !known.windows(2).all(|pair| pair[0] < pair[1]) {
        problems.add_for(
            source,
            tier.line,
            &ident,
            "the tier must hold each subsection once, in the order Units, Fixtures, Tests",
        );
    }
    for kind in [Kind::Unit, Kind::Test] {
        if !tier.entries.iter().any(|entry| entry.kind == kind) {
            let message = format!("the tier holds no {}", kind.noun());
            problems.add_for(source, tier.line, &ident, message);
        }
    }
    for subsection in &tier.subsections {
        if position(&subsection.name).is_none() {
            problems.add_for(
                source,
                subsection.line,
                &ident,
                format!(
                    "the tier holds the extra subsection ### {}. A tier holds only Units, \
                     Fixtures, and Tests",
                    subsection.name
                ),
            );
        } else if subsection.name == "Fixtures"
            && !subsection
                .lines
                .iter()
                .any(|line| line.starts_with("#### ") || line.trim() == "None.")
        {
            problems.add_for(
                source,
                subsection.line,
                &ident,
                "the Fixtures subsection is empty. Write the line None. when the tier defines no \
                 fixture",
            );
        }
    }
}

fn check_entries(tiers: &[Tier], problems: &mut Problems) {
    let entries: Vec<&Entry> = tiers.iter().flat_map(|tier| &tier.entries).collect();
    let mut first: HashMap<&str, &Entry> = HashMap::new();
    let mut first_use: HashMap<String, usize> = HashMap::new();
    for entry in &entries {
        first.entry(&entry.ident).or_insert(entry);
        if entry.kind == Kind::Test {
            for fixture in entry.ids("Setup", fixture_id()) {
                let tier = first_use.entry(fixture).or_insert(entry.tier);
                *tier = entry.tier.min(*tier);
            }
        }
    }
    for entry in entries {
        let defined = first[entry.ident.as_str()];
        if !std::ptr::eq(defined, entry) {
            problems.add_for(
                &entry.source,
                entry.line,
                &entry.ident,
                format!(
                    "the ID is already defined in tier {}. Give this entry an unused ID",
                    defined.tier
                ),
            );
        }
        for name in entry.kind.fields() {
            if entry.field(name).is_none() {
                problems.add_for(
                    &entry.source,
                    entry.line,
                    &entry.ident,
                    format!(
                        "the {} has no {name} field, or the field is empty",
                        entry.kind.noun()
                    ),
                );
            }
        }
        match entry.kind {
            Kind::Unit => check_unit(entry, &first, problems),
            Kind::Test => check_test(entry, &first, problems),
            Kind::Fixture => check_fixture(entry, &first_use, problems),
        }
    }
}

fn check_unit(unit: &Entry, first: &HashMap<&str, &Entry>, problems: &mut Problems) {
    let Some(depends) = unit.field("Depends on") else {
        return;
    };
    for ident in unit.ids("Depends on", unit_id()) {
        let message = match first.get(ident.as_str()) {
            None => format!("the unit depends on {ident}, which no entry defines"),
            Some(other) if other.tier >= unit.tier => format!(
                "the unit depends on {ident}, which sits in tier {}. Its dependencies must sit in \
                 tiers before tier {}",
                other.tier, unit.tier
            ),
            Some(_) => continue,
        };
        problems.add_for(&unit.source, depends.line, &unit.ident, message);
    }
}

fn check_test(test: &Entry, first: &HashMap<&str, &Entry>, problems: &mut Problems) {
    let source = &test.source;
    let ident = &test.ident;
    if let Some(kind) = test.field("Kind") {
        let value = clean(&kind.value);
        if !KINDS.contains(&value.as_str()) {
            let message = format!("Kind \"{value}\" is not one of automated, agent, human");
            problems.add_for(source, kind.line, ident, message);
        }
    }
    if let Some(cites) = test.field("Cites") {
        let units = test.ids("Cites", unit_id());
        if units.is_empty() && !criterion_id().is_match(&cites.value) {
            problems.add_for(
                source,
                cites.line,
                ident,
                "the Cites field names no criterion, such as AC-1, and no unit, such as U1",
            );
        }
        let mut latest: Option<&Entry> = None;
        for unit in &units {
            match first.get(unit.as_str()) {
                None => {
                    let message = format!("the test cites {unit}, which no entry defines");
                    problems.add_for(source, cites.line, ident, message);
                }
                Some(entry) if latest.is_none_or(|latest| entry.tier > latest.tier) => {
                    latest = Some(entry);
                }
                Some(_) => {}
            }
        }
        if let Some(latest) = latest.filter(|latest| latest.tier != test.tier) {
            problems.add_for(
                source,
                test.line,
                ident,
                format!(
                    "the test sits in tier {}, but it belongs in tier {}, the tier of {}, the \
                     latest unit it cites",
                    test.tier, latest.tier, latest.ident
                ),
            );
        }
    }
    if let Some(setup) = test.field("Setup") {
        for fixture in test.ids("Setup", fixture_id()) {
            let message = match first.get(fixture.as_str()) {
                None => format!("the Setup names {fixture}, which no entry defines"),
                Some(entry) if entry.tier > test.tier => format!(
                    "the Setup names {fixture}, which tier {} defines, but the test sits in tier \
                     {}. Define a fixture in the first tier whose tests use it",
                    entry.tier, test.tier
                ),
                Some(_) => continue,
            };
            problems.add_for(source, setup.line, ident, message);
        }
    }
}

fn check_fixture(fixture: &Entry, first_use: &HashMap<String, usize>, problems: &mut Problems) {
    let message = match first_use.get(&fixture.ident) {
        None => "no test's Setup names the fixture. Name it in a Setup, or delete it".to_string(),
        Some(used) if fixture.tier < *used => format!(
            "the fixture is defined in tier {}, but its first use is in tier {used}. Define it in \
             tier {used}",
            fixture.tier
        ),
        Some(_) => return,
    };
    problems.add_for(&fixture.source, fixture.line, &fixture.ident, message);
}

/// The criteria that the tests must cite, and the file that holds them.
struct Criteria {
    source: Rc<Source>,
    lines: Vec<(String, usize)>,
    place: &'static str,
}

/// Returns `None` after a problem says why there are no criteria.
fn read_all_criteria(
    plan: &Rc<Source>,
    spec: &Spec,
    rank: usize,
    problems: &mut Problems,
) -> Option<Criteria> {
    let section = criteria_section(plan);
    let shape = "each criterion a label, in the shape - **AC-1.** <statement>";
    if spec.value == "None" {
        let Some((heading, end)) = section else {
            problems.add(
                plan,
                spec.line,
                "the Spec is None, so the plan needs an ## Acceptance Criteria section after the \
                 header, with its own criteria",
            );
            return None;
        };
        let lines = read_criteria(plan, heading, end);
        if lines.is_empty() {
            let message =
                format!("the Acceptance Criteria section holds no criterion. Give {shape}");
            problems.add(plan, heading, message);
            return None;
        }
        return Some(Criteria {
            source: Rc::clone(plan),
            lines,
            place: "the plan's Acceptance Criteria section",
        });
    }
    if let Some((heading, _)) = section {
        problems.add(
            plan,
            heading,
            "the plan links a spec, so it must not hold an Acceptance Criteria section. Coverage \
             uses the criteria of the spec",
        );
    }
    let source = read_spec(plan, spec.line, &spec.value, rank, problems)?;
    let lines = read_criteria(&source, 0, source.lines.len());
    if lines.is_empty() {
        let message = format!("the spec holds no criterion. Give {shape}");
        problems.add(&source, 1, message);
        return None;
    }
    Some(Criteria {
        source,
        lines,
        place: "the spec",
    })
}

fn check_criteria(
    plan: &Rc<Source>,
    spec: &Spec,
    rank: usize,
    tiers: &[Tier],
    problems: &mut Problems,
) {
    let Some(criteria) = read_all_criteria(plan, spec, rank, problems) else {
        return;
    };
    let mut cited = HashSet::new();
    for test in tiers.iter().flat_map(|tier| &tier.entries) {
        if test.kind != Kind::Test {
            continue;
        }
        let Some(cites) = test.field("Cites") else {
            continue;
        };
        for ident in test.ids("Cites", criterion_id()) {
            if !criteria.lines.iter().any(|(known, _)| *known == ident) {
                problems.add_for(
                    &test.source,
                    cites.line,
                    &test.ident,
                    format!(
                        "the test cites {ident}, which {} does not define",
                        criteria.place
                    ),
                );
            }
            cited.insert(ident);
        }
    }
    for (ident, line) in &criteria.lines {
        if !cited.contains(ident) {
            problems.add_for(
                &criteria.source,
                *line,
                ident,
                "no test cites the criterion. Cite it in a test's Cites field",
            );
        }
    }
}

/// Appends the tier sections of a tier file to `tiers`, and checks that the file holds one tier,
/// whose position matches the number in the file name.
fn read_tier_file(
    source: &Rc<Source>,
    file_number: u64,
    tiers: &mut Vec<Tier>,
    problems: &mut Problems,
) {
    let start = tiers.len();
    read_tiers(source, tiers);
    match &tiers[start..] {
        [tier] if tier.position as u64 != file_number => problems.add_for(
            source,
            tier.line,
            &tier.ident(),
            format!(
                "the file name numbers this tier {file_number}, but it is tier {} in order. Name \
                 the file after its tier",
                tier.position
            ),
        ),
        [_] => {}
        held => problems.add(
            source,
            1,
            format!(
                "the tier file holds {} tier sections, but a tier file holds exactly one",
                held.len()
            ),
        ),
    }
}

fn check(plan: &Rc<Source>) -> Vec<String> {
    let mut problems = Problems::default();
    let header = check_header(plan, &mut problems);
    let files = read_tier_files(plan, &mut problems);
    let spec_rank = files.len() + 1;
    // Every other check spans all tiers, so a missing tier would make them report false problems.
    if files.iter().any(|file| file.source.is_none()) {
        if let Some(spec) = header.spec.filter(|spec| spec.value != "None") {
            read_spec(plan, spec.line, &spec.value, spec_rank, &mut problems);
        }
        return problems.into_lines();
    }
    let mut tiers = Vec::new();
    if files.is_empty() {
        read_tiers(plan, &mut tiers);
    } else {
        for (number, line) in plan.all() {
            if tier_heading().is_match(line) {
                problems.add(
                    plan,
                    number,
                    "the index of a split plan holds a tier section. Move it into a tier file of \
                     its own",
                );
            }
        }
        for TierFile { source, number } in &files {
            if let Some(source) = source {
                read_tier_file(source, *number, &mut tiers, &mut problems);
            }
        }
    }
    if let Some(head) = header.table {
        check_table(plan, head, &header.rows, &tiers, &mut problems);
    }
    for tier in &tiers {
        check_tier(tier, &mut problems);
    }
    check_entries(&tiers, &mut problems);
    if let Some(spec) = &header.spec {
        check_criteria(plan, spec, spec_rank, &tiers, &mut problems);
    }
    problems.into_lines()
}

/// Prints one line per problem. Returns 0 without a problem, and 1 with one.
pub fn run(args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let [path] = args else {
        return Err(Exit::error(
            2,
            format!(
                "{NAME} takes one argument, the plan file, but got {}. Usage: {NAME} <plan>",
                args.len()
            ),
        ));
    };
    let lines = check(&Rc::new(Source::new(path, 0, &read_plan(path)?)));
    for line in &lines {
        output.print(line);
    }
    Ok(i32::from(!lines.is_empty()))
}
