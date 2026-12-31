//! Reads plan files in the format that the write-plan skill writes.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::rc::Rc;

use regex::Regex;

use crate::output::Exit;
use crate::paths;
use crate::text::{decode, number, re, split_lines, unix_newlines};

pub const HEADER_LABELS: [(&str, &str); 3] = [
    ("Goal", "**Goal.**"),
    ("Spec", "**Spec.**"),
    ("Start branch", "**Start branch.**"),
];

fn link_pattern() -> &'static Regex {
    re!(r"\[[^\]]*\]\(([^()\s]+)\)")
}

/// Returns the path of a value that is one Markdown link and nothing else.
pub fn link_target(value: &str) -> Option<&str> {
    let captures = link_pattern().captures(value)?;
    if captures[0].len() != value.len() {
        return None;
    }
    captures.get(1).map(|target| target.as_str())
}

pub fn tier_heading() -> &'static Regex {
    re!(r"^## Tier ([0-9]+): (.+)$")
}

pub fn unit_id() -> &'static Regex {
    re!(r"\bU[0-9]+\b")
}

pub fn fixture_id() -> &'static Regex {
    re!(r"\bF[0-9]+\b")
}

pub fn criterion_id() -> &'static Regex {
    re!(r"\bAC-[0-9]+\b")
}

fn is_heading(line: &str) -> bool {
    re!(r"^#{1,6}(\s|$)").is_match(line)
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Kind {
    Unit,
    Fixture,
    Test,
}

impl Kind {
    pub fn fields(self) -> &'static [&'static str] {
        match self {
            Kind::Unit => &["Depends on", "What to build", "Interfaces"],
            Kind::Fixture => &["Sets up", "Inputs", "Returns"],
            Kind::Test => &["Cites", "Kind", "Setup", "Action", "Expected"],
        }
    }

    pub fn noun(self) -> &'static str {
        match self {
            Kind::Unit => "unit",
            Kind::Fixture => "fixture",
            Kind::Test => "test",
        }
    }
}

/// A file that the check reads. `rank` orders the problem lines by file.
pub struct Source {
    pub name: String,
    pub rank: usize,
    pub raw_lines: Vec<String>,
    /// Holds `None` in place of each fenced line.
    pub lines: Vec<Option<String>>,
}

impl Source {
    pub fn new(name: &str, rank: usize, text: &str) -> Source {
        let raw_lines: Vec<String> = split_lines(text).into_iter().map(str::to_string).collect();
        let mut fenced = false;
        let lines = raw_lines
            .iter()
            .map(|line| {
                let start = line.trim_start();
                if start.starts_with("```") || start.starts_with("~~~") {
                    fenced = !fenced;
                    None
                } else {
                    (!fenced).then(|| line.clone())
                }
            })
            .collect();
        Source {
            name: name.to_string(),
            rank,
            raw_lines,
            lines,
        }
    }

    pub fn line(&self, index: usize) -> Option<&str> {
        self.lines.get(index)?.as_deref()
    }

    /// Yields the line number and the text of each unfenced line from index `start` up to `end`.
    pub fn numbered(&self, start: usize, end: usize) -> impl Iterator<Item = (usize, &str)> {
        self.lines[start.min(end)..end]
            .iter()
            .enumerate()
            .filter_map(move |(index, line)| Some((start + index + 1, line.as_deref()?)))
    }

    pub fn all(&self) -> impl Iterator<Item = (usize, &str)> {
        self.numbered(0, self.lines.len())
    }
}

#[derive(Default)]
pub struct Problems(Vec<(usize, usize, String)>);

impl Problems {
    pub fn add(&mut self, source: &Source, line: usize, message: impl AsRef<str>) {
        let text = format!("{}:{line}: {}", source.name, message.as_ref());
        self.0.push((source.rank, line, text));
    }

    /// Adds a problem of the element that has the ID `ident`.
    pub fn add_for(&mut self, source: &Source, line: usize, ident: &str, message: impl AsRef<str>) {
        self.add(source, line, format!("{ident}: {}", message.as_ref()));
    }

    pub fn into_lines(mut self) -> Vec<String> {
        self.0.sort_by_key(|(rank, line, _)| (*rank, *line));
        self.0.into_iter().map(|(_, _, text)| text).collect()
    }
}

pub struct TableRow {
    pub line: usize,
    pub tier: u64,
    pub units: Vec<String>,
}

pub struct Subsection {
    pub name: String,
    pub line: usize,
    pub lines: Vec<String>,
}

pub struct Field {
    pub line: usize,
    pub value: String,
}

/// The field that an indented line continues.
enum Open {
    None,
    /// A repeated field, whose text is dropped because the first one wins.
    Repeated,
    Field(String),
}

pub struct Entry {
    pub kind: Kind,
    pub ident: String,
    pub line: usize,
    /// The position of the entry's tier.
    pub tier: usize,
    pub source: Rc<Source>,
    fields: HashMap<String, Field>,
    open: Open,
}

impl Entry {
    fn add_body_line(&mut self, number: usize, line: &str) {
        let field = line.strip_prefix("- **").and_then(|rest| {
            let mut names = self.kind.fields().iter();
            names.find_map(|name| Some((*name, rest.strip_prefix(name)?.strip_prefix(".**")?)))
        });
        if let Some((name, value)) = field {
            if self.fields.contains_key(name) {
                self.open = Open::Repeated;
            } else {
                let value = value.to_string();
                let field = Field {
                    line: number,
                    value,
                };
                self.fields.insert(name.to_string(), field);
                self.open = Open::Field(name.to_string());
            }
        } else if line.starts_with(char::is_whitespace) && !line.trim().is_empty() {
            if let Open::Field(name) = &self.open
                && let Some(field) = self.fields.get_mut(name)
            {
                field.value.push(' ');
                field.value.push_str(line.trim());
            }
        } else {
            self.open = Open::None;
        }
    }

    /// Returns the field, or `None` when it is missing or empty.
    pub fn field(&self, name: &str) -> Option<&Field> {
        let field = self.fields.get(name)?;
        (!field.value.trim().is_empty()).then_some(field)
    }

    /// Returns the IDs that the field names, each once, in order.
    pub fn ids(&self, name: &str, pattern: &Regex) -> Vec<String> {
        let mut ids: Vec<String> = Vec::new();
        if let Some(field) = self.field(name) {
            for found in pattern.find_iter(&field.value) {
                if !ids.iter().any(|id| id == found.as_str()) {
                    ids.push(found.as_str().to_string());
                }
            }
        }
        ids
    }

    /// Returns the heading and body lines, without trailing blank lines.
    pub fn text(&self) -> String {
        let source = &self.source;
        let mut end = self.line;
        while end < source.lines.len() && !source.line(end).is_some_and(is_heading) {
            end += 1;
        }
        while end >= self.line && source.raw_lines[end - 1].trim().is_empty() {
            end -= 1;
        }
        source.raw_lines[self.line - 1..end].join("\n")
    }

    /// Returns the Kind of a test entry.
    pub fn test_kind(&self) -> Option<String> {
        if self.kind != Kind::Test {
            return None;
        }
        self.field("Kind").map(|field| clean(&field.value))
    }
}

pub struct Tier {
    pub position: usize,
    pub number: u64,
    pub line: usize,
    pub source: Rc<Source>,
    pub title: String,
    pub subsections: Vec<Subsection>,
    pub entries: Vec<Entry>,
}

impl Tier {
    pub fn ident(&self) -> String {
        format!("Tier {}", self.position)
    }

    pub fn has_fixtures(&self) -> bool {
        self.entries.iter().any(|entry| entry.kind == Kind::Fixture)
    }
}

pub fn read_plan(path: &str) -> Result<String, Exit> {
    if paths::is_dir(path) {
        return Err(Exit::error(
            2,
            format!("{path} is a folder, not a plan file. Pass the path of a plan file."),
        ));
    }
    let bytes = fs::read(paths::os(path)).map_err(|err| {
        let reason = paths::reason(&err);
        Exit::error(
            2,
            format!(
                "cannot read the plan {path}: {reason}. Pass the path of a plan file that exists."
            ),
        )
    })?;
    let text = std::str::from_utf8(&bytes).map_err(|_| {
        Exit::error(
            2,
            format!("cannot read the plan {path}, because it is not UTF-8 text. Save it as UTF-8."),
        )
    })?;
    Ok(unix_newlines(&decode(text.as_bytes())))
}

/// Reads a file that a link names. The error is the reason that it cannot be read.
fn read_linked(name: &str, rank: usize) -> Result<Rc<Source>, String> {
    let bytes = fs::read(paths::os(name)).map_err(|err| paths::reason(&err))?;
    let text = std::str::from_utf8(&bytes).map_err(|_| "it is not UTF-8 text".to_string())?;
    let text = unix_newlines(&decode(text.as_bytes()));
    Ok(Rc::new(Source::new(name, rank, &text)))
}

pub fn is_section_end(line: &str) -> bool {
    line.starts_with("## ") || line.starts_with("# ")
}

/// Removes the spaces, the backticks, and one final period around a value.
pub fn clean(value: &str) -> String {
    let value = value.trim().trim_matches('`').trim();
    let value = value.strip_suffix('.').unwrap_or(value);
    value.trim().trim_matches('`').trim().to_string()
}

/// Returns the index of the first `## ` heading, where the header ends.
pub fn header_end(plan: &Source) -> usize {
    plan.all()
        .find(|(_, line)| line.starts_with("## "))
        .map_or(plan.lines.len(), |(number, _)| number - 1)
}

/// Maps each header label found before index `end` to the line number and the raw value of its
/// first line.
pub fn read_header(plan: &Source, end: usize) -> HashMap<&'static str, (usize, String)> {
    let mut found = HashMap::new();
    for (number, line) in plan.numbered(0, end) {
        for (label, marker) in HEADER_LABELS {
            if let Some(value) = line.strip_prefix(marker) {
                found
                    .entry(label)
                    .or_insert_with(|| (number, value.to_string()));
            }
        }
    }
    found
}

/// Returns the line of the tier table's head, or `None` after a problem, and the table's rows.
pub fn read_table(
    plan: &Source,
    end: usize,
    problems: &mut Problems,
) -> (Option<usize>, Vec<TableRow>) {
    let head = plan
        .numbered(0, end)
        .find(|(_, line)| re!(r"^\|\s*Tier\s*\|\s*Units\s*\|\s*$").is_match(line));
    let Some((head, _)) = head else {
        problems.add(
            plan,
            1,
            "the header has no tier table, which starts with \"| Tier | Units |\"",
        );
        return (None, Vec::new());
    };
    let mut rows = Vec::new();
    let mut index = head;
    let separator = re!(r"^\|[\s|:]*-[\s|:-]*$");
    if index < end
        && plan
            .line(index)
            .is_some_and(|line| separator.is_match(line))
    {
        index += 1;
    }
    while index < end
        && let Some(line) = plan.line(index)
        && line.starts_with('|')
    {
        let mut cells = line.trim().trim_matches('|').split('|');
        let first = cells.next().unwrap_or("").trim();
        if !first.is_empty() && first.bytes().all(|byte| byte.is_ascii_digit()) {
            let units = unit_id().find_iter(cells.next().unwrap_or(""));
            rows.push(TableRow {
                line: index + 1,
                tier: number(first),
                units: units.map(|unit| unit.as_str().to_string()).collect(),
            });
        } else {
            problems.add(
                plan,
                index + 1,
                format!("the tier table row starts with \"{first}\", which is not a whole number"),
            );
        }
        index += 1;
    }
    (Some(head), rows)
}

/// Appends each tier section of `source` to `tiers`. Positions continue from the tiers given.
pub fn read_tiers(source: &Rc<Source>, tiers: &mut Vec<Tier>) {
    let mut in_tier = false;
    let mut in_subsection = false;
    let mut in_entry = false;
    for (line_number, line) in source.all() {
        if is_heading(line) {
            in_entry = false;
        }
        if is_section_end(line) {
            in_subsection = false;
            in_tier = false;
            if let Some(found) = tier_heading().captures(line) {
                in_tier = true;
                tiers.push(Tier {
                    position: tiers.len() + 1,
                    number: number(&found[1]),
                    line: line_number,
                    source: Rc::clone(source),
                    title: found[2].to_string(),
                    subsections: Vec::new(),
                    entries: Vec::new(),
                });
            }
            continue;
        }
        let Some(tier) = tiers.last_mut().filter(|_| in_tier) else {
            continue;
        };
        if let Some(name) = line.strip_prefix("### ") {
            in_subsection = true;
            tier.subsections.push(Subsection {
                name: name.trim().to_string(),
                line: line_number,
                lines: Vec::new(),
            });
            continue;
        }
        if in_subsection && let Some(subsection) = tier.subsections.last_mut() {
            subsection.lines.push(line.to_string());
        }
        if let Some(found) = re!(r"^#### ([UFT])([0-9]+)\. .+$").captures(line) {
            in_entry = true;
            tier.entries.push(Entry {
                kind: match &found[1] {
                    "U" => Kind::Unit,
                    "F" => Kind::Fixture,
                    _ => Kind::Test,
                },
                ident: format!("{}{}", &found[1], &found[2]),
                line: line_number,
                tier: tier.position,
                source: Rc::clone(source),
                fields: HashMap::new(),
                open: Open::None,
            });
        } else if in_entry && let Some(entry) = tier.entries.last_mut() {
            entry.add_body_line(line_number, line);
        }
    }
}

fn linked_name(plan: &Source, target: &str) -> String {
    paths::normalize(&paths::join(paths::dirname(&plan.name), target))
}

/// Returns the line of the plan's Acceptance Criteria heading and the index where the section
/// ends.
pub fn criteria_section(plan: &Source) -> Option<(usize, usize)> {
    let heading = re!(r"^## (?:[0-9.]+\s+)?Acceptance Criteria\s*$");
    let (start, _) = plan.all().find(|(_, line)| heading.is_match(line))?;
    let end = plan
        .numbered(start, plan.lines.len())
        .find(|(_, line)| is_section_end(line))
        .map_or(plan.lines.len(), |(number, _)| number - 1);
    Some((start, end))
}

/// Returns each criterion ID from index `start` up to `end` with the line of its first definition.
pub fn read_criteria(source: &Source, start: usize, end: usize) -> Vec<(String, usize)> {
    let mut seen = HashSet::new();
    let mut criteria = Vec::new();
    for (number, line) in source.numbered(start, end) {
        if let Some(found) = re!(r"^- \*\*(AC-[0-9]+)\.\*\*").captures(line)
            && seen.insert(found[1].to_string())
        {
            criteria.push((found[1].to_string(), number));
        }
    }
    criteria
}

/// Reads the spec that the link `value` names, or adds a problem at `line` of the plan.
pub fn read_spec(
    plan: &Source,
    line: usize,
    value: &str,
    rank: usize,
    problems: &mut Problems,
) -> Option<Rc<Source>> {
    let name = linked_name(plan, link_target(value)?);
    read_linked(&name, rank)
        .map_err(|reason| {
            problems.add(
                plan,
                line,
                format!(
                    "cannot read the spec {name}: {reason}. Link the spec by its path from the \
                     plan's folder"
                ),
            );
        })
        .ok()
}

pub struct TierFile {
    /// `None` for a file that cannot be read, after a problem says why.
    pub source: Option<Rc<Source>>,
    /// The number in the file name.
    pub number: u64,
}

/// Returns the tier files that the plan links, in link order, each once.
pub fn read_tier_files(plan: &Source, problems: &mut Problems) -> Vec<TierFile> {
    let mut files: Vec<TierFile> = Vec::new();
    let mut seen = HashSet::new();
    for (line_number, line) in plan.all() {
        for link in link_pattern().captures_iter(line) {
            let target = &link[1];
            let tier_file = re!(r"^plan-[0-9]{4}-[0-9]{2}-[0-9]{2}-t([0-9]+)\.md$");
            let Some(found) = tier_file.captures(paths::basename(target)) else {
                continue;
            };
            let name = linked_name(plan, target);
            if !seen.insert(name.clone()) {
                continue;
            }
            let source = read_linked(&name, files.len() + 1)
                .map_err(|reason| {
                    problems.add(
                        plan,
                        line_number,
                        format!(
                            "cannot read the tier file {name}: {reason}. Link each tier file by \
                             its path from the index's folder"
                        ),
                    );
                })
                .ok();
            files.push(TierFile {
                source,
                number: number(&found[1]),
            });
        }
    }
    files
}

pub struct Plan {
    pub title: String,
    pub goal: String,
    pub spec_value: String,
    pub start_branch: String,
    /// The tier number and the text of each tier table row.
    pub table: Vec<(u64, String)>,
    pub tiers: Vec<Tier>,
}

/// Reads a plan that passes `check_plan`.
pub fn load(path: &str) -> Result<Plan, Exit> {
    let plan = Rc::new(Source::new(path, 0, &read_plan(path)?));
    let end = header_end(&plan);
    let header = read_header(&plan, end);
    let value = |label: &str, default: &str| {
        header
            .get(label)
            .map_or_else(|| default.to_string(), |(_, value)| clean(value))
    };
    let (_, rows) = read_table(&plan, end, &mut Problems::default());
    let mut unread = Problems::default();
    let files = read_tier_files(&plan, &mut unread);
    if let Some(problem) = unread.into_lines().first() {
        return Err(Exit::error(2, problem));
    }
    let mut tiers = Vec::new();
    for source in files.iter().filter_map(|file| file.source.as_ref()) {
        read_tiers(source, &mut tiers);
    }
    if files.is_empty() {
        read_tiers(&plan, &mut tiers);
    }
    let title = plan
        .line(0)
        .and_then(|line| line.strip_prefix("# Plan: "))
        .unwrap_or("");
    Ok(Plan {
        title: clean(title),
        goal: value("Goal", ""),
        spec_value: value("Spec", "None"),
        start_branch: value("Start branch", ""),
        table: rows
            .iter()
            .map(|row| (row.tier, plan.raw_lines[row.line - 1].clone()))
            .collect(),
        tiers,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn link_target_takes_only_a_value_that_is_one_link() {
        assert_eq!(link_target("[spec](spec.md)"), Some("spec.md"));
        for value in [
            "see [spec](spec.md)",
            "[spec](spec.md) and more",
            "[a](a.md) [b](b.md)",
        ] {
            assert_eq!(link_target(value), None, "{value}");
        }
    }
}
