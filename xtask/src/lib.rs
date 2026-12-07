use std::collections::{BTreeSet, HashSet};
use std::ffi::OsString;
use std::fmt;
use std::fs;
use std::io::{self, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::thread;

pub mod markers;
mod plugin;
mod publish;
mod rules;
mod tasks;

pub use plugin::build;
pub(crate) use plugin::check_links;
pub use publish::{Git, Published, publish};
pub use rules::check;
pub use tasks::{ci, test};

pub const DIST_BRANCH: &str = "dist";

pub fn workspace_root() -> PathBuf {
    let manifest_dir = std::env::var_os("CARGO_MANIFEST_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")));
    match manifest_dir.parent() {
        Some(parent) => parent.to_path_buf(),
        None => manifest_dir,
    }
}

#[derive(Debug)]
pub struct Error {
    message: String,
}

impl Error {
    fn new(message: impl Into<String>) -> Self {
        Error {
            message: message.into(),
        }
    }

    fn io(path: &Path, err: io::Error) -> Self {
        Error::new(format!("{}: {err}", path.display()))
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for Error {}

/// The source folders that the build copies into the plugin.
pub const PLUGIN_DIRS: [&str; 2] = ["hooks", "skills"];

/// The paths that git reports as ignored.
pub(crate) struct Ignored(HashSet<PathBuf>);

impl Ignored {
    /// Asks git once which of `sources`, under `root`, are ignored. Reports nothing as ignored
    /// when git is missing or `root` is not in a repository.
    pub(crate) fn query(root: &Path, sources: &[PathBuf]) -> Ignored {
        let judged: BTreeSet<PathBuf> = sources.iter().flat_map(|src| judged_paths(src)).collect();
        Ignored(git_ignored(root, &judged).unwrap_or_default())
    }

    pub(crate) fn contains(&self, src: &Path) -> bool {
        judged_paths(src).iter().any(|path| self.0.contains(path))
    }
}

/// Returns the paths that git MUST judge for `src`. A path reached through a folder link needs
/// its real location, because git matches ignore rules against the place a file lives. A link
/// also counts at its own place and at its target.
fn judged_paths(src: &Path) -> Vec<PathBuf> {
    let mut paths = Vec::new();
    if let (Some(parent), Some(name)) = (src.parent(), src.file_name())
        && let Ok(parent) = fs::canonicalize(parent)
    {
        paths.push(parent.join(name));
    }
    if fs::symlink_metadata(src).is_ok_and(|meta| meta.is_symlink())
        && let Ok(real) = fs::canonicalize(src)
    {
        paths.push(real);
    }
    paths
}

/// Runs `git check-ignore` in `root` for the absolute paths `judged`. Returns `None` unless git
/// ran and exited 0 or 1.
fn git_ignored(root: &Path, judged: &BTreeSet<PathBuf>) -> Option<HashSet<PathBuf>> {
    if judged.is_empty() {
        return None;
    }
    let git = Git::new(&[]).ok()?;
    let mut child = git
        .command(root, &["check-ignore", "-z", "--stdin"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdin = child.stdin.take()?;
    let mut input = Vec::new();
    for path in judged {
        input.extend_from_slice(path.as_os_str().as_bytes());
        input.push(0);
    }
    // A thread feeds git while this one reads, so a long list cannot fill both pipes.
    let writer = thread::spawn(move || stdin.write_all(&input));
    let output = child.wait_with_output().ok()?;
    let _ = writer.join();
    if !matches!(output.status.code(), Some(0 | 1)) {
        return None;
    }
    Some(
        output
            .stdout
            .split(|&byte| byte == 0)
            .filter(|path| !path.is_empty())
            .map(|path| PathBuf::from(OsString::from_vec(path.to_vec())))
            .collect(),
    )
}

/// Matches the shell pattern `*.md`, which also matches a file named `.md`.
fn is_markdown(path: &Path) -> bool {
    path.file_name()
        .is_some_and(|name| name.as_encoded_bytes().ends_with(b".md"))
}

enum Block {
    Missing,
    Link,
    Bytes(Vec<u8>),
}

/// Reads `root/shared-blocks/<name>.md`. A link counts when the file or the `shared-blocks`
/// folder is a link, because the build MUST NOT inline a file from outside the plugin folders.
fn read_block(root: &Path, name: &str) -> Result<Block, Error> {
    let rel = format!("shared-blocks/{name}.md");
    for path in [root.join("shared-blocks"), root.join(&rel)] {
        match fs::symlink_metadata(&path) {
            Ok(meta) if meta.is_symlink() => return Ok(Block::Link),
            Ok(_) => {}
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(Block::Missing),
            Err(err) => return Err(Error::io(Path::new(&rel), err)),
        }
    }
    match fs::read(root.join(&rel)) {
        Ok(bytes) => Ok(Block::Bytes(bytes)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(Block::Missing),
        Err(err) => Err(Error::io(Path::new(&rel), err)),
    }
}

fn sorted_names(dir: &Path, rel: &Path) -> Result<Vec<OsString>, Error> {
    let mut names = fs::read_dir(dir)
        .and_then(|entries| {
            entries
                .map(|entry| entry.map(|entry| entry.file_name()))
                .collect::<io::Result<Vec<_>>>()
        })
        .map_err(|err| Error::io(rel, err))?;
    names.sort();
    Ok(names)
}
