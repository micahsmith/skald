mod common;

use std::ffi::OsStr;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::Command;

use common::{git_init, link, read, workspace_root, write};
use tempfile::TempDir;

/// Copies `skills/`, `hooks/`, `shared-blocks/`, and `shared-scripts/` of the workspace into
/// `<tmp>/src`, and returns that path. The copy leaves out files that git ignores and keeps
/// symlinks, because a copied link target would count as a duplicate file.
fn copy_source(tmp: &Path) -> PathBuf {
    let src = tmp.join("src");
    let listed = Command::new("git")
        .args([
            "ls-files",
            "-z",
            "--cached",
            "--others",
            "--exclude-standard",
            "--",
            "skills",
            "hooks",
            "shared-blocks",
            "shared-scripts",
        ])
        .current_dir(workspace_root())
        .output()
        .unwrap();
    assert!(listed.status.success());
    for rel in listed
        .stdout
        .split(|&byte| byte == 0)
        .filter(|rel| !rel.is_empty())
    {
        let rel = Path::new(OsStr::from_bytes(rel));
        let from = workspace_root().join(rel);
        if fs::symlink_metadata(&from).is_ok() {
            copy_entry(&from, &src.join(rel));
        }
    }
    src
}

fn copy_entry(from: &Path, to: &Path) {
    fs::create_dir_all(to.parent().unwrap()).unwrap();
    if fs::symlink_metadata(from).unwrap().is_symlink() {
        symlink(fs::read_link(from).unwrap(), to).unwrap();
    } else {
        fs::copy(from, to).unwrap();
    }
}

/// Rewrites the file at `path`, which ends in a newline, through `change` on its lines.
fn edit(path: &Path, change: impl FnOnce(Vec<String>) -> Vec<String>) {
    let text = read(path);
    let lines = text.strip_suffix('\n').unwrap().split('\n');
    let lines = change(lines.map(String::from).collect());
    fs::write(path, lines.join("\n") + "\n").unwrap();
}

fn append(path: &Path, lines: &[&str]) {
    let mut file = OpenOptions::new().append(true).open(path).unwrap();
    for line in lines {
        writeln!(file, "{line}").unwrap();
    }
}

fn insert_after(path: &Path, after: &str, line: &str) {
    edit(path, |lines| {
        lines
            .into_iter()
            .flat_map(|old| {
                let added = (old == after).then(|| line.to_string());
                std::iter::once(old).chain(added)
            })
            .collect()
    });
}

fn remove_lines(path: &Path, removed: &[&str]) {
    edit(path, |lines| {
        lines
            .into_iter()
            .filter(|line| !removed.contains(&line.as_str()))
            .collect()
    });
}

fn line_count(path: &Path) -> usize {
    read(path).lines().count()
}

fn check(root: &Path) -> Vec<String> {
    xtask::check(root).unwrap()
}

fn one_line(root: &Path) -> String {
    let lines = check(root);
    assert_eq!(lines.len(), 1, "expected one line, got {lines:#?}");
    lines.into_iter().next().unwrap()
}

fn assert_line(line: &str, prefix: &str, part: &str) {
    assert!(
        line.starts_with(prefix),
        "{line:?} lacks the prefix {prefix:?}"
    );
    assert!(line.contains(part), "{line:?} lacks {part:?}");
}

const OPENING: &str = "<!-- shared: review-issue-format -->";
const CLOSING: &str = "<!-- end shared -->";

#[test]
fn committed_source_passes() {
    assert_eq!(check(&workspace_root()), Vec::<String>::new());
}

#[test]
fn binary_is_silent_on_the_committed_source() {
    let output = Command::new(env!("CARGO_BIN_EXE_xtask"))
        .arg("check")
        .output()
        .unwrap();

    assert_eq!(output.status.code(), Some(0));
    assert_eq!(String::from_utf8_lossy(&output.stdout), "");
    assert_eq!(String::from_utf8_lossy(&output.stderr), "");
}

#[test]
fn text_between_source_markers_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    insert_after(&src.join("skills/merge-review/CONVERTER.md"), OPENING, "x");

    assert_line(
        &one_line(&src),
        "skills/merge-review/CONVERTER.md:",
        "the marker pair holds text, but the build fills it from \
         shared-blocks/review-issue-format.md",
    );
}

#[test]
fn linked_block_file_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    let block = src.join("shared-blocks/review-issue-format.md");
    fs::rename(&block, tmp.path().join("outside.md")).unwrap();
    symlink("../../outside.md", &block).unwrap();

    assert_eq!(
        one_line(&src),
        "review-issue-format: shared-blocks/review-issue-format.md is a link"
    );
}

#[test]
fn unknown_block_name_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    for skill in ["brainstorm", "handoff"] {
        append(
            &src.join("skills").join(skill).join("SKILL.md"),
            &["<!-- shared: ghost -->", CLOSING],
        );
    }

    assert_eq!(
        one_line(&src),
        "ghost: the block has no file shared-blocks/ghost.md"
    );
}

#[test]
fn single_use_block_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    remove_lines(
        &src.join("skills/merge-review/CONVERTER.md"),
        &[OPENING, CLOSING],
    );

    assert_eq!(
        one_line(&src),
        "review-issue-format: only skills/deep-review/SKILL.md uses the block"
    );
}

#[test]
fn unused_block_file_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    write(&src.join("shared-blocks/orphan.md"), "Orphan.\n");

    assert_eq!(
        one_line(&src),
        "orphan: no marker uses shared-blocks/orphan.md"
    );
}

#[test]
fn unclosed_marker_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    remove_lines(&src.join("skills/deep-review/SKILL.md"), &[CLOSING]);

    assert_line(
        &one_line(&src),
        "skills/deep-review/SKILL.md:",
        "has no closing marker",
    );
}

#[test]
fn stray_closing_marker_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    append(&src.join("skills/deep-review/SKILL.md"), &[CLOSING]);

    assert_line(
        &one_line(&src),
        "skills/deep-review/SKILL.md:",
        "a closing marker has no opening marker",
    );
}

#[test]
fn second_opening_marker_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    insert_after(&src.join("skills/deep-review/SKILL.md"), OPENING, OPENING);

    assert_line(
        &one_line(&src),
        "skills/deep-review/SKILL.md:",
        "a second opening marker comes before the closing marker of line",
    );
}

#[test]
fn claude_only_syntax_fails() {
    let n = line_count(&workspace_root().join("skills/handoff/SKILL.md"));
    for (line, message) in [
        (
            "${CLAUDE_PLUGIN_ROOT}/x",
            r#""${CLAUDE_" is Claude Code syntax"#,
        ),
        ("!`date`", r#""!`" is Claude Code syntax"#),
        ("$ARGUMENTS", r#""$ARGUMENTS" is Claude Code syntax"#),
        (
            "../x.md",
            r#""../" refers to a file outside the skill folder"#,
        ),
    ] {
        let tmp = TempDir::new().unwrap();
        let src = copy_source(tmp.path());
        append(&src.join("skills/handoff/SKILL.md"), &[line]);

        assert_eq!(
            one_line(&src),
            format!("skills/handoff/SKILL.md:{}: {message}", n + 1),
            "case: {line}"
        );
    }
}

#[test]
fn banned_text_in_a_block_file_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    append(
        &src.join("shared-blocks/review-issue-format.md"),
        &["../x.md"],
    );

    assert_line(
        &one_line(&src),
        "shared-blocks/review-issue-format.md:",
        "refers to a file outside the skill folder",
    );
}

#[test]
fn duplicate_file_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    fs::create_dir(src.join("skills/handoff/scripts")).unwrap();
    fs::copy(
        src.join("skills/deep-review/scripts/prepare-review.sh"),
        src.join("skills/handoff/scripts/prepare-review.sh"),
    )
    .unwrap();

    assert_eq!(
        one_line(&src),
        "skills/handoff/scripts/prepare-review.sh: same content as \
         skills/deep-review/scripts/prepare-review.sh. Make one a relative symlink to the other."
    );
}

#[test]
fn markdown_duplicating_a_non_markdown_file_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    fs::write(src.join("skills/merge-review/copy.md"), "plain text\n").unwrap();
    fs::write(src.join("skills/merge-review/copy.txt"), "plain text\n").unwrap();

    assert_eq!(
        one_line(&src),
        "skills/merge-review/copy.txt: same content as skills/merge-review/copy.md. \
         Make one a relative symlink to the other."
    );
}

#[test]
fn linked_file_passes() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    link(
        "../../deep-review/scripts/prepare-review.sh",
        &src.join("skills/handoff/scripts/prepare-review.sh"),
    );

    assert_eq!(check(&src), Vec::<String>::new());
}

#[test]
fn linked_folder_is_not_walked() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    link(
        "../deep-review/scripts",
        &src.join("skills/handoff/scripts"),
    );

    assert_eq!(check(&src), Vec::<String>::new());
}

#[test]
fn banned_text_through_a_link_fails() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    write(&src.join("hooks/notes.md"), "$ARGUMENTS\n");
    link("../../hooks/notes.md", &src.join("skills/handoff/NOTES.md"));

    assert_line(&one_line(&src), "skills/handoff/NOTES.md:1:", "$ARGUMENTS");
}

#[test]
fn linked_markdown_is_not_a_block_user() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    remove_lines(
        &src.join("skills/merge-review/CONVERTER.md"),
        &[OPENING, CLOSING],
    );
    link(
        "../deep-review/SKILL.md",
        &src.join("skills/merge-review/COPY.md"),
    );

    assert_eq!(
        one_line(&src),
        "review-issue-format: only skills/deep-review/SKILL.md uses the block"
    );
}

#[test]
fn dangling_markdown_link_yields_a_problem() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    link("missing.md", &src.join("skills/handoff/GONE.md"));

    assert_eq!(
        check(&src),
        vec!["skills/handoff/GONE.md: the link target is missing".to_string()]
    );
}

#[test]
fn link_outside_plugin_folders_yields_a_problem() {
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    let outside = tmp.path().join("outside.md");
    write(&outside, "text\n");
    link(
        outside.to_str().unwrap(),
        &src.join("skills/handoff/OUT.md"),
    );

    assert_eq!(
        check(&src),
        vec!["skills/handoff/OUT.md: the link target is outside hooks/, skills/, and shared-scripts/".to_string()]
    );
}

#[test]
fn unreadable_markdown_link_target_fails() {
    use std::os::unix::fs::PermissionsExt;

    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    let locked = tmp.path().join("locked.md");
    write(&locked, "text\n");
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();
    if fs::read(&locked).is_ok() {
        return;
    }
    link(
        locked.to_str().unwrap(),
        &src.join("skills/handoff/LOCKED.md"),
    );

    assert!(xtask::check(&src).is_err());
}

#[test]
fn banned_texts_are_checked_in_list_order() {
    let n = line_count(&workspace_root().join("skills/handoff/SKILL.md"));
    let tmp = TempDir::new().unwrap();
    let src = copy_source(tmp.path());
    append(
        &src.join("skills/handoff/SKILL.md"),
        &["../$ARGUMENTS", "../x.md"],
    );

    assert_eq!(
        one_line(&src),
        format!(
            "skills/handoff/SKILL.md:{}: \"$ARGUMENTS\" is Claude Code syntax",
            n + 1
        )
    );
}

#[test]
fn ignored_file_is_not_checked() {
    let tmp = TempDir::new().unwrap();
    let root = copy_source(tmp.path());
    git_init(&root);
    write(&root.join(".gitignore"), "TODO.md\nnotes/\n");
    write(&root.join("skills/handoff/TODO.md"), "See ../notes\n");
    write(&root.join("skills/handoff/notes/a.md"), "See ../notes\n");

    assert_eq!(check(&root), Vec::<String>::new());

    fs::remove_file(root.join(".gitignore")).unwrap();
    assert!(!check(&root).is_empty());
}
