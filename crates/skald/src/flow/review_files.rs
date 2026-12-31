//! Reads the review directories that the review skills write.

use std::collections::HashMap;
use std::io;

use super::log::table_lines;
use super::steps::LOOP_FLOOR;
use super::{Core, Flow, Walk, fail};
use crate::json::Json;
use crate::output::{Finished, capture};
use crate::paths;
use crate::text::{decode, number, re};
use crate::triage::{self, VERDICTS, design_level, is_ready, rank, status_without_fix};

pub fn is_below_major(severity: &str) -> bool {
    rank(severity) > rank(LOOP_FLOOR)
}

/// One row of a table in a review directory, by column name. A cell keeps its escaped pipes.
#[derive(Default)]
pub struct Cells(HashMap<String, String>);

impl Cells {
    pub fn get(&self, column: &str) -> &str {
        self.0.get(column).map_or("None", String::as_str)
    }

    /// Returns the reason that the row's entry gives for its status.
    pub fn reason(&self) -> &str {
        self.0.get("Reason").map_or("—", String::as_str)
    }

    pub fn first_id(&self) -> &str {
        self.get("ID").split(',').next().unwrap_or("").trim()
    }

    /// Tells whether the fix of a validation.md row departs from the spec or the plan, or is a
    /// design decision.
    pub fn is_design_level(&self) -> bool {
        design_level(self.get("Deviates"), self.get("Judgment"))
    }
}

/// Returns the lines of the review directory's file called `name`, or no line if it is missing.
pub fn review_lines(folder: &str, name: &str) -> Vec<String> {
    let bytes = std::fs::read(paths::os(&paths::join(folder, name)));
    bytes.map_or_else(
        |_| Vec::new(),
        |bytes| decode(&bytes).split('\n').map(str::to_string).collect(),
    )
}

/// Like triage, splits at each pipe that has no backslash before it, because triage escapes pipes
/// but not backslashes.
fn row_cells(line: &str) -> Vec<String> {
    let cells = triage::split_cells(line.trim_end());
    let last = cells.len().saturating_sub(1);
    cells[1.min(last)..last]
        .iter()
        .map(|cell| cell.trim().to_string())
        .collect()
}

fn table_rows(lines: &[String]) -> Vec<Cells> {
    let lines: Vec<&str> = lines.iter().map(String::as_str).collect();
    let Some(head) = lines.first().filter(|line| line.starts_with("| ID |")) else {
        return Vec::new();
    };
    let columns = row_cells(head);
    table_lines(&lines, 0)
        .map(|line| Cells(columns.iter().cloned().zip(row_cells(line)).collect()))
        .collect()
}

/// Returns the rows of the table that starts the review directory's file called `name`.
pub fn review_table(folder: &str, name: &str) -> Vec<Cells> {
    table_rows(&review_lines(folder, name))
}

/// Returns the rows of the review's fixes.md, each with the reason that its entry gives.
pub fn fix_rows(folder: &str) -> Vec<Cells> {
    let lines = review_lines(folder, "fixes.md");
    let mut reasons: HashMap<String, String> = HashMap::new();
    let mut id = None;
    for line in &lines {
        if let Some(heading) = re!(r"^### \[([A-Z]+-[0-9]+)\]").captures(line) {
            id = Some(heading[1].to_string());
        } else if let (Some(id), Some(reason)) = (&id, line.strip_prefix("- Reason: ")) {
            reasons.insert(id.clone(), reason.to_string());
        }
    }
    let mut rows = table_rows(&lines);
    for row in &mut rows {
        if let Some(reason) = reasons.get(row.first_id()) {
            row.0.insert("Reason".to_string(), reason.clone());
        }
    }
    rows
}

pub fn summary(folder: &str) -> Finished {
    let args = ["summary".to_string(), folder.to_string()];
    capture(|output| triage::run(&args, output))
}

/// Returns the first line of the summary that starts with `prefix`, or `None` when there is none or
/// the summary fails.
pub fn summary_line(folder: &str, prefix: &str) -> Option<String> {
    let result = summary(folder);
    if result.code != 0 {
        return None;
    }
    let mut lines = result.output.stdout.lines();
    lines
        .find(|line| line.starts_with(prefix))
        .map(str::to_string)
}

/// Returns the cells of each line under "Needs you:" in a summary: the ID, the severity, the
/// status, and the title.
pub fn needs_you(summary: &str) -> Vec<Vec<&str>> {
    summary
        .split('\n')
        .skip_while(|line| *line != "Needs you:")
        .skip(1)
        .map(|line| line.splitn(4, " | ").collect::<Vec<_>>())
        .filter(|cells| cells.len() == 4)
        .collect()
}

/// Returns the number of issues that a `Statuses: ` line counts as ready to fix.
pub fn ready_count(statuses: &str) -> u64 {
    let ready = |status: &str| {
        let mut verdicts = VERDICTS.into_iter();
        verdicts.any(|verdict| is_ready(verdict) && status_without_fix(verdict) == status)
    };
    re!(r"([0-9]+) ([a-z-]+)\b")
        .captures_iter(statuses)
        .filter(|found| ready(&found[2]))
        .map(|found| number(&found[1]))
        .sum()
}

/// Returns the count and the status of each unfinished status of a `Statuses: ` line.
pub fn unfinished(statuses: &str) -> Vec<(String, String)> {
    re!(r"([0-9]+) (queued|in-progress)\b")
        .captures_iter(statuses)
        .map(|found| (found[1].to_string(), found[2].to_string()))
        .collect()
}

/// Tells whether the fixes.md of the review has a fixed row of Major or higher severity.
pub fn fixed_major(folder: &str) -> bool {
    review_table(folder, "fixes.md")
        .iter()
        .any(|row| !is_below_major(row.get("Severity")) && row.get("Status") == "fixed")
}

/// Returns the distinct commands of the `- Tests:` lines of the review's fixes.md, in order. A
/// line's command is its text before the last " — ", without surrounding backticks.
pub fn review_tests(folder: &str) -> Vec<String> {
    let mut commands: Vec<String> = Vec::new();
    for line in review_lines(folder, "fixes.md") {
        let Some((text, _)) = line
            .strip_prefix("- Tests: ")
            .and_then(|text| text.rsplit_once(" — "))
        else {
            continue;
        };
        let command = text.trim().trim_matches('`').trim().to_string();
        if !command.is_empty() && command != "none" && !commands.contains(&command) {
            commands.push(command);
        }
    }
    commands
}

/// Returns the REVIEW value of the highest-numbered review directory of the label that holds
/// report.md, that no row records, and that is new to the run.
pub fn new_review<F: Flow>(run: &F, label: &str) -> Walk<Option<String>> {
    let core: &Core = run.core();
    let recorded: Vec<String> = core
        .log
        .rows
        .iter()
        .flat_map(|row| row.values("REVIEW"))
        .collect();
    let suffix = format!("-{label}");
    let mut found = Vec::new();
    let names = match paths::list(run.reviews()) {
        Ok(names) => names,
        Err(err) if err.kind() == io::ErrorKind::NotFound => Vec::new(),
        Err(err) => {
            return Err(fail(format!(
                "cannot list the reviews folder {}: {}.",
                run.reviews(),
                paths::reason(&err)
            )));
        }
    };
    for name in names {
        let Some(digits) = name.strip_suffix(&suffix) else {
            continue;
        };
        let is_number = !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit());
        if !is_number || number(digits) <= run.reviews_after() {
            continue;
        }
        let folder = paths::join(run.reviews(), &name);
        let relative = paths::relative(&folder, &core.log_dir);
        if !recorded.contains(&relative) && paths::is_file(&paths::join(&folder, "report.md")) {
            found.push((number(digits), relative));
        }
    }
    Ok(found.into_iter().max().map(|(_, relative)| relative))
}

/// Returns the cost in the child's JSON result at `path`, or `unknown` when the file holds no
/// usable cost, as after a child that was killed.
pub fn child_cost(path: &str) -> String {
    let cost = std::fs::read(paths::os(path))
        .ok()
        .and_then(|bytes| Json::parse(&String::from_utf8(bytes).ok()?))
        .and_then(|result| match result.get("total_cost_usd") {
            Some(Json::Number(cost)) if cost.is_finite() && *cost >= 0.0 => Some(*cost),
            _ => None,
        });
    cost.map_or("unknown".to_string(), |cost| format!("{cost:.4}"))
}
