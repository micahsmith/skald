//! The files that hold one table row and one entry per issue, and the return files that change
//! them.

use std::collections::{BTreeSet, HashMap, HashSet};

use super::format::{
    code_spans, die, find_ids, flat, keyword, read_bytes, read_text, save, split_ids, split_row,
    trim, unescape,
};
use super::git::real_path;
use super::status::{first_id, render_status};
use crate::output::{Exit, Output};
use crate::paths;
use crate::text::{decode, re, split_lines};

const RETURN_KEYS: [&str; 16] = [
    "ID",
    "VERDICT",
    "JUDGMENT",
    "RISK",
    "FOOTPRINT",
    "GROUP",
    "REASON",
    "FIX",
    "OPTIONS",
    "RECOMMEND",
    "DEVIATES",
    "STATUS",
    "FILES",
    "TESTS",
    "NEEDS",
    "NOTE",
];

/// The keys and values of one issue in a return file.
#[derive(Default)]
pub struct Block(HashMap<String, String>);

impl Block {
    pub fn has(&self, key: &str) -> bool {
        self.0.contains_key(key)
    }

    pub fn get(&self, key: &str) -> &str {
        self.0.get(key).map_or("", String::as_str)
    }

    pub fn keyword(&self, key: &str) -> String {
        keyword(self.get(key))
    }

    pub fn flat(&self, key: &str) -> String {
        flat(self.get(key))
    }
}

/// A return file that a subagent wrote.
pub struct Return {
    path: String,
    pub bad: bool,
    pub blocks: Vec<Block>,
}

impl Return {
    pub fn read(path: &str, output: &mut Output) -> Result<Return, Exit> {
        let mut ret = Return {
            path: path.to_string(),
            bad: false,
            blocks: Vec::new(),
        };
        let mut key = String::new();
        for line in split_lines(&read_text(path)?) {
            if re!(r"^[ \t]*(```|~~~)").is_match(line) {
                continue;
            }
            if let Some(found) = re!(r"^([A-Z]+):").captures(line) {
                if !RETURN_KEYS.contains(&&found[1]) {
                    let message = format!(
                        "unknown key {}: in the return block. Use only the keys in the return \
                         format.",
                        &found[1]
                    );
                    ret.reject(output, message);
                    continue;
                }
                key = found[1].to_string();
                if key == "ID" || ret.blocks.is_empty() {
                    ret.blocks.push(Block::default());
                }
                let value = trim(&line[found[0].len()..]).to_string();
                if let Some(block) = ret.blocks.last_mut() {
                    block.0.insert(key.clone(), value);
                }
            } else if !trim(line).is_empty()
                && let Some(value) = ret
                    .blocks
                    .last_mut()
                    .and_then(|block| block.0.get_mut(&key))
            {
                if !value.is_empty() {
                    value.push(if key == "OPTIONS" { '\n' } else { ' ' });
                }
                value.push_str(trim(line));
            }
        }
        Ok(ret)
    }

    pub fn reject(&mut self, output: &mut Output, message: impl AsRef<str>) {
        output.warn(format!("ERROR: {}: {}", self.path, message.as_ref()));
        self.bad = true;
    }
}

pub struct Row {
    columns: &'static [&'static str],
    cells: Vec<String>,
}

impl Row {
    fn index(&self, column: &str) -> usize {
        self.columns
            .iter()
            .position(|name| *name == column)
            .expect("the table has the column")
    }

    pub fn get(&self, column: &str) -> &str {
        &self.cells[self.index(column)]
    }

    pub fn set(&mut self, column: &str, value: impl Into<String>) {
        let index = self.index(column);
        self.cells[index] = value.into();
    }

    pub fn text(&self) -> String {
        format!("| {} |", self.cells.join(" | "))
    }

    pub fn anchor(&self) -> String {
        first_id(self.get("id")).to_lowercase()
    }

    pub fn heading(&self) -> String {
        let ids: Vec<String> = split_ids(self.get("id"))
            .iter()
            .map(|id| format!("[{id}]"))
            .collect();
        format!("### {} {}", ids.join(" "), unescape(self.get("title")))
    }

    /// Returns the paths of the Files Touched cell, relative to the repository root.
    pub fn files(&self) -> Result<BTreeSet<String>, Exit> {
        code_spans(&unescape(self.get("files")))
            .iter()
            .map(|path| real_path(path))
            .collect()
    }
}

/// The form of one of the two files.
pub struct Form {
    pub name: &'static str,
    pub columns: &'static [&'static str],
    pub header: &'static str,
    /// What to do when the file is missing.
    pub missing: &'static str,
    /// What to do when an issue has no row.
    pub add_rows: &'static str,
}

/// A file that starts with a table with one row per issue, and then holds one entry per row.
pub struct Table {
    path: String,
    form: &'static Form,
    /// The bytes that the file held, or `None` for a new file.
    pub raw: Option<Vec<u8>>,
    pub rows: Vec<Row>,
    row_of: HashMap<String, usize>,
    /// The lines after each anchor, in file order.
    entries: Vec<(String, Vec<String>)>,
    entry_of: HashMap<String, usize>,
}

impl Table {
    pub fn open(folder: &str, form: &'static Form) -> Result<Table, Exit> {
        let mut table = Table {
            path: paths::join(folder, form.name),
            form,
            raw: None,
            rows: Vec::new(),
            row_of: HashMap::new(),
            entries: Vec::new(),
            entry_of: HashMap::new(),
        };
        if paths::is_present(&table.path) {
            let raw = read_bytes(&table.path)?;
            table.parse(&split_lines(&decode(&raw)))?;
            table.raw = Some(raw);
        }
        Ok(table)
    }

    pub fn require(folder: &str, form: &'static Form) -> Result<Table, Exit> {
        let table = Table::open(folder, form)?;
        if table.raw.is_none() {
            return Err(die(format!(
                "no {} in '{folder}'. {}",
                form.name, form.missing
            )));
        }
        Ok(table)
    }

    fn parse(&mut self, lines: &[&str]) -> Result<(), Exit> {
        let header = self.form.header;
        if lines.first().map(|line| trim(line)) != Some(header) {
            return Err(die(format!(
                "'{}' does not start with the table header. Restore the line '{header}', then run \
                 the command again.",
                self.path
            )));
        }
        let mut index = 2;
        while let Some(line) = lines.get(index).filter(|line| line.starts_with('|')) {
            self.add_row_at(index + 1, split_row(line))?;
            index += 1;
        }
        let mut current: Option<usize> = None;
        for line in lines.iter().skip(index) {
            if let Some(found) = re!(r#"^<a id="([^"]+)"></a>$"#).captures(trim(line)) {
                current = Some(self.set_entry(&found[1], Vec::new()));
            } else if let Some(entry) = current {
                self.entries[entry].1.push(line.to_string());
            }
        }
        for (_, body) in &mut self.entries {
            while body.last().is_some_and(|line| trim(line).is_empty()) {
                body.pop();
            }
        }
        Ok(())
    }

    fn add_row_at(&mut self, line_number: usize, cells: Vec<String>) -> Result<usize, Exit> {
        let columns = self.form.columns;
        if cells.len() != columns.len() {
            return Err(die(format!(
                "the row at line {line_number} of '{}' has {} cells, but the table has {} \
                 columns. Fix the row, then run the command again.",
                self.path,
                cells.len(),
                columns.len()
            )));
        }
        let index = self.rows.len();
        for part in split_ids(&cells[0]) {
            if find_ids(part) != [part] {
                return Err(die(format!(
                    "the ID cell of the row at line {line_number} of '{}' holds \"{part}\", which \
                     is not an ID. Fix the row, then run the command again.",
                    self.path
                )));
            }
            self.row_of.insert(part.to_string(), index);
        }
        self.rows.push(Row { columns, cells });
        Ok(index)
    }

    pub fn add_row(&mut self, cells: Vec<String>) -> Result<usize, Exit> {
        self.add_row_at(self.rows.len() + 3, cells)
    }

    fn render(&self) -> String {
        let mut lines = vec![
            self.form.header.to_string(),
            format!("|{}", " --- |".repeat(self.form.columns.len())),
        ];
        lines.extend(self.rows.iter().map(Row::text));
        let anchors: Vec<String> = self.rows.iter().map(Row::anchor).collect();
        let in_table = anchors.iter().filter_map(|anchor| self.entry(anchor));
        let listed: HashSet<&str> = anchors.iter().map(String::as_str).collect();
        let others = self
            .entries
            .iter()
            .filter(|(anchor, _)| !listed.contains(anchor.as_str()));
        for (anchor, body) in in_table.chain(others) {
            lines.push(String::new());
            lines.push(format!("<a id=\"{anchor}\"></a>"));
            lines.extend(body.iter().cloned());
        }
        lines.push(String::new());
        lines.join("\n")
    }

    pub fn save(&self) -> Result<(), Exit> {
        if self.save_without_status()? {
            render_status(paths::dirname(&self.path))?;
        }
        Ok(())
    }

    /// Returns whether the file changed. The caller renders status.md.
    pub fn save_without_status(&self) -> Result<bool, Exit> {
        save(&self.path, &self.render(), self.raw.as_deref())
    }

    pub fn index_of(&self, id: &str) -> Option<usize> {
        self.row_of.get(id).copied()
    }

    pub fn row(&self, id: &str) -> Option<&Row> {
        self.index_of(id).map(|index| &self.rows[index])
    }

    /// Returns the row of the first ID that has one.
    pub fn row_of_any(&self, ids: &[String]) -> Option<&Row> {
        ids.iter().find_map(|id| self.row(id))
    }

    fn entry(&self, anchor: &str) -> Option<&(String, Vec<String>)> {
        self.entry_of.get(anchor).map(|index| &self.entries[*index])
    }

    pub fn has_entry(&self, anchor: &str) -> bool {
        self.entry(anchor).is_some()
    }

    /// Returns the lines of the row's entry, or its heading when it has no entry.
    pub fn entry_lines(&self, row: usize) -> Vec<String> {
        let row = &self.rows[row];
        self.entry(&row.anchor())
            .map_or_else(|| vec![row.heading()], |(_, body)| body.clone())
    }

    /// Replaces the entry of `anchor` in its place, or appends it. Returns its index.
    fn set_entry(&mut self, anchor: &str, body: Vec<String>) -> usize {
        match self.entry_of.get(anchor).copied() {
            Some(index) => {
                self.entries[index].1 = body;
                index
            }
            None => {
                let index = self.entries.len();
                self.entries.push((anchor.to_string(), body));
                self.entry_of.insert(anchor.to_string(), index);
                index
            }
        }
    }

    pub fn set_entry_lines(&mut self, row: usize, body: Vec<String>) {
        let anchor = self.rows[row].anchor();
        self.set_entry(&anchor, body);
    }

    /// Returns the text after `- <key>: ` in each line of the entry of the row that holds `id`.
    pub fn values(&self, id: &str, key: &str) -> Vec<&str> {
        let prefix = format!("- {key}: ");
        self.row(id)
            .and_then(|row| self.entry(&row.anchor()))
            .map(|(_, body)| {
                body.iter()
                    .filter_map(|line| line.strip_prefix(&prefix))
                    .collect()
            })
            .unwrap_or_default()
    }

    pub fn value(&self, id: &str, key: &str) -> &str {
        self.values(id, key).first().copied().unwrap_or("")
    }

    /// Rejects a return file whose blocks do not match the rows that its name lists.
    fn check_rows(&self, ret: &mut Return, output: &mut Output) {
        let name = paths::basename(&ret.path);
        let name = name.strip_suffix(".txt").unwrap_or(name).to_string();
        let mut named = BTreeSet::new();
        for part in name.split('+') {
            let Some(row) = self.index_of(part) else {
                let message = format!(
                    "the file name names {part}, which has no row in {}.",
                    self.form.name
                );
                ret.reject(output, message);
                return;
            };
            named.insert(row);
        }
        let mut got = BTreeSet::new();
        for index in 0..ret.blocks.len() {
            let number = index + 1;
            let rows: BTreeSet<usize> = find_ids(ret.blocks[index].get("ID"))
                .into_iter()
                .filter_map(|id| self.index_of(id))
                .collect();
            if rows.len() > 1 {
                let message = format!(
                    "block {number} has an ID: line that spans more than one row. Write one block \
                     per row."
                );
                ret.reject(output, message);
                return;
            }
            if rows.iter().any(|row| !got.insert(*row)) {
                let message = format!(
                    "block {number} repeats a row that an earlier block covers. Write one block \
                     per row."
                );
                ret.reject(output, message);
                return;
            }
        }
        if !got.is_subset(&named) {
            ret.reject(
                output,
                "the file holds a block for a row that its name does not list.",
            );
        } else if got != named {
            ret.reject(
                output,
                "the file holds no block for a row that its name lists.",
            );
        }
    }
}

/// One of the two files, with the rules for the returns that change it.
pub trait Document {
    /// What the rules need beside the file.
    type Context;

    fn table(&self) -> &Table;

    /// Rejects a block that breaks a rule of the file.
    fn check(
        &self,
        ret: &mut Return,
        block: usize,
        id: &str,
        context: &Self::Context,
        output: &mut Output,
    );

    fn apply(&mut self, block: &Block, id: &str, context: &Self::Context, output: &mut Output);

    /// Records every block of the return, or none when the return is rejected.
    fn ingest(&mut self, ret: &mut Return, context: &Self::Context, output: &mut Output) {
        let mut ids = Vec::new();
        for index in 0..ret.blocks.len() {
            let id = find_ids(ret.blocks[index].get("ID"))
                .first()
                .map_or(String::new(), |id| id.to_string());
            if id.is_empty() {
                ret.reject(output, format!("block {} has no ID.", index + 1));
            } else if self.table().row(&id).is_none() {
                let form = self.table().form;
                let message = format!("{id} has no row in {}. {}", form.name, form.add_rows);
                ret.reject(output, message);
            } else {
                self.check(ret, index, &id, context, output);
            }
            ids.push(id);
        }
        if ret.bad {
            return;
        }
        self.table().check_rows(ret, output);
        if ret.bad {
            return;
        }
        for (block, id) in ret.blocks.iter().zip(&ids) {
            self.apply(block, id, context, output);
        }
    }

    fn save(&self) -> Result<(), Exit> {
        self.table().save()
    }

    fn save_without_status(&self) -> Result<bool, Exit> {
        self.table().save_without_status()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns the keys of the first code block under "## Return Format".
    fn template_keys(text: &str) -> impl Iterator<Item = &str> {
        let format = text
            .lines()
            .skip_while(|line| !line.starts_with("## Return Format"));
        let block = format.skip_while(|line| !line.starts_with("```")).skip(1);
        block
            .take_while(|line| !line.starts_with("```"))
            .filter_map(|line| Some(re!(r"^([A-Z]+):").captures(line)?.get(1)?.as_str()))
    }

    #[test]
    fn return_keys_are_the_keys_of_the_return_formats() {
        let validator = include_str!("../../../../skills/validate-review/VALIDATOR.md");
        let fixer = include_str!("../../../../skills/fix-review/FIXER.md");
        let templates: BTreeSet<&str> = template_keys(validator)
            .chain(template_keys(fixer))
            .collect();
        assert_eq!(templates, BTreeSet::from(RETURN_KEYS));
    }
}
