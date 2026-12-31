//! The sections of the Final Batch. `section` writes a heading, and the functions for one section
//! return only its body.

use std::collections::HashMap;

use super::review_files::{Cells, fix_rows, is_below_major, needs_you, review_table, summary};
use super::{Core, Flow, Skill, Walk, git_or_fail};
use crate::paths;
use crate::triage::{SEVERITIES, VERDICTS, is_ready, rank, status_needs_user, status_without_fix};

pub fn section(lines: &mut Vec<String>, title: &str, body: Vec<String>) {
    lines.extend([String::new(), format!("### {title}"), String::new()]);
    if body.is_empty() {
        lines.push("None.".to_string());
    }
    lines.extend(body);
}

fn without_last_blank(mut lines: Vec<String>) -> Vec<String> {
    if lines.last().is_some_and(String::is_empty) {
        lines.pop();
    }
    lines
}

pub fn commit_lines<F: Flow>(run: &F, folder: &str) -> Walk<Vec<String>> {
    let range = format!("{}..{}", run.start(), run.last_commit());
    let log = git_or_fail(folder, &["log", "--reverse", "--format=- `%h` %s", &range])?;
    Ok(log.lines().map(str::to_string).collect())
}

/// Returns a link to the status.md of the review, and a blank line.
fn status_link(review: &str) -> [String; 2] {
    let status = format!("{review}/status.md");
    [format!("[{status}]({status})"), String::new()]
}

pub fn rows_below_major(core: &Core) -> Vec<String> {
    let mut lines = Vec::new();
    for review in core.recorded_reviews() {
        let result = summary(&paths::join(&core.log_dir, &review));
        if result.code != 0 {
            continue;
        }
        let rows: Vec<String> = needs_you(&result.output.stdout)
            .iter()
            .filter(|cells| is_below_major(cells[1]))
            .map(|cells| format!("- {}", cells.join(" | ")))
            .collect();
        if !rows.is_empty() {
            lines.extend(status_link(&review));
            lines.extend(rows);
            lines.push(String::new());
        }
    }
    without_last_blank(lines)
}

/// The rows of one review.
pub struct ReviewTables {
    /// The REVIEW value, a path relative to the folder of the run log.
    pub review: String,
    pub validation: Vec<Cells>,
    pub fixes: Vec<Cells>,
}

pub fn review_tables(core: &Core) -> Vec<ReviewTables> {
    let reviews = core.recorded_reviews().into_iter();
    reviews
        .map(|review| {
            let folder = paths::join(&core.log_dir, &review);
            ReviewTables {
                validation: review_table(&folder, "validation.md"),
                fixes: fix_rows(&folder),
                review,
            }
        })
        .collect()
}

pub fn declined_section(tables: &[ReviewTables]) -> Vec<String> {
    let mut lines = Vec::new();
    for table in tables {
        let declined = table.fixes.iter();
        let issues: Vec<String> = declined
            .filter(|row| row.get("Status") == "declined")
            .map(|row| {
                format!(
                    "- {} | {} | {} | {}",
                    row.get("ID"),
                    row.get("Severity"),
                    row.get("Title"),
                    row.reason()
                )
            })
            .collect();
        if !issues.is_empty() {
            lines.extend(status_link(&table.review));
            lines.extend(issues);
            lines.push(String::new());
        }
    }
    without_last_blank(lines)
}

/// The newest row of `steps` always belongs to a passed step, because the batch comes only after
/// every step passed.
pub fn last_suite_section(core: &Core, steps: &[&str]) -> Vec<String> {
    let mut rows = core.log.rows.iter();
    let suite = rows.rfind(|row| steps.contains(&row.step.as_str()));
    let suite = suite.map(|row| format!("{}: ok", row.step));
    suite.into_iter().collect()
}

/// Returns the costs of every child row, failed attempts included. Costs are
/// grouped by the last word of the step ID, such as review.
pub fn costs_section(core: &Core) -> Vec<String> {
    let mut costs: Vec<(String, Vec<Option<f64>>)> = Vec::new();
    for row in &core.log.rows {
        let kind = row.step.rsplit('-').next().unwrap_or("");
        for value in row.values("COST") {
            let value = value.parse().ok();
            match costs.iter_mut().find(|(known, _)| known == kind) {
                Some((_, values)) => values.push(value),
                None => costs.push((kind.to_string(), vec![value])),
            }
        }
    }
    let total = |values: &[Option<f64>]| {
        let known: f64 = values.iter().flatten().sum();
        let missing = values.iter().filter(|value| value.is_none()).count();
        let plural = if values.len() == 1 { "" } else { "s" };
        let missing = if missing == 0 {
            String::new()
        } else {
            format!(", {missing} without a cost")
        };
        // An empty f64 sum is -0.0, which would print a minus sign.
        format!(
            "${:.2}, {} session{plural}{missing}",
            known + 0.0,
            values.len()
        )
    };
    if costs.is_empty() {
        return vec!["None recorded.".to_string()];
    }
    let mut lines = Vec::new();
    for (kind, values) in &costs {
        lines.push(format!("- {kind}: {}", total(values)));
    }
    let all: Vec<Option<f64>> = costs.into_iter().flat_map(|(_, values)| values).collect();
    lines.push(format!("- total: {}", total(&all)));
    lines
}

/// Returns the confirmed, unclear, and unchecked issues at Major or above of the review of `label`,
/// and the command that fixes them, which ends with `place`.
pub fn final_check_issues<F: Flow>(
    run: &F,
    tables: &[ReviewTables],
    label: &str,
    place: &str,
) -> Vec<String> {
    let core = run.core();
    let review = core.ok_value(&format!("{label}-review"), "REVIEW");
    if review.is_empty() {
        return Vec::new();
    }
    let folder = core.review_folder(label);
    let checked = tables.iter().filter(|table| table.review == review);
    let mut rows: Vec<&Cells> = checked.flat_map(|table| &table.validation).collect();
    rows.sort_by_key(|row| !row.is_design_level());
    let issues: Vec<String> = rows
        .iter()
        .filter(|row| is_ready(row.get("Verdict")) || row.get("Verdict") == "unclear")
        .filter(|row| !is_below_major(row.get("Severity")))
        .map(|row| {
            format!(
                "- {} | {} | {} | {}",
                row.get("ID"),
                row.get("Severity"),
                row.get("Verdict"),
                row.get("Title")
            )
        })
        .collect();
    if issues.is_empty() {
        return Vec::new();
    }
    let mut lines = status_link(&review).to_vec();
    lines.extend(issues);
    lines.push(String::new());
    lines.push(format!("Run /{} {folder} {place}.", core.skill(Skill::Fix)));
    lines
}

pub fn reviews_section(tables: &[ReviewTables]) -> Vec<String> {
    let lines = tables.iter().map(|table| {
        let review = &table.review;
        let name = paths::basename(review);
        let counts = review_counts(&table.validation);
        format!("- [{name}]({review}/status.md): {counts}")
    });
    lines.collect()
}

/// Returns the nonzero counts of a review's issues by severity, then by verdict, as "1 Major; 1
/// confirmed".
fn review_counts(rows: &[Cells]) -> String {
    if rows.is_empty() {
        return "no issues".to_string();
    }
    let counts = |names: &[&str], count: &dyn Fn(&str) -> usize| {
        let counts = names.iter().map(|name| (count(name), name));
        let counts = counts.filter(|(count, _)| *count > 0);
        let counts: Vec<String> = counts
            .map(|(count, name)| format!("{count} {name}"))
            .collect();
        counts.join(", ")
    };
    let severities = counts(&SEVERITIES, &|name| {
        let severity = |row: &&Cells| SEVERITIES[rank(row.get("Severity"))] == name;
        rows.iter().filter(severity).count()
    });
    let verdicts = counts(&VERDICTS, &|name| {
        rows.iter().filter(|row| row.get("Verdict") == name).count()
    });
    let mut parts = vec![severities, verdicts];
    parts.retain(|part| !part.is_empty());
    parts.join("; ")
}

pub fn issues_section<'a>(tables: impl Iterator<Item = &'a ReviewTables>) -> Vec<String> {
    let mut lines = Vec::new();
    for table in tables {
        let issues = open_issues(table);
        if !issues.is_empty() {
            lines.extend(status_link(&table.review));
            lines.extend(issues);
            lines.push(String::new());
        }
    }
    without_last_blank(lines)
}

/// Returns a line for each issue of the review that needs the user, or that is ready to fix and has
/// no fixes.md row. Design-level issues come first, and then the order is by severity.
fn open_issues(table: &ReviewTables) -> Vec<String> {
    let mut statuses: HashMap<&str, &str> = HashMap::new();
    for row in &table.fixes {
        for id in row.get("ID").split(',') {
            statuses.entry(id.trim()).or_insert(row.get("Status"));
        }
    }
    let mut found = Vec::new();
    for row in &table.validation {
        let verdict = row.get("Verdict");
        let status = statuses.get(row.first_id()).copied();
        let shown = status
            .filter(|status| !status.is_empty())
            .unwrap_or(status_without_fix(verdict));
        if status_needs_user(shown) || (status.is_none() && is_ready(verdict)) {
            let severity = row.get("Severity");
            let line = format!(
                "- {} | {severity} | {shown} | {}",
                row.get("ID"),
                row.get("Title")
            );
            found.push(((!row.is_design_level(), rank(severity)), line));
        }
    }
    found.sort_by_key(|(key, _)| *key);
    found.into_iter().map(|(_, line)| line).collect()
}
