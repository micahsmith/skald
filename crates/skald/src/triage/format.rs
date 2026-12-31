//! The text formats of report.md, validation.md, fixes.md, and the return files.

use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, chown};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};

use super::SEVERITIES;
use crate::output::Exit;
use crate::paths;
use crate::text::{decode, encode, number, re};

pub fn die(message: impl AsRef<str>) -> Exit {
    Exit::error(1, message)
}

pub fn trim(text: &str) -> &str {
    text.trim_matches([' ', '\t', '\r'])
}

/// Joins the lines of `text` with spaces.
pub fn flat(text: &str) -> String {
    trim(&re!(r"[\r\n]+").replace_all(text, " ")).to_string()
}

pub fn escape(text: &str) -> String {
    text.replace('|', "\\|")
}

pub fn unescape(text: &str) -> String {
    text.replace("\\|", "|")
}

pub fn or_dash(text: String) -> String {
    if text.is_empty() {
        "—".to_string()
    } else {
        text
    }
}

pub fn strip_controls(text: &str) -> String {
    text.chars()
        .filter(|c| !c.is_ascii_control() || matches!(c, '\t' | '\n' | '\r'))
        .collect()
}

pub fn read_bytes(path: &str) -> Result<Vec<u8>, Exit> {
    fs::read(paths::os(path)).map_err(|err| {
        die(format!(
            "cannot read '{path}': {}. Check that the file is readable.",
            paths::reason(&err)
        ))
    })
}

pub fn read_text(path: &str) -> Result<String, Exit> {
    Ok(strip_controls(&decode(&read_bytes(path)?)))
}

pub fn read_stdin() -> Result<String, Exit> {
    let mut bytes = Vec::new();
    std::io::stdin()
        .read_to_end(&mut bytes)
        .map_err(|err| die(format!("cannot read stdin: {}.", paths::reason(&err))))?;
    Ok(strip_controls(&decode(&bytes))
        .trim_end_matches('\n')
        .to_string())
}

/// Replaces the file at `path` in one step, unless `text` equals `old`, the bytes that it holds.
/// Keeps the mode and the group of the old file. Returns whether it wrote.
pub fn save(path: &str, text: &str, old: Option<&[u8]>) -> Result<bool, Exit> {
    static COUNT: AtomicU64 = AtomicU64::new(0);
    let data = encode(text);
    if old == Some(data.as_slice()) {
        return Ok(false);
    }
    let (temporary, mut file) = loop {
        let count = COUNT.fetch_add(1, Ordering::Relaxed);
        let temporary = paths::os(&format!("{path}.{}-{count}", process::id()));
        let opened = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(if old.is_some() { 0o600 } else { 0o666 })
            .open(&temporary);
        match opened {
            Ok(file) => break (temporary, file),
            // A killed run can leave this name behind, and process IDs repeat.
            Err(err) if err.kind() == ErrorKind::AlreadyExists => {}
            Err(_) => {
                return Err(die(format!(
                    "cannot create a temporary file next to '{path}'. Check that its folder is \
                     writable."
                )));
            }
        }
    };
    let target = paths::os(path);
    let replaced = file.write_all(&data).and_then(|()| {
        if old.is_some() {
            let metadata = fs::metadata(&target)?;
            // Only an owner who belongs to the group can keep it, so a failure is not an error.
            let _ = chown(&temporary, None, Some(metadata.gid()));
            fs::set_permissions(&temporary, metadata.permissions())?;
        }
        fs::rename(&temporary, &target)
    });
    replaced.map_err(|err| {
        let _ = fs::remove_file(&temporary);
        die(format!(
            "cannot replace '{path}': {}. Check that its folder is writable.",
            paths::reason(&err)
        ))
    })?;
    Ok(true)
}

/// Splits at each pipe that has no backslash before it.
pub fn split_cells(line: &str) -> Vec<&str> {
    let mut cells = Vec::new();
    let mut start = 0;
    let bytes = line.as_bytes();
    for (index, byte) in bytes.iter().enumerate() {
        if *byte == b'|' && (index == 0 || bytes[index - 1] != b'\\') {
            cells.push(&line[start..index]);
            start = index + 1;
        }
    }
    cells.push(&line[start..]);
    cells
}

pub fn split_row(line: &str) -> Vec<String> {
    let line = trim(line);
    let line = line.strip_prefix('|').unwrap_or(line);
    let line = match line.strip_suffix('|') {
        Some(rest) if !rest.is_empty() && !rest.ends_with('\\') => rest,
        _ => line,
    };
    split_cells(line)
        .into_iter()
        .map(|cell| trim(cell).to_string())
        .collect()
}

/// Returns the end of a run of line numbers that starts at `start`, where a digit MUST come first.
fn number_run(text: &str, start: usize) -> Option<usize> {
    let rest = &text[start..];
    if !rest.starts_with(|c: char| c.is_ascii_digit()) {
        return None;
    }
    let in_run =
        |c: char| c.is_ascii_digit() || matches!(c, '-' | ':' | ' ' | '–' | '\t' | '\u{a0}');
    let length = rest.find(|c| !in_run(c)).unwrap_or(rest.len());
    Some(start + length)
}

/// Removes the line numbers after each path, such as `:5, 7-9`. A number after a comma counts as a
/// line number only when it ends its entry, so `2fa.py` stays a path.
pub fn strip_line_numbers(text: &str) -> String {
    let ends_entry = |end: usize| end == text.len() || text[end..].starts_with(',');
    let mut out = String::new();
    let mut copied = 0;
    let mut search = 0;
    while let Some(colon) = text[search..].find(':').map(|index| search + index) {
        search = colon + 1;
        let Some(mut end) = number_run(text, colon + 1).filter(|end| ends_entry(*end)) else {
            continue;
        };
        while let Some(rest) = text[end..].strip_prefix(',') {
            let next = text.len() - rest.trim_start().len();
            match number_run(text, next).filter(|end| ends_entry(*end)) {
                Some(longer) => end = longer,
                None => break,
            }
        }
        out.push_str(&text[copied..colon]);
        copied = end;
        search = end;
    }
    out.push_str(&text[copied..]);
    out
}

/// Returns the comma-separated paths of `value`, each in backticks and without its line numbers.
pub fn normalize_paths(value: &str) -> String {
    if trim(value).to_lowercase() == "none" {
        return String::new();
    }
    let mut out = Vec::new();
    for path in strip_line_numbers(&value.replace('`', "")).split(',') {
        let mut path = trim(path);
        while let Some(rest) = path.strip_prefix("./") {
            path = rest;
        }
        if !path.is_empty() {
            out.push(format!("`{path}`"));
        }
    }
    out.join(", ")
}

pub fn code_spans(cell: &str) -> Vec<String> {
    re!(r"`([^`]+)`")
        .captures_iter(cell)
        .map(|span| span[1].to_string())
        .collect()
}

/// Returns the paths in the backticks of `cell`, each once.
pub fn union_files(cell: &str) -> String {
    let mut paths: Vec<String> = Vec::new();
    for path in code_spans(cell) {
        let path = format!("`{path}`");
        if !paths.contains(&path) {
            paths.push(path);
        }
    }
    paths.join(", ")
}

/// Returns the first entry of `value` that is not one path relative to the repository root.
pub fn bad_path(value: &str) -> Option<String> {
    code_spans(&normalize_paths(value))
        .into_iter()
        .find(|path| path.starts_with('/') || path.contains([' ', '\t']))
}

/// Returns each issue ID in `text`. An ID never starts inside a word in capitals.
pub fn find_ids(text: &str) -> Vec<&str> {
    let bytes = text.as_bytes();
    let run = |start: usize, test: fn(&u8) -> bool| {
        start + bytes[start..].iter().take_while(|byte| test(byte)).count()
    };
    let mut ids = Vec::new();
    let mut index = 0;
    while index < bytes.len() {
        let letters = run(index, u8::is_ascii_uppercase);
        if letters == index {
            index += 1;
            continue;
        }
        let mut end = letters;
        if bytes.get(letters) == Some(&b'-') {
            let digits = run(letters + 1, u8::is_ascii_digit);
            if digits > letters + 1 {
                ids.push(&text[index..digits]);
                end = digits;
            }
        }
        index = end;
    }
    ids
}

pub fn split_ids(cell: &str) -> Vec<&str> {
    cell.split(',').map(trim).collect()
}

/// Returns the IDs in `text` that the cell `own` lacks, each once.
pub fn other_ids(text: &str, own: &str) -> String {
    let mut seen = split_ids(own);
    let mut out = Vec::new();
    for id in find_ids(text) {
        if !seen.contains(&id) {
            seen.push(id);
            out.push(id);
        }
    }
    out.join(", ")
}

pub fn format_options(text: &str) -> String {
    let mut out = Vec::new();
    for line in text.split('\n') {
        let line = re!(r"^[-*][ \t]+").replace(trim(line), "").into_owned();
        if line.is_empty() {
            continue;
        }
        if re!(r"^[A-Z][.)]").is_match(&line) {
            out.push(format!("({}) {}", &line[..1], trim(&line[2..])));
        } else {
            out.push(line);
        }
    }
    out.join(" ")
}

pub fn has_option(text: &str, letter: &str) -> bool {
    re!(r"(?m)^[ \t]*(?:[-*][ \t]+)?\(?([A-Z])[.)]")
        .captures_iter(text)
        .any(|option| &option[1] == letter)
}

/// Returns the option letter that starts `text`, or an empty text.
pub fn recommended_letter(text: &str) -> &str {
    let text = text.strip_prefix('(').unwrap_or(text);
    let mut chars = text.chars();
    let starts = chars.next().is_some_and(|c| c.is_ascii_uppercase());
    if starts && !chars.next().is_some_and(|c| c.is_ascii_alphabetic()) {
        &text[..1]
    } else {
        ""
    }
}

pub struct Fence {
    char: u8,
    indent: usize,
    length: usize,
}

fn fence_marker(line: &str) -> Option<Fence> {
    let indent = line.len() - line.trim_start_matches([' ', '\t']).len();
    let rest = &line.as_bytes()[indent..];
    let char = *rest.first().filter(|byte| matches!(byte, b'`' | b'~'))?;
    let length = rest.iter().take_while(|byte| **byte == char).count();
    (length >= 3).then_some(Fence {
        char,
        indent,
        length,
    })
}

pub fn fence_opens(line: &str) -> Option<Fence> {
    let fence = fence_marker(line)?;
    let info = &line[fence.indent + fence.length..];
    (fence.char != b'`' || !info.contains('`')).then_some(fence)
}

pub fn fence_closes(line: &str, fence: &Fence) -> bool {
    fence_marker(line).is_some_and(|close| {
        close.char == fence.char
            && close.indent <= fence.indent
            && close.length >= fence.length
            && trim(&line[close.indent + close.length..]).is_empty()
    })
}

pub fn keyword(text: &str) -> String {
    trim(&text.to_lowercase().replace(['`', '*'], "")).to_string()
}

pub fn rank(severity: &str) -> usize {
    SEVERITIES
        .iter()
        .position(|known| *known == severity)
        .unwrap_or(1)
}

pub fn sort_key(severity: &str, id: &str) -> (usize, String, u64) {
    let (prefix, digits) = id.split_once('-').unwrap_or((id, ""));
    (rank(severity), prefix.to_string(), number(digits))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn line_numbers_go_and_paths_stay() {
        for (text, expected) in [
            ("a.sh:5", "a.sh"),
            ("a.sh:5, 7", "a.sh"),
            ("a.sh:5-9, 12 – 14, b.sh:3", "a.sh, b.sh"),
            ("a.sh:5, 2fa.py", "a.sh, 2fa.py"),
            ("a.sh:5, 7, 404.html:2", "a.sh, 404.html"),
            ("a.sh:5x", "a.sh:5x"),
            ("a.sh:5x:7", "a.sh:5x"),
            ("a.sh:", "a.sh:"),
        ] {
            assert_eq!(strip_line_numbers(text), expected, "{text}");
        }
    }

    #[test]
    fn ids_never_start_inside_capitals() {
        assert_eq!(
            find_ids("LOG-2, xSEC-10 A-B-3 DES- é-1"),
            ["LOG-2", "SEC-10", "B-3"]
        );
    }

    #[test]
    fn save_passes_over_leftover_temporary_files() {
        let folder = std::env::temp_dir().join(format!("skald-save-{}", process::id()));
        fs::create_dir_all(&folder).unwrap();
        let target = folder.join("status.md");
        let path = target.to_str().unwrap();
        // Other tests can advance the counter, so take more than one name.
        for count in 0..100 {
            fs::write(format!("{path}.{}-{count}", process::id()), "").unwrap();
        }
        let saved = save(path, "new", None);
        let written = fs::read_to_string(&target);
        fs::remove_dir_all(&folder).unwrap();
        assert!(saved.unwrap());
        assert_eq!(written.unwrap(), "new");
    }

    #[test]
    fn a_row_keeps_its_escaped_pipes() {
        assert_eq!(split_row("| a \\| b | c |"), ["a \\| b", "c"]);
        assert_eq!(split_row("| a | b \\|"), ["a", "b \\|"]);
        assert_eq!(split_row("| a |  |"), ["a", ""]);
    }
}
