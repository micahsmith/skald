//! The git calls of the triage commands. Git runs in the current directory, because the review
//! directory may sit in another checkout.

use std::collections::{BTreeSet, HashSet};
use std::process::{Command, Output};
use std::sync::OnceLock;

use super::format::{code_spans, die, flat, normalize_paths, strip_controls, strip_line_numbers};
use crate::output::Exit;
use crate::paths;
use crate::text::{decode, to_os};

fn git<I: AsRef<str>>(args: impl IntoIterator<Item = I>) -> Result<Output, Exit> {
    let args = args.into_iter().map(|arg| to_os(arg.as_ref()));
    Command::new("git").args(args).output().map_err(|err| {
        die(format!(
            "cannot run git: {}. Install git, then run the command again.",
            paths::reason(&err)
        ))
    })
}

/// Returns the root of the repository, with its links resolved.
fn repo_root() -> Result<&'static str, Exit> {
    static ROOT: OnceLock<String> = OnceLock::new();
    if let Some(root) = ROOT.get() {
        return Ok(root);
    }
    let top = decode(&git(["rev-parse", "--show-toplevel"])?.stdout);
    Ok(ROOT.get_or_init(|| paths::real(top.trim_end_matches('\n'))))
}

/// Resolves the links of `path`. Both paths are relative to the repository root.
pub fn real_path(path: &str) -> Result<String, Exit> {
    let root = repo_root()?;
    Ok(paths::relative(
        &paths::real(&paths::join(root, path)),
        root,
    ))
}

pub fn check_ancestry(sha: &str) -> Result<(), Exit> {
    let result = git(["merge-base", "--is-ancestor", sha, "HEAD"])?;
    if result.status.success() {
        return Ok(());
    }
    let said = flat(&strip_controls(&decode(&result.stderr)));
    let detail = if said.is_empty() || result.status.code() == Some(1) {
        String::new()
    } else {
        format!(" Git says: {said}")
    };
    Err(die(format!(
        "HEAD does not contain {sha}, the commit under review.{detail} Check out a branch that \
         contains {sha}, then run the command again."
    )))
}

fn literal(paths: &BTreeSet<String>) -> impl Iterator<Item = String> + '_ {
    paths.iter().map(|path| format!(":(top,literal){path}"))
}

/// Returns the paths that git shows as changed in `paths`, relative to the repository root, or
/// `None` when git status fails.
pub fn changed(paths: &BTreeSet<String>) -> Result<Option<Vec<String>>, Exit> {
    // git status without a path lists every change.
    if paths.is_empty() {
        return Ok(Some(Vec::new()));
    }
    // Each record then holds one path: a rename has no second path, and an untracked folder is
    // listed file by file.
    let args = [
        "status",
        "--porcelain",
        "-z",
        "--no-renames",
        "--untracked-files=all",
        "--",
    ]
    .map(str::to_string);
    let result = git(args.into_iter().chain(literal(paths)))?;
    if !result.status.success() {
        return Ok(None);
    }
    // A record is two status letters, a space, and the path.
    Ok(Some(
        decode(&result.stdout)
            .split('\0')
            .filter_map(|record| record.get(3..))
            .map(str::to_string)
            .collect(),
    ))
}

/// The files that the Location text of an issue names, relative to the repository root.
pub struct Named {
    /// The paths in backticks.
    pub spans: Vec<String>,
    /// The paths anywhere in the text, which count only when no span names a tracked file.
    pub words: Vec<String>,
}

pub fn location_files(location: &str) -> Result<Named, Exit> {
    let spans = code_spans(location)
        .iter()
        .flat_map(|span| code_spans(&normalize_paths(span)))
        .collect::<Vec<_>>();
    // normalize_paths splits only at commas, so it finds no path in a Markdown link.
    let words = location
        .split(|c: char| c.is_whitespace() || matches!(c, ',' | '`' | '(' | ')' | '[' | ']'))
        .map(strip_line_numbers)
        .collect::<Vec<_>>();
    Ok(Named {
        spans: existing_files(&spans)?,
        words: existing_files(&words)?,
    })
}

fn existing_files(names: &[String]) -> Result<Vec<String>, Exit> {
    let mut found = Vec::new();
    for name in names {
        let path = paths::normalize(name);
        if path.starts_with('/') || path.starts_with("../") {
            continue;
        }
        let target = real_path(&path)?;
        if paths::is_file(&paths::join(repo_root()?, &target)) {
            found.push(target);
        }
    }
    Ok(found)
}

/// Returns which of `paths` git tracks.
pub fn tracked_files(paths: &BTreeSet<String>) -> Result<HashSet<String>, Exit> {
    // git ls-files without a path lists every tracked file.
    if paths.is_empty() {
        return Ok(HashSet::new());
    }
    let args = ["ls-files", "-z", "--full-name", "--"].map(str::to_string);
    let result = git(args.into_iter().chain(literal(paths)))?;
    Ok(decode(&result.stdout)
        .split('\0')
        .map(str::to_string)
        .collect())
}
