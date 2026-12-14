use std::collections::HashMap;
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::{Block, Error, Ignored, PLUGIN_DIRS, is_markdown, markers, read_block, sorted_names};

const PLUGIN_JSON: &str = ".claude-plugin/plugin.json";
const DEFAULT_OUT: &str = "target/plugin";
const SHARED_SCRIPTS: &str = "shared-scripts";

/// Copies the plugin in `root` into `out`, or into `root/target/plugin` when `out` is `None`, and
/// fills each marker pair in its `.md` files from `root/shared-blocks`. `out` MUST be absolute,
/// and missing or an empty folder. A failed build leaves no output in `out`. Returns the output
/// folder.
pub fn build(root: &Path, out: Option<&Path>) -> Result<PathBuf, Error> {
    let (out, reused, final_out) = match out {
        Some(out) => {
            if !out.is_absolute() {
                return Err(Error::new(format!("{} MUST be absolute", out.display())));
            }
            (out.to_path_buf(), check_out_dir(out)?, None)
        }
        None => {
            let final_out = root.join(DEFAULT_OUT);
            remove_path(&final_out).map_err(|err| Error::io(Path::new(DEFAULT_OUT), err))?;
            let staging = root.join(format!(
                "{DEFAULT_OUT}.tmp-{}-{}",
                std::process::id(),
                STAGING_COUNT.fetch_add(1, Ordering::Relaxed)
            ));
            (staging, false, Some(final_out))
        }
    };
    check_plugin_json(root)?;
    if let Some(problem) = check_links(root)?.into_iter().next() {
        return Err(Error::new(problem));
    }
    if !reused {
        fs::create_dir_all(&out).map_err(|err| Error::io(&out, err))?;
    }
    let result = check_out_outside(root, &out).and_then(|()| write_plugin(root, &out));
    let result = match (result, final_out) {
        (Ok(()), Some(final_out)) => publish_staging(&out, &final_out).map(|()| final_out),
        (result, _) => result.map(|()| out.clone()),
    };
    if result.is_err() {
        remove_output(&out, reused);
    }
    result
}

/// Gives each default build in this process its own staging folder, because threads share a
/// process id.
static STAGING_COUNT: AtomicU64 = AtomicU64::new(0);

/// Removes a file or folder at `path`. A missing path is not an error.
fn remove_path(path: &Path) -> io::Result<()> {
    let removed = match fs::remove_dir_all(path) {
        Err(err) if err.kind() == io::ErrorKind::NotADirectory => fs::remove_file(path),
        other => other,
    };
    match removed {
        Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
        _ => Ok(()),
    }
}

/// Moves `staging` to `target`. Another run may create `target` in between, so the move clears
/// `target` first and tries twice.
fn publish_staging(staging: &Path, target: &Path) -> Result<(), Error> {
    let name = Path::new(DEFAULT_OUT);
    let mut attempt = 0;
    loop {
        remove_path(target).map_err(|err| Error::io(name, err))?;
        match fs::rename(staging, target) {
            Ok(()) => return Ok(()),
            Err(_) if attempt == 0 => attempt += 1,
            Err(err) => return Err(Error::io(name, err)),
        }
    }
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

/// Fails when `out`, which MUST exist, is inside `hooks/` or `skills/`, because the copy would walk
/// into its own output.
fn check_out_outside(root: &Path, out: &Path) -> Result<(), Error> {
    let real = fs::canonicalize(out).map_err(|err| Error::io(out, err))?;
    for top in PLUGIN_DIRS {
        let base =
            fs::canonicalize(root.join(top)).map_err(|err| Error::io(Path::new(top), err))?;
        if real.starts_with(&base) {
            return Err(Error::new(format!(
                "{} MUST NOT be inside skills/ or hooks/",
                out.display()
            )));
        }
    }
    Ok(())
}

/// Fails when `.claude-plugin` or `plugin.json` is a link, or when either is missing.
fn check_plugin_json(root: &Path) -> Result<(), Error> {
    let plugin_dir = Path::new(".claude-plugin");
    let meta =
        fs::symlink_metadata(root.join(plugin_dir)).map_err(|err| Error::io(plugin_dir, err))?;
    if meta.is_symlink() {
        return Err(Error::new(".claude-plugin: the folder is a link"));
    }
    let plugin_json = Path::new(PLUGIN_JSON);
    let meta =
        fs::symlink_metadata(root.join(plugin_json)).map_err(|err| Error::io(plugin_json, err))?;
    if meta.is_symlink() {
        return Err(Error::new(format!("{PLUGIN_JSON}: the file is a link")));
    }
    Ok(())
}

/// Returns one line for each link under `hooks/` and `skills/` that is missing its target or
/// resolves outside `hooks/`, `skills/`, and `shared-scripts/`. Fails when `hooks/` or `skills/`
/// is missing. A missing `shared-scripts/` is allowed.
pub(crate) fn check_links(root: &Path) -> Result<Vec<String>, Error> {
    let mut bases = Vec::new();
    for top in PLUGIN_DIRS {
        bases.push(fs::canonicalize(root.join(top)).map_err(|err| Error::io(Path::new(top), err))?);
    }
    match fs::symlink_metadata(root.join(SHARED_SCRIPTS)) {
        Ok(meta) if meta.is_symlink() => {
            return Ok(vec![format!("{SHARED_SCRIPTS}: the folder is a link")]);
        }
        Ok(_) => bases.push(
            fs::canonicalize(root.join(SHARED_SCRIPTS))
                .map_err(|err| Error::io(Path::new(SHARED_SCRIPTS), err))?,
        ),
        Err(err) if err.kind() == io::ErrorKind::NotFound => {}
        Err(err) => return Err(Error::io(Path::new(SHARED_SCRIPTS), err)),
    }
    let mut folders: Vec<String> = PLUGIN_DIRS
        .iter()
        .chain([&SHARED_SCRIPTS])
        .map(|name| format!("{name}/"))
        .collect();
    let last = folders.pop().unwrap_or_default();
    let folders = format!("{}, and {last}", folders.join(", "));
    let mut problems = Vec::new();
    for top in PLUGIN_DIRS {
        check_links_under(root, Path::new(top), &bases, &folders, &mut problems)?;
    }
    Ok(problems)
}

fn check_links_under(
    root: &Path,
    rel: &Path,
    bases: &[PathBuf],
    folders: &str,
    problems: &mut Vec<String>,
) -> Result<(), Error> {
    let path = root.join(rel);
    let meta = fs::symlink_metadata(&path).map_err(|err| Error::io(rel, err))?;
    if meta.is_symlink() {
        // canonicalize also fails on a chain of links that loops, so a loop counts as missing.
        let Ok(target) = fs::canonicalize(&path) else {
            problems.push(format!("{}: the link target is missing", rel.display()));
            return Ok(());
        };
        if !bases
            .iter()
            .any(|base| target != *base && target.starts_with(base))
        {
            problems.push(format!(
                "{}: the link target is outside {folders}",
                rel.display()
            ));
        }
    } else if meta.is_dir() {
        for name in sorted_names(&path, rel)? {
            check_links_under(root, &rel.join(name), bases, folders, problems)?;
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
    let mut sources = Vec::new();
    for top in PLUGIN_DIRS {
        collect_sources(root, Path::new(top), &mut chain, &mut sources);
    }
    let ignored = Ignored::query(root, &sources);
    let mut blocks = HashMap::new();
    for top in PLUGIN_DIRS {
        copy(root, out, Path::new(top), &mut chain, &mut blocks, &ignored)?;
    }
    Ok(())
}

/// Adds every path that `copy` would visit under `root/rel` to `found`. Errors are skipped,
/// because `copy` reports them.
fn collect_sources(root: &Path, rel: &Path, chain: &mut Vec<PathBuf>, found: &mut Vec<PathBuf>) {
    let src = root.join(rel);
    let Ok(meta) = fs::metadata(&src) else {
        return;
    };
    found.push(src.clone());
    if !meta.is_dir() {
        return;
    }
    let Ok(real) = fs::canonicalize(&src) else {
        return;
    };
    if chain.contains(&real) {
        return;
    }
    let Ok(names) = sorted_names(&src, rel) else {
        return;
    };
    chain.push(real);
    for name in names {
        collect_sources(root, &rel.join(name), chain, found);
    }
    chain.pop();
}

/// Copies `root/rel` to `out/rel`, following every link. `chain` holds the real paths of the
/// folders being copied, from `root` down to the folder that holds `rel`. `blocks` caches each
/// shared block by name. Paths in `ignored` are skipped.
fn copy(
    root: &Path,
    out: &Path,
    rel: &Path,
    chain: &mut Vec<PathBuf>,
    blocks: &mut HashMap<String, Block>,
    ignored: &Ignored,
) -> Result<(), Error> {
    let src = root.join(rel);
    if ignored.contains(&src) {
        return Ok(());
    }
    let dst = out.join(rel);
    let meta = fs::metadata(&src).map_err(|err| Error::io(rel, err))?;
    if !meta.is_dir() {
        // Opening a named pipe for reading blocks until a writer appears.
        if !meta.is_file() {
            return Err(Error::new(format!(
                "{}: the entry is not a regular file or a folder",
                rel.display()
            )));
        }
        if is_markdown(rel) {
            let content = fs::read(&src).map_err(|err| Error::io(rel, err))?;
            fs::write(&dst, fill(root, rel, content, blocks)?)
                .map_err(|err| Error::io(rel, err))?;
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
        copy(root, out, &rel.join(name), chain, blocks, ignored)?;
    }
    chain.pop();
    Ok(())
}

/// Returns `content` with each marker pair filled from `root/shared-blocks`. Content without
/// marker lines is returned unchanged. `rel` names the file in errors. `blocks` holds each block
/// read so far, with blank edge lines trimmed from `Block::Bytes`.
fn fill(
    root: &Path,
    rel: &Path,
    content: Vec<u8>,
    blocks: &mut HashMap<String, Block>,
) -> Result<Vec<u8>, Error> {
    let parsed = markers::parse(&content);
    if !parsed.has_markers() {
        return Ok(content);
    }
    let mut problems = parsed.problem_lines();
    for pair in &parsed.pairs {
        let block = format!("shared-blocks/{}.md", pair.name);
        if !blocks.contains_key(&pair.name) {
            let read = match read_block(root, &pair.name)? {
                Block::Bytes(bytes) => Block::Bytes(trim_block(&bytes)),
                other => other,
            };
            blocks.insert(pair.name.clone(), read);
        }
        match &blocks[&pair.name] {
            Block::Bytes(_) => {}
            Block::Missing => problems.push((
                pair.opening,
                format!("the block \"{}\" has no file {block}", pair.name),
            )),
            Block::Link => problems.push((pair.opening, format!("{block} is a link"))),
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
    for pair in &parsed.pairs {
        let Block::Bytes(block) = &blocks[&pair.name] else {
            unreachable!("a file without block problems has every block");
        };
        let closing = pair
            .closing
            .expect("a file without marker problems closes every pair");
        let opening_index = pair.opening - 1;
        let closing_index = closing - 1;
        push_lines(&mut filled, &lines[next..=opening_index]);
        filled.push(b'\n');
        filled.extend_from_slice(block);
        filled.push(b'\n');
        next = closing_index;
    }
    push_lines(&mut filled, &lines[next..]);
    Ok(filled)
}

/// Drops blank lines from both ends of `block` and ends each remaining line with a newline.
fn trim_block(block: &[u8]) -> Vec<u8> {
    let mut lines: Vec<&[u8]> = markers::lines(block).skip_while(is_blank).collect();
    while lines.last().is_some_and(is_blank) {
        lines.pop();
    }
    let mut trimmed = Vec::new();
    push_lines(&mut trimmed, &lines);
    trimmed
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
