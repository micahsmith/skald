//! validation.md, which holds the verdict on each issue.

use std::collections::BTreeSet;

use super::document::{Block, Document, Form, Return, Table};
use super::format::{
    bad_path, escape, flat, format_options, has_option, keyword, normalize_paths, or_dash,
    other_ids, recommended_letter, trim, union_files,
};
use super::git::{location_files, tracked_files};
use super::report::Report;
use super::status::{first_id, policy};
use crate::output::{Exit, Output};
use crate::text::re;

static FORM: Form = Form {
    name: Validation::NAME,
    columns: &[
        "id",
        "title",
        "severity",
        "verdict",
        "judgment",
        "risk",
        "deviates",
        "footprint",
    ],
    header: "| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |",
    missing: "Run validate-review first.",
    add_rows: "Run validate to add a row for each issue in report.md.",
};

/// The DEVIATES value of a return.
enum Deviation {
    No,
    /// Holds the document and the section that the fix contradicts.
    Yes(String),
}

fn deviation(block: &Block) -> Option<Deviation> {
    let value = block.flat("DEVIATES");
    if keyword(&value) == "no" {
        return Some(Deviation::No);
    }
    let found = re!(r"(?i)^yes[ \t]*[—-][ \t]*(.*)$").captures(&value)?;
    let citation = trim(&found[1]);
    (!citation.is_empty()).then(|| Deviation::Yes(citation.to_string()))
}

pub struct Validation {
    table: Table,
}

impl Validation {
    pub const NAME: &str = "validation.md";

    pub fn open(folder: &str) -> Result<Validation, Exit> {
        Table::open(folder, &FORM).map(|table| Validation { table })
    }

    pub fn require(folder: &str) -> Result<Validation, Exit> {
        Table::require(folder, &FORM).map(|table| Validation { table })
    }

    /// Adds an open row for each issue of the report that has no row.
    pub fn extend(&mut self, report: &Report) -> Result<(), Exit> {
        for section in &report.sections {
            if self.table.row_of_any(&section.ids).is_some() {
                continue;
            }
            let mut cells = vec![
                section.ids.join(", "),
                escape(&section.title),
                section.severity.clone(),
                "open".to_string(),
            ];
            cells.resize(FORM.columns.len(), "—".to_string());
            self.table.add_row(cells)?;
        }
        Ok(())
    }

    /// Gives each open row with the policy style the verdict unchecked.
    pub fn mark_unchecked(&mut self, report: &Report) -> Result<(), Exit> {
        let mut named = Vec::new();
        for (index, row) in self.table.rows.iter().enumerate() {
            if row.get("verdict") != "open" || policy(row.get("id")) != "style" {
                continue;
            }
            let id = first_id(row.get("id"));
            let location = report
                .sections
                .iter()
                .rfind(|section| section.ids.iter().any(|own| own == id))
                .map_or(String::new(), |section| section.location());
            named.push((index, location_files(&location)?));
        }
        let all: BTreeSet<String> = named
            .iter()
            .flat_map(|(_, files)| files.spans.iter().chain(&files.words).cloned())
            .collect();
        let tracked = tracked_files(&all)?;
        for (index, files) in named {
            let in_backticks = |paths: &[String]| {
                let paths = paths.iter().filter(|path| tracked.contains(*path));
                paths
                    .map(|path| format!("`{path}`"))
                    .collect::<Vec<_>>()
                    .join(", ")
            };
            let mut footprint = in_backticks(&files.spans);
            if footprint.is_empty() {
                footprint = in_backticks(&files.words);
            }
            let row = &mut self.table.rows[index];
            row.set("verdict", "unchecked");
            row.set("footprint", or_dash(escape(&union_files(&footprint))));
        }
        Ok(())
    }
}

impl Document for Validation {
    /// Whether the report names a spec or a plan.
    type Context = bool;

    fn table(&self) -> &Table {
        &self.table
    }

    fn check(&self, ret: &mut Return, block: usize, id: &str, cites: &bool, output: &mut Output) {
        let mut problems: Vec<String> = Vec::new();
        let found = &ret.blocks[block];
        let verdict = found.keyword("VERDICT");
        if !["confirmed", "confirmed-alt", "rejected", "unclear"].contains(&verdict.as_str()) {
            let message =
                format!("{id}: VERDICT must be confirmed, confirmed-alt, rejected, or unclear.");
            ret.reject(output, message);
            return;
        }
        if found.get("REASON").is_empty() {
            problems.push("REASON is empty.".to_string());
        }
        if verdict.starts_with("confirmed") {
            let judgment = found.keyword("JUDGMENT");
            if !["mechanical", "choice", "design"].contains(&judgment.as_str()) {
                problems.push("JUDGMENT must be mechanical, choice, or design.".to_string());
            }
            if !["low", "medium", "high"].contains(&found.keyword("RISK").as_str()) {
                problems.push("RISK must be low, medium, or high.".to_string());
            }
            if normalize_paths(found.get("FOOTPRINT")).is_empty() {
                problems.push("FOOTPRINT is empty.".to_string());
            }
            if let Some(bad) = bad_path(found.get("FOOTPRINT")) {
                problems.push(format!(
                    "FOOTPRINT entry \"{bad}\" must be one path relative to the repository root."
                ));
            }
            if verdict == "confirmed-alt" && found.get("FIX").is_empty() {
                problems.push("FIX is empty, but the verdict is confirmed-alt.".to_string());
            }
            if judgment == "choice" {
                let (options, recommend) = (found.get("OPTIONS"), found.get("RECOMMEND"));
                if options.is_empty() || recommend.is_empty() {
                    problems.push(
                        "OPTIONS and RECOMMEND are required, because the judgment is choice."
                            .to_string(),
                    );
                } else if !has_option(options, recommended_letter(recommend)) {
                    problems.push(
                        "RECOMMEND must start with the letter of one of the OPTIONS.".to_string(),
                    );
                }
            }
            if *cites && deviation(found).is_none() {
                problems.push(
                    "DEVIATES must be no, or yes — and the document and section that the fix \
                     contradicts, because the report header names a spec or a plan."
                        .to_string(),
                );
            }
        }
        for problem in problems {
            ret.reject(output, format!("{id}: {problem}"));
        }
    }

    fn apply(&mut self, block: &Block, id: &str, cites: &bool, output: &mut Output) {
        let Some(index) = self.table.index_of(id) else {
            return;
        };
        let row = &mut self.table.rows[index];
        if row.get("verdict") != "open" {
            output.print(format!(
                "{id}: ignored, because its verdict is {}, not open.",
                row.get("verdict")
            ));
            return;
        }
        let verdict = block.keyword("VERDICT");
        row.set("verdict", verdict.as_str());
        let mut lines = vec![
            row.heading(),
            format!("- Evidence: {}", block.flat("REASON")),
        ];
        let mut detail = String::new();
        if verdict.starts_with("confirmed") {
            let judgment = block.keyword("JUDGMENT");
            let risk = block.keyword("RISK");
            let deviates = if *cites { deviation(block) } else { None };
            row.set("judgment", judgment.as_str());
            row.set("risk", risk.as_str());
            row.set(
                "deviates",
                match deviates {
                    None => "—",
                    Some(Deviation::No) => "no",
                    Some(Deviation::Yes(_)) => "yes",
                },
            );
            row.set(
                "footprint",
                escape(&normalize_paths(block.get("FOOTPRINT"))),
            );
            let group = other_ids(block.get("GROUP"), row.get("id"));
            if !group.is_empty() {
                lines.push(format!("- Group: {group}"));
            }
            if verdict == "confirmed-alt" {
                lines.push(format!("- Fix: {}", block.flat("FIX")));
            }
            if judgment == "choice" {
                let options = format_options(block.get("OPTIONS"));
                lines.push(format!("- Options: {options}"));
                lines.push(format!("- Recommend: {}", flat(block.get("RECOMMEND"))));
            }
            if let Some(Deviation::Yes(citation)) = deviates {
                lines.push(format!("- Deviates: yes — {citation}"));
            }
            detail = format!(", {judgment}, {risk}");
        }
        self.table.set_entry_lines(index, lines);
        output.print(format!("{id}: {verdict}{detail}"));
    }
}
