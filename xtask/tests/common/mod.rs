#![allow(dead_code)]

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};

pub fn workspace_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .to_path_buf()
}

pub fn write(path: &Path, bytes: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, bytes).unwrap();
}

pub fn write_mode(path: &Path, bytes: &str, mode: u32) {
    write(path, bytes);
    fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
}

pub fn link(target: &str, path: &Path) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    symlink(target, path).unwrap();
}

pub fn read(path: &Path) -> String {
    fs::read_to_string(path).unwrap()
}

pub fn mode(path: &Path) -> u32 {
    fs::symlink_metadata(path).unwrap().permissions().mode()
}

/// The built `skills/a/SKILL.md` of the minimal source.
pub const FILLED: &str =
    "Intro\n<!-- shared: kb -->\n\n## KB\n\nRun it.\n\n<!-- end shared -->\nOutro\n";

/// Writes the minimal source at `<tmp>/plugin` and returns that path.
pub fn minimal_source(tmp: &Path) -> PathBuf {
    let root = tmp.join("plugin");
    write_minimal_source(&root);
    root
}

pub fn write_minimal_source(root: &Path) {
    write(
        &root.join(".claude-plugin/plugin.json"),
        "{\"name\": \"fixture\"}\n",
    );
    write(&root.join("hooks/hooks.json"), "{}\n");
    write(&root.join("shared-blocks/kb.md"), "\n## KB\n\nRun it.\n\n");
    write(
        &root.join("skills/a/SKILL.md"),
        "Intro\n<!-- shared: kb -->\n<!-- end shared -->\nOutro\n",
    );
}

/// Returns every path under `dir`, without following links, in sorted order.
pub fn walk(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    let mut entries: Vec<PathBuf> = fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .collect();
    entries.sort();
    for path in entries {
        found.push(path.clone());
        if fs::symlink_metadata(&path).unwrap().is_dir() {
            found.extend(walk(&path));
        }
    }
    found
}

pub fn symlinks_under(dir: &Path) -> Vec<PathBuf> {
    walk(dir)
        .into_iter()
        .filter(|path| fs::symlink_metadata(path).unwrap().is_symlink())
        .collect()
}
