//! Reads report.md, which the deep-review skill writes.

use std::collections::HashMap;

use super::format::{
    Fence, die, escape, fence_closes, fence_opens, flat, or_dash, read_text, trim,
};
use crate::output::Exit;
use crate::paths;
use crate::text::{re, split_lines};

/// One issue of the report.
pub struct Section {
    pub ids: Vec<String>,
    pub title: String,
    /// Escaped for a table cell.
    pub severity: String,
    body: Vec<String>,
}

impl Section {
    /// Returns the text of the Location field. The field ends at the next field, or at a blank line
    /// after its first text.
    pub fn location(&self) -> String {
        let mut text = String::new();
        let mut inside = false;
        for line in &self.body {
            let mut line = line.as_str();
            if let Some(field) = re!(r"^(?:- )?\*\*([^*]+):\*\*(.*)").captures(line) {
                if !text.is_empty() {
                    break;
                }
                inside = &field[1] == "Location";
                line = field.get(2).map_or("", |rest| rest.as_str());
            } else if !text.is_empty() && trim(line).is_empty() {
                break;
            }
            let part = trim(line);
            if inside && !part.is_empty() {
                if !text.is_empty() {
                    text.push(' ');
                }
                text.push_str(part);
            }
        }
        text
    }
}

pub struct Report {
    folder: String,
    pub header: HashMap<String, String>,
    pub sections: Vec<Section>,
}

impl Report {
    pub fn read(folder: &str) -> Result<Report, Exit> {
        let path = paths::join(folder, "report.md");
        if !paths::is_file(&path) {
            return Err(die(format!(
                "no report.md in '{folder}'. Pass a review directory that deep-review made."
            )));
        }
        let mut report = Report {
            folder: folder.to_string(),
            header: HashMap::new(),
            sections: Vec::new(),
        };
        report.index(&split_lines(&read_text(&path)?))?;
        Ok(report)
    }

    fn index(&mut self, lines: &[&str]) -> Result<(), Exit> {
        let mut fence: Option<Fence> = None;
        let mut in_section = false;
        let mut in_header = true;
        for (index, line) in lines.iter().enumerate() {
            if let Some(open) = &fence {
                if fence_closes(line, open) {
                    fence = None;
                }
                continue;
            }
            fence = fence_opens(line);
            if fence.is_some() {
                continue;
            }
            let level = line.bytes().take_while(|byte| *byte == b'#').count();
            if level > 0 && line[level..].starts_with(' ') {
                if level > 1 {
                    in_header = false;
                } else if in_header && let Some(label) = line.strip_prefix("# Review:") {
                    self.add_header("Label", label);
                }
                if level <= 3 {
                    in_section = level == 3 && line.starts_with("### [");
                    if in_section {
                        self.add_section(index + 1, &line[4..])?;
                    }
                }
            } else if in_header {
                let field = re!(r"^- \*\*(Date|Target|Base|Spec|Plan):\*\*(.*)").captures(line);
                if let Some(field) = field {
                    self.add_header(&field[1], &field[2]);
                }
            } else if in_section && let Some(section) = self.sections.last_mut() {
                section.body.push(line.to_string());
                if section.severity.is_empty()
                    && let Some(severity) = line.strip_prefix("- **Severity:**")
                {
                    // A missing severity becomes a dash below, and the first line wins.
                    section.severity = or_dash(escape(&flat(severity)));
                }
            }
        }
        for section in &mut self.sections {
            section.severity = or_dash(std::mem::take(&mut section.severity));
        }
        Ok(())
    }

    fn add_header(&mut self, key: &str, value: &str) {
        self.header
            .entry(key.to_string())
            .or_insert_with(|| trim(value).to_string());
    }

    fn add_section(&mut self, line_number: usize, heading: &str) -> Result<(), Exit> {
        let mut rest = heading;
        let mut ids = Vec::new();
        while let Some(found) = re!(r"^\[([A-Z]+-[0-9]+)\]").captures(rest) {
            ids.push(found[1].to_string());
            rest = &rest[found[0].len()..];
            if !rest.starts_with(" [") {
                break;
            }
            rest = &rest[1..];
        }
        let title = trim(rest);
        if ids.is_empty()
            || !rest.starts_with([' ', '\t'])
            || title.is_empty()
            || title.starts_with(['[', '/', ',', ';', '&'])
        {
            return Err(die(format!(
                "the heading at line {line_number} of report.md is not in the form \"### [ID] \
                 [ID] title\", with each ID in its own brackets and one space between. Fix the \
                 heading, then run the command again."
            )));
        }
        self.sections.push(Section {
            ids,
            title: title.to_string(),
            severity: String::new(),
            body: Vec::new(),
        });
        Ok(())
    }

    /// Returns the commit under review.
    pub fn target(&self) -> Result<String, Exit> {
        let Some(value) = self.header.get("Target") else {
            return Err(die(
                "report.md has no '- **Target:**' header line. Reports from before review \
                 directories are not supported. Run deep-review again to make a new review.",
            ));
        };
        match re!(r" at `([0-9a-fA-F]{4,40})`$").captures(value) {
            Some(found) => Ok(found[1].to_string()),
            None => Err(die(format!(
                "the Target line of the report header is '{value}', which does not end with at \
                 `<short sha>`. Run deep-review again to make a new review."
            ))),
        }
    }

    /// Returns the path that the header's Spec or Plan line holds, or `None` for none.
    fn document(&self, key: &str) -> Result<Option<&str>, Exit> {
        let Some(value) = self.header.get(key).filter(|value| *value != "none") else {
            return Ok(None);
        };
        value
            .strip_prefix('`')
            .and_then(|rest| rest.strip_suffix('`'))
            .filter(|path| !path.is_empty() && !path.contains('`'))
            .map(Some)
            .ok_or_else(|| {
                die(format!(
                    "the {key} line of the report header is '{value}', but it must hold a path in \
                     backticks or the word none. Fix the line, then run the command again."
                ))
            })
    }

    /// Tells whether the report names a spec or a plan.
    pub fn cites(&self) -> Result<bool, Exit> {
        Ok(self.document("Spec")?.is_some() || self.document("Plan")?.is_some())
    }

    /// Returns the absolute path of the document that the Spec or Plan line names, or `none`.
    pub fn resolve(&self, key: &str) -> Result<String, Exit> {
        let Some(path) = self.document(key)? else {
            return Ok("none".to_string());
        };
        let full = paths::normalize(&paths::join(&self.folder, path));
        if paths::is_file(&full) {
            return Ok(full);
        }
        Err(die(format!(
            "the report header names the {} `{path}`, but '{full}' is not a file. Restore the \
             file, then run the command again.",
            key.to_lowercase()
        )))
    }
}
