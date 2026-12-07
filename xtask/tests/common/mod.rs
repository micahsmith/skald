#![allow(dead_code)]

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;

pub fn workspace_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .to_path_buf()
}

pub fn write(path: &Path, text: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
}

pub fn write_mode(path: &Path, text: &str, mode: u32) {
    write(path, text);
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

/// Runs git in `dir`, with the variables that locate a repository removed.
pub fn git(dir: &Path, args: &[&str]) {
    let status = Command::new("git")
        .args(args)
        .current_dir(dir)
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .status()
        .unwrap();
    assert!(status.success(), "git {args:?} failed");
}

/// Makes `root` a git repository that needs no global git config.
pub fn git_init(root: &Path) {
    git(root, &["init", "--quiet"]);
    git(root, &["config", "user.name", "Test"]);
    git(root, &["config", "user.email", "test@example.com"]);
    git(root, &["config", "commit.gpgsign", "false"]);
}
