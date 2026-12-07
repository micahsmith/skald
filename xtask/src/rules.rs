use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};

use crate::{Error, is_markdown, markers, sorted_names};

/// Texts that tie a skill to Claude Code or to files outside its folder, in the order they are
/// checked, each with the reason it is banned.
const BANNED: [(&str, &str); 4] = [
    ("${CLAUDE_", "is Claude Code syntax"),
    ("!`", "is Claude Code syntax"),
    ("$ARGUMENTS", "is Claude Code syntax"),
    ("../", "refers to a file outside the skill folder"),
];

struct Entry {
    rel: PathBuf,
    is_link: bool,
}

/// Returns one line for each break of the source rules in `root`, which holds `skills/`,
/// `hooks/`, and `shared-blocks/`. The lines come in the same order on every run for the same
/// source.
pub fn check(root: &Path) -> Result<Vec<String>, Error> {
    let hooks = walk(root, "hooks")?;
    let skills = walk(root, "skills")?;
    let blocks = walk(root, "shared-blocks")?;

    let mut files = Vec::new();
    for entry in hooks.iter().chain(&skills).filter(|entry| !entry.is_link) {
        let content = fs::read(root.join(&entry.rel)).map_err(|err| Error::io(&entry.rel, err))?;
        files.push((entry.rel.as_path(), content));
    }

    let mut lines = Vec::new();
    let mut users = BTreeMap::new();
    for (rel, content) in &files {
        if is_markdown(rel) {
            lines.extend(marker_problems(rel, content, &mut users));
        }
    }

    for entry in blocks.iter().chain(&skills) {
        if !is_markdown(&entry.rel) {
            continue;
        }
        let content = match fs::read(root.join(&entry.rel)) {
            Ok(content) => content,
            Err(_) if entry.is_link => continue,
            Err(err) => return Err(Error::io(&entry.rel, err)),
        };
        lines.extend(banned_text(&entry.rel, &content));
    }

    let block_names: Vec<String> = blocks
        .iter()
        .filter(|entry| !entry.is_link && is_markdown(&entry.rel))
        .map(|entry| block_name(&entry.rel))
        .collect();
    for (name, paths) in &users {
        if !block_names.contains(name) {
            lines.push(format!(
                "{name}: the block has no file shared-blocks/{name}.md"
            ));
        }
        if let [only] = paths.as_slice() {
            lines.push(format!("{name}: only {} uses the block", only.display()));
        }
    }
    for name in &block_names {
        if !users.contains_key(name) {
            lines.push(format!("{name}: no marker uses shared-blocks/{name}.md"));
        }
    }

    let mut firsts: HashMap<&[u8], &Path> = HashMap::new();
    for (rel, content) in &files {
        if let Some(first) = firsts.get(content.as_slice()) {
            lines.push(format!(
                "{}: same content as {}. Make one a relative symlink to the other.",
                rel.display(),
                first.display()
            ));
        } else {
            firsts.insert(content, rel);
        }
    }
    Ok(lines)
}

/// Returns the marker problems in the file `rel`, in line order, and adds `rel` to `users` once
/// for each block name that it opens.
fn marker_problems<'a>(
    rel: &'a Path,
    content: &[u8],
    users: &mut BTreeMap<String, Vec<&'a Path>>,
) -> Vec<String> {
    let parsed = markers::parse(content);
    let mut problems: Vec<(usize, String)> = parsed
        .problems
        .iter()
        .map(|problem| (problem.line(), problem.to_string()))
        .collect();
    for pair in &parsed.pairs {
        if pair.closing.is_some() && pair.holds_text {
            problems.push((
                pair.opening,
                format!(
                    "the marker pair holds text, but the build fills it from shared-blocks/{}.md",
                    pair.name
                ),
            ));
        }
        let paths = users.entry(pair.name.clone()).or_default();
        if paths.last() != Some(&rel) {
            paths.push(rel);
        }
    }
    problems.sort_by_key(|(line, _)| *line);
    problems
        .into_iter()
        .map(|(line, message)| format!("{}:{line}: {message}", rel.display()))
        .collect()
}

/// Names the first line of `content` that holds a banned text, and the first such text.
fn banned_text(rel: &Path, content: &[u8]) -> Option<String> {
    markers::lines(content)
        .enumerate()
        .find_map(|(index, line)| {
            let (text, reason) = BANNED.iter().find(|(text, _)| {
                line.windows(text.len())
                    .any(|window| window == text.as_bytes())
            })?;
            Some(format!(
                "{}:{}: \"{text}\" {reason}",
                rel.display(),
                index + 1
            ))
        })
}

/// Turns `shared-blocks/NAME.md` into `NAME`.
fn block_name(rel: &Path) -> String {
    let path = rel.strip_prefix("shared-blocks").unwrap_or(rel);
    let path = path.to_string_lossy();
    path.strip_suffix(".md").unwrap_or(&path).to_string()
}

/// Returns the files and links under `root/top`, in path order. Links to folders are not
/// followed.
fn walk(root: &Path, top: &str) -> Result<Vec<Entry>, Error> {
    let mut found = Vec::new();
    walk_into(root, Path::new(top), &mut found)?;
    Ok(found)
}

fn walk_into(root: &Path, rel: &Path, found: &mut Vec<Entry>) -> Result<(), Error> {
    let path = root.join(rel);
    let meta = fs::symlink_metadata(&path).map_err(|err| Error::io(rel, err))?;
    if meta.is_dir() {
        for name in sorted_names(&path, rel)? {
            walk_into(root, &rel.join(name), found)?;
        }
    } else if meta.is_file() || meta.is_symlink() {
        found.push(Entry {
            rel: rel.to_path_buf(),
            is_link: meta.is_symlink(),
        });
    }
    Ok(())
}
