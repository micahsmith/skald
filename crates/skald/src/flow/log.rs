use std::fs::{self, File};
use std::io::{ErrorKind, Write};

use super::{Walk, fail};
use crate::paths;
use crate::text::{decode, encode, number, re};

const STEP_HEAD: &str = "| Step | Attempt | Result | Commit | Detail |";
const HASH_HEAD: &str = "| Entry | Hash |";
pub const BATCH_HEADING: &str = "## Final Batch";

/// One row of the step table.
pub struct Row {
    pub step: String,
    pub attempt: usize,
    pub result: String,
    pub commit: String,
    /// The `KEY: value` lines, unescaped.
    pub detail: String,
}

impl Row {
    pub fn new(step: &str, attempt: usize, result: &str) -> Row {
        Row {
            step: step.to_string(),
            attempt,
            result: result.to_string(),
            commit: String::new(),
            detail: String::new(),
        }
    }

    pub fn with_detail(mut self, detail: String) -> Row {
        self.detail = detail;
        self
    }

    pub fn values(&self, key: &str) -> Vec<String> {
        detail_pairs(&self.detail)
            .into_iter()
            .filter(|(name, _)| *name == key)
            .map(|(_, value)| value.to_string())
            .collect()
    }

    pub fn value(&self, key: &str) -> String {
        self.values(key).into_iter().next().unwrap_or_default()
    }

    fn render(&self) -> String {
        let attempt = self.attempt.to_string();
        let detail = escape(&self.detail);
        let cells = [&self.step, &attempt, &self.result, &self.commit, &detail].map(|cell| {
            if cell.is_empty() {
                " ".to_string()
            } else {
                format!(" {cell} ")
            }
        });
        format!("|{}|", cells.join("|"))
    }
}

/// Returns the key and the value of a `KEY: value` line.
pub fn detail_pair(line: &str) -> Option<(&str, &str)> {
    let found = re!(r"^([A-Z][A-Z_]*):( |$)").captures(line)?;
    let key = &line[..found[1].len()];
    Some((key, &line[found[0].len()..]))
}

pub fn detail_pairs(detail: &str) -> Vec<(&str, &str)> {
    detail.split('\n').filter_map(detail_pair).collect()
}

fn escape(text: &str) -> String {
    text.replace('\\', "\\\\")
        .replace('|', "\\|")
        .replace('\n', "\\n")
}

fn unescape(cell: &str) -> String {
    let mut out = String::with_capacity(cell.len());
    let mut chars = cell.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
        } else if let Some(next) = chars.next() {
            out.push(if next == 'n' { '\n' } else { next });
        } else {
            out.push(c);
        }
    }
    out
}

/// Returns the cells of a table row. A backslash escapes the character after it, so an escaped pipe
/// stays inside its cell.
fn split_row(line: &str) -> Vec<&str> {
    let bytes = line.as_bytes();
    let mut cells = Vec::new();
    let mut start = 1;
    let mut index = 1;
    while index < bytes.len() {
        match bytes[index] {
            b'\\' => index += 1,
            b'|' => {
                cells.push(&line[start..index]);
                start = index + 1;
            }
            _ => {}
        }
        index += 1;
    }
    cells
}

/// Returns the row that a line of the step table holds.
fn parse_row(line: &str) -> Option<Row> {
    let cells = split_row(line.trim_end());
    let attempt = cells.get(1).map_or("", |cell| cell.trim());
    let is_number = !attempt.is_empty() && attempt.bytes().all(|b| b.is_ascii_digit());
    if cells.len() < 5 || !is_number {
        return None;
    }
    // A cell carries one space on each side, and any other space belongs to the detail.
    let detail = cells[4..].join("|");
    let detail = detail.strip_prefix(' ').unwrap_or(&detail);
    Some(Row {
        step: cells[0].trim().to_string(),
        attempt: number(attempt) as usize,
        result: cells[2].trim().to_string(),
        commit: cells[3].trim().to_string(),
        detail: unescape(detail.strip_suffix(' ').unwrap_or(detail)),
    })
}

/// Returns the body rows of the table whose head is at index `head`.
pub fn table_lines<'a>(lines: &'a [&'a str], head: usize) -> impl Iterator<Item = &'a str> {
    let body = lines.iter().skip(head + 2).copied();
    body.take_while(|line| line.starts_with('|'))
}

pub struct Log {
    pub path: String,
    /// The text before the colon of the title line.
    prefix: &'static str,
    /// The header labels in the order to write them.
    order: &'static [&'static str],
    pub title: String,
    header: Vec<(String, String)>,
    pub rows: Vec<Row>,
    /// `None` for a log without a Hashes section.
    pub hashes: Option<Vec<(String, String)>>,
    pub batch: String,
}

impl Log {
    pub fn new(
        path: String,
        prefix: &'static str,
        order: &'static [&'static str],
        title: &str,
    ) -> Log {
        Log {
            path,
            prefix,
            order,
            title: title.to_string(),
            header: Vec::new(),
            rows: Vec::new(),
            hashes: None,
            batch: String::new(),
        }
    }

    pub fn header(&self, label: &str) -> Option<&str> {
        let found = self.header.iter().find(|(name, _)| name == label);
        found.map(|(_, value)| value.as_str())
    }

    pub fn set_header(&mut self, label: &str, value: impl Into<String>) {
        match self.header.iter_mut().find(|(name, _)| name == label) {
            Some((_, old)) => *old = value.into(),
            None => self.header.push((label.to_string(), value.into())),
        }
    }

    fn render(&self) -> String {
        let mut header: Vec<&(String, String)> = self.header.iter().collect();
        header.sort_by_key(|(label, _)| {
            let position = self.order.iter().position(|known| known == label);
            position.unwrap_or(self.order.len())
        });
        let mut lines = vec![format!("# {}: {}", self.prefix, self.title), String::new()];
        lines.extend(
            header
                .iter()
                .map(|(label, value)| format!("- **{label}:** {value}")),
        );
        lines.extend([
            String::new(),
            STEP_HEAD.to_string(),
            "| --- | --- | --- | --- | --- |".to_string(),
        ]);
        lines.extend(self.rows.iter().map(Row::render));
        if let Some(hashes) = &self.hashes {
            lines.extend(["", "## Hashes", "", HASH_HEAD, "| --- | --- |"].map(String::from));
            lines.extend(
                hashes
                    .iter()
                    .map(|(name, digest)| format!("| {name} | `{digest}` |")),
            );
        }
        lines.extend([String::new(), BATCH_HEADING.to_string()]);
        format!("{}\n{}", lines.join("\n"), self.batch)
    }

    /// Replaces the log in one step, so that a killed command leaves the old log or the new.
    pub fn write(&self) -> Walk<()> {
        let folder = paths::dirname(&self.path);
        let name = paths::basename(&self.path);
        let temporary = paths::os(&paths::join(folder, &format!(".{name}.tmp")));
        // A repository can plant a symlink at this name, and `create_new` refuses to follow one.
        let removed = match fs::remove_file(&temporary) {
            Err(err) if err.kind() != ErrorKind::NotFound => Err(err),
            _ => Ok(()),
        };
        removed
            .and_then(|()| File::create_new(&temporary))
            .and_then(|mut file| file.write_all(&encode(&self.render())))
            .and_then(|()| fs::rename(&temporary, paths::os(&self.path)))
            .map_err(|err| {
                fail(format!(
                    "cannot write the run log {}: {}. Check that its folder is writable.",
                    self.path,
                    paths::reason(&err)
                ))
            })
    }

    /// Reads the run log at `path`, whose title line starts with `# <prefix>: `. `command` names
    /// the writer of the log in error messages.
    pub fn read(
        path: &str,
        prefix: &'static str,
        order: &'static [&'static str],
        command: &str,
    ) -> Walk<Log> {
        let bytes = fs::read(paths::os(path)).map_err(|err| {
            fail(format!(
                "cannot read the run log {path}: {}. Pass the RUN_LOG path that {command} printed.",
                paths::reason(&err)
            ))
        })?;
        let text = decode(&bytes);
        let lines: Vec<&str> = text.split('\n').collect();
        let title = lines[0].strip_prefix(&format!("# {prefix}: "));
        let head = lines.iter().position(|line| *line == STEP_HEAD);
        let (Some(title), Some(head), true) = (title, head, lines.contains(&BATCH_HEADING)) else {
            return Err(fail(format!(
                "{path} is not a run log that {command} wrote. Pass the RUN_LOG path that \
                 {command} printed."
            )));
        };
        let mut log = Log::new(path.to_string(), prefix, order, title);
        for line in lines.iter().take(head).skip(1) {
            if let Some(found) = re!(r"^- \*\*([A-Za-z ]+):\*\* (.*)$").captures(line) {
                log.set_header(&found[1], &found[2]);
            }
        }
        for line in table_lines(&lines, head) {
            let Some(row) = parse_row(line) else {
                continue;
            };
            let is_hash = |byte: u8| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte);
            if !row.commit.bytes().all(is_hash) {
                return Err(fail(format!(
                    "the run log {path} holds a Commit cell that is not a commit hash. Restore \
                     the value that {command} wrote."
                )));
            }
            log.rows.push(row);
        }
        if let Some(head) = lines.iter().position(|line| *line == HASH_HEAD) {
            let rows = table_lines(&lines, head).filter_map(|line| {
                let mut cells = line.trim().trim_matches('|').split('|').map(str::trim);
                match (cells.next(), cells.next(), cells.next()) {
                    (Some(name), Some(digest), None) => {
                        Some((name.to_string(), digest.trim_matches('`').to_string()))
                    }
                    _ => None,
                }
            });
            log.hashes = Some(rows.collect());
        }
        if let Some((_, batch)) = text.split_once(&format!("\n{BATCH_HEADING}\n")) {
            log.batch = batch.to_string();
        }
        Ok(log)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_row_survives_a_round_trip() {
        for detail in [
            "",
            "KEY: a | b\\",
            "KEY: \\n\nNEXT: x\\|y",
            "KEY:  two spaces ",
        ] {
            let row = Row::new("s", 2, "ok").with_detail(detail.to_string());
            let line = row.render();
            assert_eq!(split_row(&line).len(), 5, "{line}");
            let read = parse_row(&line).expect(&line);
            assert_eq!(read.detail, detail, "{line}");
        }
    }
}
