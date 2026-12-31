//! fixes.md, which holds the status of the fix of each issue.

use std::collections::{BTreeSet, HashMap};
use std::path::Path;

use super::FixOptions;
use super::document::{Block, Document, Form, Return, Row, Table};
use super::format::{
    bad_path, code_spans, die, escape, find_ids, flat, normalize_paths, or_dash, rank,
    recommended_letter, split_ids, trim, unescape, union_files,
};
use super::git::changed;
use super::status::{WITH_REASON, first_id, first_status, is_design_level};
use super::validation::Validation;
use crate::output::{Exit, Output};
use crate::text::re;

const RETRY: &str = "Retry after a blocked return. The first fixer wrote:";
const PARTIAL: &str = "Partial fix may exist.";
/// A return file name lists every row of its unit, and file systems limit a name to 255 bytes.
const SAME_FILES_CAP: usize = 10;

static FORM: Form = Form {
    name: Fixes::NAME,
    columns: &[
        "id", "title", "severity", "decision", "status", "files", "note",
    ],
    header: "| ID | Title | Severity | Decision | Status | Files Touched | Note |",
    missing: "Run fix first.",
    add_rows: "Run fix to add a row for each issue that has a verdict.",
};

pub enum NoteMode {
    Append,
    Replace,
}

/// The changes that the set command makes to one row. An empty status changes no status.
pub struct Change {
    pub status: String,
    pub decision: Option<String>,
    pub note: String,
    pub note_mode: Option<NoteMode>,
    pub reason: String,
}

/// Returns the note with a space after it, or nothing for an empty note.
fn note_prefix(row: &Row) -> String {
    match row.get("note") {
        "—" | "" => String::new(),
        note => format!("{note} "),
    }
}

/// Tells whether the row's fixer may decline it.
fn may_decline(row: &Row, validation: &Validation) -> bool {
    row.get("decision") == "—"
        && validation
            .table()
            .row(first_id(row.get("id")))
            .is_some_and(|found| found.get("verdict") == "unchecked")
}

/// Removes each Reason line, and the Tests line directly before it.
fn drop_outcome(lines: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for line in lines {
        if line.starts_with("- Reason:") {
            if out.last().is_some_and(|last| last.starts_with("- Tests:")) {
                out.pop();
            }
        } else {
            out.push(line);
        }
    }
    out
}

/// Sets of queued rows. Each row points to its parent, and a root points to itself.
struct Units {
    parent: HashMap<usize, usize>,
    size: HashMap<usize, usize>,
}

impl Units {
    fn new(rows: &[usize]) -> Units {
        Units {
            parent: rows.iter().map(|row| (*row, *row)).collect(),
            size: rows.iter().map(|row| (*row, 1)).collect(),
        }
    }

    fn root(&self, mut row: usize) -> usize {
        while self.parent[&row] != row {
            row = self.parent[&row];
        }
        row
    }

    fn size(&self, row: usize) -> usize {
        self.size[&self.root(row)]
    }

    /// Joins the unit of `row` to the unit of `target`.
    fn join(&mut self, row: usize, target: usize) {
        let (root, target) = (self.root(row), self.root(target));
        if root != target {
            *self.size.entry(target).or_insert(0) += self.size[&root];
            self.parent.insert(root, target);
        }
    }
}

pub struct Fixes {
    table: Table,
}

impl Fixes {
    pub const NAME: &str = "fixes.md";

    pub fn open(folder: &str) -> Result<Fixes, Exit> {
        Table::open(folder, &FORM).map(|table| Fixes { table })
    }

    pub fn require(folder: &str) -> Result<Fixes, Exit> {
        Table::require(folder, &FORM).map(|table| Fixes { table })
    }

    /// Adds a row for each issue that has a verdict and no row. An issue below `floor` gets none.
    pub fn extend(&mut self, validation: &Validation, options: &FixOptions) -> Result<(), Exit> {
        let floor = options.floor.as_deref();
        for found in &validation.table().rows {
            let ids = split_ids(found.get("id"));
            if found.get("verdict") == "open"
                || ids.iter().any(|id| self.table.row(id).is_some())
                || floor.is_some_and(|floor| rank(found.get("severity")) > rank(floor))
            {
                continue;
            }
            let recommended = if options.leave_choices {
                ""
            } else {
                recommended_letter(validation.table().value(ids[0], "Recommend"))
            };
            let (status, letter) = first_status(found, options.auto, recommended);
            let decision = letter.map_or("—".to_string(), |letter| format!("auto: {letter}"));
            let index = self.table.add_row(vec![
                found.get("id").to_string(),
                found.get("title").to_string(),
                found.get("severity").to_string(),
                decision,
                status.to_string(),
                found.get("footprint").to_string(),
                "—".to_string(),
            ])?;
            let mut entry = vec![self.table.rows[index].heading()];
            if let Some(letter) = letter {
                entry.push(format!("- Decision: auto: {letter} (recommended)"));
            }
            self.table.set_entry_lines(index, entry);
        }
        Ok(())
    }

    fn set_status(&mut self, row: usize, status: &str, reason: &str, tests: &str) {
        self.table.rows[row].set("status", status);
        let mut entry = drop_outcome(self.table.entry_lines(row));
        if WITH_REASON.contains(&status) {
            if !tests.is_empty() {
                entry.push(format!("- Tests: {tests}"));
            }
            entry.push(format!("- Reason: {}", flat(reason)));
        }
        self.table.set_entry_lines(row, entry);
    }

    fn set_decision(&mut self, row: usize, text: &str) {
        let text = flat(text);
        self.table.rows[row].set("decision", or_dash(escape(&text)));
        let mut entry = self.table.entry_lines(row);
        entry.retain(|line| !line.starts_with("- Decision:"));
        if !text.is_empty() {
            entry.insert(entry.len().min(1), format!("- Decision: {text}"));
        }
        self.table.set_entry_lines(row, entry);
    }

    /// Queues each row whose fixer never returned.
    pub fn reset_stale(&mut self) -> Result<(), Exit> {
        let mut unmarked = Vec::new();
        for index in 0..self.table.rows.len() {
            if self.table.rows[index].get("status") != "in-progress" {
                continue;
            }
            self.set_status(index, "queued", "", "");
            let row = &self.table.rows[index];
            if !row.get("note").contains(PARTIAL) {
                unmarked.push((index, row.files()?));
            }
        }
        let all = unmarked.iter().flat_map(|(_, files)| files.clone());
        let changes = changed(&all.collect())?;
        for (index, files) in unmarked {
            // A failed git status marks the row, because the note is only a warning.
            let dirty = match &changes {
                Some(paths) => paths
                    .iter()
                    .any(|path| files.iter().any(|file| Path::new(path).starts_with(file))),
                None => !files.is_empty(),
            };
            if dirty {
                let row = &mut self.table.rows[index];
                let note = note_prefix(row) + PARTIAL;
                row.set("note", note);
            }
        }
        Ok(())
    }

    /// Prints the rows by what they need next.
    pub fn show_parts(&self, validation: &Validation, output: &mut Output) {
        const LABELS: [&str; 5] = [
            "Approvals:",
            "Choices:",
            "Not Fixed:",
            "Discuss:",
            "Queued:",
        ];
        let mut parts: Vec<(&str, &Row)> = Vec::new();
        let (mut fixed, mut skipped) = (0, 0);
        for row in &self.table.rows {
            let found = validation.table().row(first_id(row.get("id")));
            let judgment = found.map_or("—", |found| found.get("judgment"));
            let part = match row.get("status") {
                "fixed" => {
                    fixed += 1;
                    continue;
                }
                "skipped" => {
                    skipped += 1;
                    continue;
                }
                "awaiting-decision" if is_design_level(found) => "Discuss:",
                "awaiting-decision" => match judgment {
                    "mechanical" => "Approvals:",
                    "choice" => "Choices:",
                    _ => "Discuss:",
                },
                "rejected" | "unclear" | "blocked" | "declined" => "Not Fixed:",
                "queued" => "Queued:",
                _ => continue,
            };
            parts.push((part, row));
        }
        for label in LABELS {
            let rows: Vec<&Row> = parts
                .iter()
                .filter(|(part, _)| *part == label)
                .map(|&(_, row)| row)
                .collect();
            if rows.is_empty() {
                continue;
            }
            output.print(label);
            for row in rows {
                output.print(row.text());
                let group = validation.table().value(first_id(row.get("id")), "Group");
                if !group.is_empty() {
                    output.print(format!("  group: {group}"));
                }
            }
        }
        output.print(format!("Done: {fixed} fixed, {skipped} skipped."));
    }

    /// Changes the row of `id`, and returns its new text.
    pub fn set(&mut self, id: &str, change: &Change) -> Result<String, Exit> {
        let Some(index) = self.table.index_of(id) else {
            return Err(die(format!(
                "{id} has no row in fixes.md. {}",
                FORM.add_rows
            )));
        };
        let old = self.table.rows[index].get("status");
        let status = change.status.as_str();
        if status == "in-progress" && !["queued", "fixed", "in-progress"].contains(&old) {
            return Err(die(format!(
                "{id} is {old}, so it cannot start. Only a row that is queued, fixed, or \
                 in-progress can start."
            )));
        }
        let decision = change.decision.as_deref();
        if status == "queued" && old == "declined" && flat(decision.unwrap_or("")).is_empty() {
            return Err(die(format!(
                "{id} is declined, so status=queued needs decision=<text> to record the override."
            )));
        }
        if !status.is_empty() {
            self.set_status(index, status, &change.reason, "");
        }
        if let Some(decision) = decision {
            self.set_decision(index, decision);
        }
        let row = &mut self.table.rows[index];
        let note = escape(&flat(&change.note));
        match change.note_mode {
            Some(NoteMode::Append) if !note.is_empty() => {
                let note = note_prefix(row) + &note;
                row.set("note", note);
            }
            Some(NoteMode::Replace) => {
                let kept = row.get("note").find(RETRY);
                let kept = kept.map_or("", |start| &row.get("note")[start..]);
                let space = if note.is_empty() || kept.is_empty() {
                    ""
                } else {
                    " "
                };
                let note = or_dash(format!("{note}{space}{kept}"));
                row.set("note", note);
            }
            _ => {}
        }
        Ok(row.text())
    }

    fn with_status(&self, status: &str) -> Vec<usize> {
        let rows = self.table.rows.iter().enumerate();
        rows.filter(|(_, row)| row.get("status") == status)
            .map(|(index, _)| index)
            .collect()
    }

    /// Returns the queued rows in units. Rows that name each other in a Group line share a unit,
    /// and so do rows with the same files whose fixer may decline them.
    fn queued_units(
        &self,
        validation: &Validation,
        row_files: &HashMap<usize, BTreeSet<String>>,
    ) -> Vec<Vec<usize>> {
        let queued = self.with_status("queued");
        let mut units = Units::new(&queued);
        for index in &queued {
            let id = first_id(self.table.rows[*index].get("id"));
            for partner in find_ids(validation.table().value(id, "Group")) {
                if let Some(partner) = self.table.index_of(partner)
                    && queued.contains(&partner)
                {
                    units.join(partner, *index);
                }
            }
        }
        let mut open_with: HashMap<&BTreeSet<String>, usize> = HashMap::new();
        for index in &queued {
            let row = &self.table.rows[*index];
            let files = &row_files[index];
            // A row without files runs alone, so it joins no other row here.
            if files.is_empty() || !may_decline(row, validation) {
                continue;
            }
            let target = open_with.entry(files).or_insert(*index);
            if units.root(*index) == units.root(*target) {
                continue;
            }
            if units.size(*target) + units.size(*index) > SAME_FILES_CAP {
                *target = *index;
            } else {
                units.join(*index, *target);
            }
        }
        let mut roots: Vec<usize> = Vec::new();
        let mut out: Vec<Vec<usize>> = Vec::new();
        for index in queued {
            let root = units.root(index);
            match roots.iter().position(|known| *known == root) {
                Some(unit) => out[unit].push(index),
                None => {
                    roots.push(root);
                    out.push(vec![index]);
                }
            }
        }
        out
    }

    /// Returns up to `free` units that share no file with a running fixer or with each other.
    fn pick_units(&self, validation: &Validation, free: u64) -> Result<Vec<Vec<usize>>, Exit> {
        let running = self.with_status("in-progress");
        let mut busy = BTreeSet::new();
        for index in &running {
            let files = self.table.rows[*index].files()?;
            if files.is_empty() {
                return Ok(Vec::new());
            }
            busy.extend(files);
        }
        let mut row_files = HashMap::new();
        for index in self.with_status("queued") {
            row_files.insert(index, self.table.rows[index].files()?);
        }
        let mut chosen: Vec<Vec<usize>> = Vec::new();
        for unit in self.queued_units(validation, &row_files) {
            if chosen.len() as u64 == free {
                break;
            }
            let mut files = BTreeSet::new();
            let mut unknown = false;
            for index in &unit {
                unknown |= row_files[index].is_empty();
                files.extend(row_files[index].iter().cloned());
            }
            if unknown {
                if running.is_empty() && chosen.is_empty() {
                    chosen.push(unit);
                    break;
                }
            } else if files.is_disjoint(&busy) {
                chosen.push(unit);
                busy.extend(files);
            }
        }
        Ok(chosen)
    }

    fn show_unit(
        &self,
        unit: &[usize],
        validation: &Validation,
        returns: &str,
        output: &mut Output,
    ) {
        let rows: Vec<&Row> = unit.iter().map(|index| &self.table.rows[*index]).collect();
        let ids: Vec<&str> = rows.iter().map(|row| first_id(row.get("id"))).collect();
        let name = ids.join("+");
        let retry = rows.iter().any(|row| row.get("note").contains(RETRY));
        output.print(format!("UNIT {name}"));
        output.print(format!("  return: {returns}/{name}.txt"));
        output.print(format!(
            "  model: {}",
            if retry { "session default" } else { "mid-size" }
        ));
        for (row, id) in rows.iter().zip(ids) {
            let note = row.get("note");
            let (before, after) = match note.split_once(RETRY) {
                Some((before, after)) => (before, Some(after)),
                None => (note, None),
            };
            output.print(format!("  {}", row.get("id")));
            output.print(format!("    files: {}", unescape(row.get("files"))));
            output.print(format!("    note: {}", or_dash(unescape(trim(before)))));
            if let Some(after) = after {
                output.print(format!("    first fixer: {}", unescape(trim(after))));
            }
            if row.get("decision") != "—" {
                output.print(format!("    decision: {}", unescape(row.get("decision"))));
            }
            if may_decline(row, validation) {
                output.print("    verdict: unchecked");
            }
            let found = validation.table().row(id);
            if found.is_some_and(|found| found.get("verdict") == "confirmed-alt") {
                output.print(format!("    fix: {}", validation.table().value(id, "Fix")));
            }
        }
    }

    /// Starts up to `free` units of queued rows, and prints what each fixer needs.
    pub fn start(
        &mut self,
        validation: &Validation,
        returns: &str,
        free: u64,
        output: &mut Output,
    ) -> Result<(), Exit> {
        let queued = self.with_status("queued").len();
        if queued == 0 {
            output.print("No queued rows.");
            return Ok(());
        }
        let chosen = self.pick_units(validation, free)?;
        if chosen.is_empty() {
            output.print("No queued unit can start until an in-progress fixer returns.");
            output.print(format!("Queued: {queued}"));
            return Ok(());
        }
        for index in chosen.iter().flatten() {
            self.set_status(*index, "in-progress", "", "");
        }
        self.save()?;
        for unit in &chosen {
            self.show_unit(unit, validation, returns, output);
        }
        let started: usize = chosen.iter().map(Vec::len).sum();
        output.print(format!("Queued: {}", queued - started));
        Ok(())
    }
}

impl Document for Fixes {
    type Context = Validation;

    fn table(&self) -> &Table {
        &self.table
    }

    fn check(
        &self,
        ret: &mut Return,
        block: usize,
        id: &str,
        validation: &Validation,
        output: &mut Output,
    ) {
        let mut problems: Vec<String> = Vec::new();
        let found = &ret.blocks[block];
        let status = found.keyword("STATUS");
        let declinable = self
            .table
            .row(id)
            .is_some_and(|row| may_decline(row, validation));
        let allowed =
            matches!(status.as_str(), "fixed" | "blocked") || (declinable && status == "declined");
        if !allowed {
            let expected = if declinable {
                "fixed, blocked, or declined."
            } else {
                "fixed or blocked. A fixer may decline only an issue with the verdict unchecked \
                 and no decision."
            };
            ret.reject(output, format!("{id}: STATUS must be {expected}"));
            return;
        }
        if found.get("NOTE").is_empty() {
            problems.push("NOTE is empty.".to_string());
        }
        let files = found.get("FILES");
        let named = normalize_paths(files);
        if status == "fixed" && named.is_empty() && trim(files).to_lowercase() != "none" {
            problems.push("FILES is empty, but the status is fixed.".to_string());
        }
        if status == "declined" && !named.is_empty() {
            problems.push(format!(
                "FILES names {named}, but the status is declined. Undo those edits, then return \
                 FILES: none."
            ));
        }
        if let Some(bad) = bad_path(found.get("NEEDS")) {
            problems.push(format!(
                "NEEDS entry \"{bad}\" must be one path relative to the repository root."
            ));
        }
        for problem in problems {
            ret.reject(output, format!("{id}: {problem}"));
        }
    }

    fn apply(&mut self, block: &Block, id: &str, _: &Validation, output: &mut Output) {
        let Some(index) = self.table.index_of(id) else {
            return;
        };
        let row = &self.table.rows[index];
        let old = row.get("status");
        if !["queued", "fixed", "in-progress"].contains(&old) {
            output.print(format!(
                "{id}: ignored, because its status is {old}, not queued, fixed, or in-progress."
            ));
            return;
        }
        let mut tests = block.flat("TESTS");
        if tests.is_empty() {
            tests = "not run".to_string();
        }
        let note = block.flat("NOTE");
        let needs = normalize_paths(block.get("NEEDS"));
        let touched = unescape(row.get("files"));
        let have = code_spans(&touched);
        let added: Vec<String> = code_spans(&needs)
            .iter()
            .filter(|path| !have.contains(path))
            .map(|path| format!("`{path}`"))
            .collect();
        match block.keyword("STATUS").as_str() {
            "fixed" => {
                let files = normalize_paths(block.get("FILES"));
                self.set_status(index, "fixed", "", "");
                let cell = or_dash(escape(&union_files(&format!("{touched}, {files}"))));
                self.table.rows[index].set("files", cell);
                let changed = if files.is_empty() { "none" } else { &files };
                let mut entry = self.table.entry_lines(index);
                entry.push(format!("- Changed: {changed}"));
                entry.push(format!("- Tests: {tests}"));
                entry.push(format!("- Note: {note}"));
                self.table.set_entry_lines(index, entry);
                output.print(format!("{id}: fixed"));
            }
            "declined" => {
                let heading = self.table.rows[index].heading();
                self.table.set_entry_lines(index, vec![heading]);
                self.set_status(index, "declined", &note, "");
                output.print(format!("{id}: declined. {note}"));
            }
            _ if !added.is_empty() => {
                self.set_status(index, "queued", "", "");
                let cell = escape(&union_files(&format!("{touched}, {needs}")));
                self.table.rows[index].set("files", cell);
                output.print(format!(
                    "{id}: queued, with {} added to the footprint",
                    added.join(", ")
                ));
            }
            _ if !self.table.rows[index].get("note").contains(RETRY) => {
                self.set_status(index, "queued", "", "");
                let row = &mut self.table.rows[index];
                let text = note_prefix(row) + &escape(&format!("{RETRY} {note}"));
                row.set("note", text);
                output.print(format!(
                    "{id}: queued for one retry on the session default model. {note}"
                ));
            }
            _ => {
                let ran = if re!(r"(^|— *)not run").is_match(&tests) {
                    ""
                } else {
                    &tests
                };
                self.set_status(index, "blocked", &note, ran);
                output.print(format!("{id}: blocked. {note}"));
            }
        }
    }
}
