use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::{Path, PathBuf};

use crate::{Block, Error, Ignored, check_links, is_markdown, markers, read_block, sorted_names};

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
/// `hooks/`, and `shared-blocks/`. Files that git ignores are skipped. The lines come in the same order on every run for the same
/// source.
pub fn check(root: &Path) -> Result<Vec<String>, Error> {
    let mut plugin = Vec::new();
    for top in crate::PLUGIN_DIRS {
        plugin.extend(walk(root, top)?);
    }
    let mut blocks = walk(root, "shared-blocks")?;
    let sources: Vec<PathBuf> = plugin
        .iter()
        .chain(&blocks)
        .map(|entry| root.join(&entry.rel))
        .collect();
    let ignored = Ignored::query(root, &sources);
    plugin.retain(|entry| !ignored.contains(&root.join(&entry.rel)));
    blocks.retain(|entry| !ignored.contains(&root.join(&entry.rel)));

    let mut banned_lines = Vec::new();
    for entry in blocks.iter().filter(|entry| is_markdown(&entry.rel)) {
        banned_lines.extend(banned_in_entry(root, entry)?);
    }

    let mut marker_lines = Vec::new();
    let mut users = BTreeMap::new();
    let mut duplicate_lines = Vec::new();
    let mut firsts: HashMap<(usize, u64), Vec<&Path>> = HashMap::new();
    for entry in &plugin {
        let rel = entry.rel.as_path();
        if entry.is_link {
            if rel.starts_with("skills") && is_markdown(rel) {
                banned_lines.extend(banned_in_entry(root, entry)?);
            }
            continue;
        }
        let content = fs::read(root.join(rel)).map_err(|err| Error::io(rel, err))?;
        if is_markdown(rel) {
            marker_lines.extend(marker_problems(rel, &content, &mut users));
            if rel.starts_with("skills") {
                banned_lines.extend(banned_text(rel, &content));
            }
        }

        let mut hasher = DefaultHasher::new();
        content.hash(&mut hasher);
        let candidates = firsts.entry((content.len(), hasher.finish())).or_default();
        let mut same = None;
        for &candidate in candidates.iter() {
            let earlier =
                fs::read(root.join(candidate)).map_err(|err| Error::io(candidate, err))?;
            if earlier == content {
                same = Some(candidate);
                break;
            }
        }
        match same {
            Some(first) => duplicate_lines.push(format!(
                "{}: same content as {}. Make one a relative symlink to the other.",
                rel.display(),
                first.display()
            )),
            None => candidates.push(rel),
        }
    }

    let mut lines = check_links(root)?;
    lines.extend(marker_lines);
    lines.extend(banned_lines);

    let block_names: Vec<String> = blocks
        .iter()
        .filter(|entry| !entry.is_link && is_markdown(&entry.rel))
        .map(|entry| block_name(&entry.rel))
        .collect();
    for (name, paths) in &users {
        match read_block(root, name)? {
            Block::Missing => lines.push(format!(
                "{name}: the block has no file shared-blocks/{name}.md"
            )),
            Block::Link => lines.push(format!("{name}: shared-blocks/{name}.md is a link")),
            Block::Bytes(_) => {}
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

    lines.extend(duplicate_lines);
    Ok(lines)
}

/// Reads the markdown entry and returns its banned-text line. Links that the build reports are
/// skipped.
fn banned_in_entry(root: &Path, entry: &Entry) -> Result<Option<String>, Error> {
    let path = root.join(&entry.rel);
    // The build reports links that are dangling, loops, or folders.
    if entry.is_link && fs::metadata(&path).map_or(true, |meta| meta.is_dir()) {
        return Ok(None);
    }
    let content = fs::read(&path).map_err(|err| Error::io(&entry.rel, err))?;
    Ok(banned_text(&entry.rel, &content))
}

/// Returns the marker problems in the file `rel`, in line order, and adds `rel` to `users` once
/// for each block name that it opens.
fn marker_problems<'a>(
    rel: &'a Path,
    content: &[u8],
    users: &mut BTreeMap<String, Vec<&'a Path>>,
) -> Vec<String> {
    let parsed = markers::parse(content);
    let mut problems = parsed.problem_lines();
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
