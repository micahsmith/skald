use std::ffi::{OsStr, OsString};
use std::fmt;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

pub mod markers;
mod publish;
mod rules;
mod tasks;

pub use publish::{Published, publish};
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

const PLUGIN_JSON: &str = ".claude-plugin/plugin.json";

/// Copies the plugin in `root` into `out`, or into `root/target/plugin` when `out` is `None`, and
/// fills each marker pair in its `.md` files from `root/shared-blocks`. `out` MUST be absolute,
/// and missing or an empty folder. A failed build leaves no output in
/// `out`. Returns the output folder.
pub fn build(root: &Path, out: Option<&Path>) -> Result<PathBuf, Error> {
    let (out, reused) = match out {
        Some(out) => {
            if !out.is_absolute() {
                return Err(Error::new(format!("{} MUST be absolute", out.display())));
            }
            (out.to_path_buf(), check_out_dir(out)?)
        }
        None => {
            let out = root.join("target/plugin");
            match fs::remove_dir_all(&out) {
                Err(err) if err.kind() != io::ErrorKind::NotFound => {
                    return Err(Error::io(Path::new("target/plugin"), err));
                }
                _ => {}
            }
            (out, false)
        }
    };
    check_links(root)?;
    if !reused {
        fs::create_dir_all(&out).map_err(|err| Error::io(&out, err))?;
    }
    let result = write_plugin(root, &out);
    if result.is_err() {
        remove_output(&out, reused);
    }
    result.map(|()| out)
}

/// Fails unless `out` is missing or an empty folder. Returns true when `out` is an empty folder.
fn check_out_dir(out: &Path) -> Result<bool, Error> {
    match fs::symlink_metadata(out) {
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(err) => return Err(Error::io(out, err)),
        Ok(_) => {}
    }
    if fs::read_dir(out).is_ok_and(|mut entries| entries.next().is_none()) {
        Ok(true)
    } else {
        Err(Error::new(format!(
            "{} MUST be missing or an empty folder",
            out.display()
        )))
    }
}

/// Fails unless every link under `hooks/` and `skills/` resolves to a path strictly inside one of
/// those two folders.
fn check_links(root: &Path) -> Result<(), Error> {
    let plugin_json = Path::new(PLUGIN_JSON);
    let meta =
        fs::symlink_metadata(root.join(plugin_json)).map_err(|err| Error::io(plugin_json, err))?;
    if meta.is_symlink() {
        return Err(Error::new(format!("{PLUGIN_JSON}: the file is a link")));
    }
    let tops = [Path::new("hooks"), Path::new("skills")];
    let mut bases = Vec::new();
    for top in tops {
        bases.push(fs::canonicalize(root.join(top)).map_err(|err| Error::io(top, err))?);
    }
    for top in tops {
        check_links_under(root, top, &bases)?;
    }
    Ok(())
}

fn check_links_under(root: &Path, rel: &Path, bases: &[PathBuf]) -> Result<(), Error> {
    let path = root.join(rel);
    let meta = fs::symlink_metadata(&path).map_err(|err| Error::io(rel, err))?;
    if meta.is_symlink() {
        // canonicalize also fails on a chain of links that loops, so a loop counts as missing.
        let Ok(target) = fs::canonicalize(&path) else {
            return Err(Error::new(format!(
                "{}: the link target is missing",
                rel.display()
            )));
        };
        if !bases
            .iter()
            .any(|base| target != *base && target.starts_with(base))
        {
            return Err(Error::new(format!(
                "{}: the link target is outside skills/ and hooks/",
                rel.display()
            )));
        }
    } else if meta.is_dir() {
        for name in sorted_names(&path, rel)? {
            check_links_under(root, &rel.join(name), bases)?;
        }
    }
    Ok(())
}

fn write_plugin(root: &Path, out: &Path) -> Result<(), Error> {
    let plugin_json = Path::new(PLUGIN_JSON);
    fs::create_dir(out.join(".claude-plugin"))
        .map_err(|err| Error::io(Path::new(".claude-plugin"), err))?;
    fs::copy(root.join(plugin_json), out.join(plugin_json))
        .map_err(|err| Error::io(plugin_json, err))?;
    let mut chain = vec![fs::canonicalize(root).map_err(|err| Error::io(root, err))?];
    for top in ["hooks", "skills"] {
        copy(root, out, Path::new(top), &mut chain)?;
    }
    Ok(())
}

/// Copies `root/rel` to `out/rel`, following every link. `chain` holds the real paths of the
/// folders being copied, from `root` down to the folder that holds `rel`.
fn copy(root: &Path, out: &Path, rel: &Path, chain: &mut Vec<PathBuf>) -> Result<(), Error> {
    let src = root.join(rel);
    let dst = out.join(rel);
    let meta = fs::metadata(&src).map_err(|err| Error::io(rel, err))?;
    if !meta.is_dir() {
        if is_markdown(rel) {
            let content = fs::read(&src).map_err(|err| Error::io(rel, err))?;
            fs::write(&dst, fill(root, rel, content)?).map_err(|err| Error::io(rel, err))?;
            fs::set_permissions(&dst, meta.permissions()).map_err(|err| Error::io(rel, err))?;
        } else {
            // std::fs::copy reads through links and gives the copy the source's permission mode.
            fs::copy(&src, &dst).map_err(|err| Error::io(rel, err))?;
        }
        return Ok(());
    }
    if rel.file_name() == Some(OsStr::new("__pycache__")) {
        return Ok(());
    }
    let real = fs::canonicalize(&src).map_err(|err| Error::io(rel, err))?;
    let is_link = fs::symlink_metadata(&src)
        .map_err(|err| Error::io(rel, err))?
        .is_symlink();
    if is_link && chain.contains(&real) {
        return Err(Error::new(format!(
            "{}: the link points to a folder that holds it",
            rel.display()
        )));
    }
    fs::create_dir(&dst).map_err(|err| Error::io(rel, err))?;
    chain.push(real);
    for name in sorted_names(&src, rel)? {
        copy(root, out, &rel.join(name), chain)?;
    }
    chain.pop();
    Ok(())
}

/// Matches the shell pattern `*.md`, which also matches a file named `.md`.
fn is_markdown(path: &Path) -> bool {
    path.file_name()
        .is_some_and(|name| name.as_encoded_bytes().ends_with(b".md"))
}

/// Returns `content` with each marker pair filled from `root/shared-blocks`. Content without
/// marker lines is returned unchanged. `rel` names the file in errors.
fn fill(root: &Path, rel: &Path, content: Vec<u8>) -> Result<Vec<u8>, Error> {
    let parsed = markers::parse(&content);
    if !parsed.has_markers {
        return Ok(content);
    }
    let mut problems: Vec<(usize, String)> = parsed
        .problems
        .iter()
        .map(|problem| (problem.line(), problem.to_string()))
        .collect();
    let mut blocks = Vec::new();
    for pair in &parsed.pairs {
        let block = format!("shared-blocks/{}.md", pair.name);
        match fs::read(root.join(&block)) {
            Ok(bytes) => blocks.push(bytes),
            Err(err) if err.kind() == io::ErrorKind::NotFound => problems.push((
                pair.opening,
                format!("the block \"{}\" has no file {block}", pair.name),
            )),
            Err(err) => return Err(Error::io(Path::new(&block), err)),
        }
    }
    // min_by_key keeps the first of equal keys, so a marker problem beats a missing block at the
    // same line.
    if let Some((line, message)) = problems.into_iter().min_by_key(|(line, _)| *line) {
        return Err(Error::new(format!("{}:{line}: {message}", rel.display())));
    }

    let lines: Vec<&[u8]> = markers::lines(&content).collect();
    let mut filled = Vec::with_capacity(content.len());
    let mut next = 0;
    for (pair, block) in parsed.pairs.iter().zip(&blocks) {
        let closing = pair
            .closing
            .expect("a file without marker problems closes every pair");
        push_lines(&mut filled, &lines[next..pair.opening]);
        filled.push(b'\n');
        let mut block_lines: Vec<&[u8]> = markers::lines(block).skip_while(is_blank).collect();
        while block_lines.last().is_some_and(is_blank) {
            block_lines.pop();
        }
        push_lines(&mut filled, &block_lines);
        filled.push(b'\n');
        next = closing - 1;
    }
    push_lines(&mut filled, &lines[next..]);
    Ok(filled)
}

fn is_blank(line: &&[u8]) -> bool {
    line.iter().all(|&byte| byte == b' ' || byte == b'\t')
}

fn push_lines(out: &mut Vec<u8>, lines: &[&[u8]]) {
    for line in lines {
        out.extend_from_slice(line);
        out.push(b'\n');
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

/// Removes `out` if the build created it, or else empties it. Errors are ignored, so the caller
/// reports the error that failed the build.
fn remove_output(out: &Path, reused: bool) {
    if !reused {
        let _ = fs::remove_dir_all(out);
        return;
    }
    let Ok(entries) = fs::read_dir(out) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let _ = match entry.file_type() {
            Ok(kind) if kind.is_dir() => fs::remove_dir_all(&path),
            _ => fs::remove_file(&path),
        };
    }
}
