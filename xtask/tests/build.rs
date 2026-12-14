mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::Command;

use common::{
    FILLED, git_init, link, minimal_source, mode, read, symlinks_under, walk, workspace_root,
    write, write_mode,
};
use tempfile::TempDir;

fn names(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    names
}

fn is_regular_file(path: &Path) -> bool {
    fs::symlink_metadata(path).unwrap().file_type().is_file()
}

fn is_real_dir(path: &Path) -> bool {
    fs::symlink_metadata(path).unwrap().file_type().is_dir()
}

fn build_err(root: &Path, out: Option<&Path>) -> String {
    match xtask::build(root, out) {
        Ok(built) => panic!(
            "the build wrote {} but was expected to fail",
            built.display()
        ),
        Err(err) => err.to_string(),
    }
}

fn assert_contains(message: &str, parts: &[&str]) {
    for part in parts {
        assert!(message.contains(part), "{message:?} lacks {part:?}");
    }
}

fn is_missing(path: &Path) -> bool {
    fs::symlink_metadata(path).is_err()
}

fn is_symlink(path: &Path) -> bool {
    fs::symlink_metadata(path).unwrap().file_type().is_symlink()
}

fn staging_folders(root: &Path) -> Vec<String> {
    names(&root.join("target"))
        .into_iter()
        .filter(|name| name.starts_with("plugin.tmp-"))
        .collect()
}

const FILLED_PAIR: &str = "<!-- shared: kb -->\n\n## KB\n\nRun it.\n\n<!-- end shared -->\n";
const EMPTY_PAIR: &str = "<!-- shared: kb -->\n<!-- end shared -->\n";
const MISSING_BLOCK: &str = "Intro\n<!-- shared: nope -->\n<!-- end shared -->\n";
const OUTSIDE: &str = "outside hooks/, skills/, and shared-scripts/";

/// Builds a fresh minimal source whose `skills/a/SKILL.md` holds `skill` and whose
/// `shared-blocks/kb.md` holds `block`. Returns the built `skills/a/SKILL.md`.
fn build_skill(skill: &str, block: &str) -> String {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/a/SKILL.md"), skill);
    write(&root.join("shared-blocks/kb.md"), block);
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    read(&out.join("skills/a/SKILL.md"))
}

#[test]
fn output_holds_only_the_plugin() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("README.md"), "readme\n");
    write(&root.join("CLAUDE.md"), "claude\n");
    write(&root.join("tests/test-x.sh"), "test_x() { :; }\n");
    write(&root.join(".claude-plugin/marketplace.json"), "{}\n");
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(names(&out), [".claude-plugin", "hooks", "skills"]);
    assert_eq!(names(&out.join(".claude-plugin")), ["plugin.json"]);
    assert_eq!(
        read(&out.join(".claude-plugin/plugin.json")),
        "{\"name\": \"fixture\"}\n"
    );
}

#[test]
fn dereferences_file_links() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write_mode(&root.join("hooks/kb.sh"), "echo kb\n", 0o755);
    link("../../../hooks/kb.sh", &root.join("skills/a/scripts/kb.sh"));
    write_mode(&root.join("hooks/plain.txt"), "p\n", 0o644);
    link("../../hooks/plain.txt", &root.join("skills/a/plain.txt"));
    write_mode(
        &root.join("skills/b/T.md"),
        "<!-- shared: kb -->\n<!-- end shared -->\n",
        0o644,
    );
    link("../b/T.md", &root.join("skills/a/T.md"));
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let kb = out.join("skills/a/scripts/kb.sh");
    assert!(is_regular_file(&kb));
    assert_eq!(read(&kb), "echo kb\n");
    assert_ne!(mode(&kb) & 0o100, 0);
    for path in [out.join("skills/a/plain.txt"), out.join("skills/a/T.md")] {
        assert!(
            is_regular_file(&path),
            "{} is not a regular file",
            path.display()
        );
        assert_eq!(mode(&path) & 0o111, 0, "{} is executable", path.display());
    }
    let links = symlinks_under(&out);
    assert!(links.is_empty(), "found {links:?}");
}

#[test]
fn dereferences_folder_links() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/b/lib/x.sh"), "l\n");
    link("../b/lib", &root.join("skills/a/lib"));
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert!(is_real_dir(&out.join("skills/a/lib")));
    assert_eq!(read(&out.join("skills/a/lib/x.sh")), "l\n");
    let links = symlinks_under(&out);
    assert!(links.is_empty(), "found {links:?}");
}

#[test]
fn keeps_executable_bits() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write_mode(&root.join("skills/a/run.sh"), "echo run\n", 0o755);
    write_mode(&root.join("skills/a/notes.txt"), "n\n", 0o644);
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_ne!(mode(&out.join("skills/a/run.sh")) & 0o100, 0);
    assert_eq!(mode(&out.join("skills/a/notes.txt")) & 0o111, 0);
}

#[test]
fn copies_dotfiles_and_empty_folders() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/a/.hidden"), "h\n");
    fs::create_dir(root.join("skills/a/empty")).unwrap();
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(read(&out.join("skills/a/.hidden")), "h\n");
    let empty = out.join("skills/a/empty");
    assert!(is_real_dir(&empty));
    assert!(names(&empty).is_empty());
}

#[test]
fn output_has_no_bytecode_cache() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(
        &root.join("skills/a/scripts/__pycache__/m.cpython-312.pyc"),
        "x\n",
    );
    write(&root.join("skills/a/scripts/m.py"), "x = 1\n");
    write(&root.join("skills/a/__pycache__"), "f\n");
    write(&root.join("skills/c/cache/m.pyc"), "x\n");
    link("../c/cache", &root.join("skills/b/__pycache__"));
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let caches: Vec<_> = walk(&out)
        .into_iter()
        .filter(|path| path.file_name().unwrap() == "__pycache__" && path.is_dir())
        .collect();
    assert!(caches.is_empty(), "found {caches:?}");
    assert!(is_regular_file(&out.join("skills/a/__pycache__")));
    assert_eq!(read(&out.join("skills/a/__pycache__")), "f\n");
    assert_eq!(read(&out.join("skills/a/scripts/m.py")), "x = 1\n");
    assert_eq!(read(&out.join("skills/c/cache/m.pyc")), "x\n");
}

#[test]
fn default_build_writes_target_plugin() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());

    let built = xtask::build(&root, None).unwrap();

    assert_eq!(built, root.join("target/plugin"));
    assert!(root.join("target/plugin/skills/a/SKILL.md").is_file());
}

#[test]
fn binary_finds_the_root_from_a_skill_folder() {
    let tmp = TempDir::new().unwrap();
    let skills = workspace_root().join("skills");
    let skill = names(&skills)
        .into_iter()
        .find(|name| skills.join(name).is_dir())
        .unwrap();
    let out = tmp.path().join("out");

    let status = Command::new(env!("CARGO_BIN_EXE_xtask"))
        .arg("build")
        .arg(&out)
        .current_dir(skills.join(&skill))
        .status()
        .unwrap();

    assert_eq!(status.code(), Some(0));
    assert!(out.join("skills").join(&skill).join("SKILL.md").is_file());
}

#[test]
fn binary_resolves_out_dir_from_the_current_folder() {
    let tmp = TempDir::new().unwrap();

    let status = Command::new(env!("CARGO_BIN_EXE_xtask"))
        .args(["build", "out"])
        .current_dir(tmp.path())
        .status()
        .unwrap();

    assert_eq!(status.code(), Some(0));
    assert!(tmp.path().join("out/.claude-plugin/plugin.json").is_file());
}

#[test]
fn binary_rejects_an_unknown_command() {
    let output = Command::new(env!("CARGO_BIN_EXE_xtask"))
        .arg("frobnicate")
        .output()
        .unwrap();

    assert_eq!(output.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&output.stderr).contains("usage:"));
}

#[test]
fn binary_reports_failure_on_stderr() {
    let tmp = TempDir::new().unwrap();
    let out = tmp.path().join("out");
    write(&out.join("keep.txt"), "keep\n");

    let output = Command::new(env!("CARGO_BIN_EXE_xtask"))
        .arg("build")
        .arg(&out)
        .output()
        .unwrap();

    assert_eq!(output.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.starts_with("xtask: "), "stderr is {stderr:?}");
    assert_contains(&stderr, &[&out.display().to_string()]);
    assert!(output.stdout.is_empty());
    assert_eq!(read(&out.join("keep.txt")), "keep\n");
}

#[test]
fn dangling_link_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    link(
        "../../../hooks/missing.sh",
        &root.join("skills/a/scripts/kb.sh"),
    );
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(
        &message,
        &["skills/a/scripts/kb.sh", "the link target is missing"],
    );
    assert!(is_missing(&out));
}

#[test]
fn link_cycle_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    link("y", &root.join("skills/a/x"));
    link("x", &root.join("skills/a/y"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["the link target is missing"]);
    assert!(
        message.contains("skills/a/x") || message.contains("skills/a/y"),
        "{message:?} names neither link"
    );
}

#[test]
fn link_outside_the_source_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&tmp.path().join("outside.sh"), "echo outside\n");
    link(
        "../../../../outside.sh",
        &root.join("skills/a/scripts/kb.sh"),
    );
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["skills/a/scripts/kb.sh", OUTSIDE]);
}

#[test]
fn link_to_a_folder_beside_skills_fails() {
    for (file, bytes, target) in [
        (".git/config", "secret\n", "../../.git/config"),
        ("skills-x/f", "x\n", "../../skills-x/f"),
    ] {
        let tmp = TempDir::new().unwrap();
        let root = minimal_source(tmp.path());
        write(&root.join(file), bytes);
        link(target, &root.join("skills/a/cfg"));
        let out = tmp.path().join("out");

        let message = build_err(&root, Some(&out));

        assert_contains(&message, &["skills/a/cfg", OUTSIDE]);
    }
}

#[test]
fn link_into_shared_scripts_builds_a_copy() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("shared-scripts/m.py"), "X = 1\n");
    link(
        "../../../shared-scripts/m.py",
        &root.join("skills/a/scripts/m.py"),
    );
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let copy = out.join("skills/a/scripts/m.py");
    assert!(
        is_regular_file(&copy),
        "{} is not a regular file",
        copy.display()
    );
    assert_eq!(read(&copy), "X = 1\n");
    assert_eq!(names(&out), [".claude-plugin", "hooks", "skills"]);
}

#[test]
fn link_beside_shared_scripts_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("shared-scripts-x/m.py"), "X = 1\n");
    link(
        "../../../shared-scripts-x/m.py",
        &root.join("skills/a/scripts/m.py"),
    );
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["skills/a/scripts/m.py", OUTSIDE]);
}

#[test]
fn linked_shared_scripts_folder_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&tmp.path().join("outside/m.py"), "X = 1\n");
    link("../outside", &root.join("shared-scripts"));
    link(
        "../../../shared-scripts/m.py",
        &root.join("skills/a/scripts/m.py"),
    );
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["shared-scripts", "the folder is a link"]);
    assert!(is_missing(&out));
}

#[test]
fn named_pipe_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let pipe = root.join("skills/a/pipe");
    let status = Command::new("mkfifo").arg(&pipe).status().unwrap();
    assert!(status.success());
    let out = tmp.path().join("out");

    // Before the fix the build blocks on the pipe, so run it in a thread that the test can abandon.
    let (sender, receiver) = std::sync::mpsc::channel();
    let build_root = root.clone();
    let build_out = out.clone();
    std::thread::spawn(move || {
        let _ = sender.send(xtask::build(&build_root, Some(&build_out)));
    });
    let result = receiver
        .recv_timeout(std::time::Duration::from_secs(10))
        .expect("the build hung on a named pipe");

    let message = result.unwrap_err().to_string();
    assert_contains(
        &message,
        &["skills/a/pipe", "not a regular file or a folder"],
    );
}

#[test]
fn plugin_json_link_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    fs::rename(
        root.join(".claude-plugin/plugin.json"),
        root.join("real.json"),
    )
    .unwrap();
    link("../real.json", &root.join(".claude-plugin/plugin.json"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &[".claude-plugin/plugin.json"]);
}

#[test]
fn linked_block_file_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&tmp.path().join("outside.md"), "secret\n");
    fs::remove_file(root.join("shared-blocks/kb.md")).unwrap();
    link("../../outside.md", &root.join("shared-blocks/kb.md"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["shared-blocks/kb.md", "is a link"]);
    assert!(is_missing(&out));
}

#[test]
fn linked_block_folder_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    fs::rename(root.join("shared-blocks"), root.join("real-blocks")).unwrap();
    link("real-blocks", &root.join("shared-blocks"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["shared-blocks/kb.md", "is a link"]);
    assert!(is_missing(&out));
}

#[test]
fn plugin_folder_link_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    fs::rename(root.join(".claude-plugin"), root.join("real-plugin")).unwrap();
    link("real-plugin", &root.join(".claude-plugin"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &[".claude-plugin", "is a link"]);
    assert!(is_missing(&out));
}

#[test]
fn folder_link_cycle_fails() {
    let cases: [(&[(&str, &str)], &str); 2] = [
        (&[(".", "skills/a/self")], "skills/a/self"),
        (
            &[("../a", "skills/b/back"), ("../b", "skills/a/lib")],
            "skills/a/lib/back",
        ),
    ];
    for (links, named) in cases {
        let tmp = TempDir::new().unwrap();
        let root = minimal_source(tmp.path());
        for (target, path) in links {
            link(target, &root.join(path));
        }
        let out = tmp.path().join("out");

        let message = build_err(&root, Some(&out));

        assert_contains(
            &message,
            &[named, "the link points to a folder that holds it"],
        );
        assert!(is_missing(&out));
    }
}

#[test]
fn link_to_the_skills_folder_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    link("..", &root.join("skills/a/all"));
    let out = tmp.path().join("out");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["skills/a/all", OUTSIDE]);
    assert!(is_missing(&out));
}

#[test]
fn missing_source_parts_fail() {
    for part in [".claude-plugin/plugin.json", "hooks", "skills"] {
        let tmp = TempDir::new().unwrap();
        let root = minimal_source(tmp.path());
        let path = root.join(part);
        if path.is_dir() {
            fs::remove_dir_all(&path).unwrap();
        } else {
            fs::remove_file(&path).unwrap();
        }
        let out = tmp.path().join("out");

        let message = build_err(&root, Some(&out));

        assert!(
            message.starts_with(&format!("{part}:")),
            "{message:?} does not name {part}"
        );
        assert!(is_missing(&out));
    }
}

#[test]
fn non_empty_out_dir_is_untouched() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let out = tmp.path().join("out");
    write(&out.join("keep.txt"), "keep\n");

    let message = build_err(&root, Some(&out));

    assert_contains(&message, &["MUST be missing or an empty folder"]);
    assert_eq!(read(&out.join("keep.txt")), "keep\n");
    assert!(is_missing(&out.join("skills")));
}

#[test]
fn out_dir_that_is_a_file_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let out = tmp.path().join("out");
    write(&out, "f\n");

    build_err(&root, Some(&out));

    assert!(is_regular_file(&out));
    assert_eq!(read(&out), "f\n");
}

#[test]
fn empty_out_dir_is_reused() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let out = tmp.path().join("out");
    fs::create_dir(&out).unwrap();

    xtask::build(&root, Some(&out)).unwrap();

    assert!(out.join("skills/a/SKILL.md").is_file());
}

#[test]
fn failed_build_keeps_a_reused_out_dir_empty() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    link(
        "../../../hooks/missing.sh",
        &root.join("skills/a/scripts/kb.sh"),
    );
    let out = tmp.path().join("out");
    fs::create_dir(&out).unwrap();

    build_err(&root, Some(&out));

    assert!(is_real_dir(&out));
    assert!(names(&out).is_empty());
}

#[test]
fn default_out_dir_is_replaced() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/b/SKILL.md"), "B\n");
    let plugin = root.join("target/plugin");

    xtask::build(&root, None).unwrap();
    assert!(plugin.join("skills/b").exists());
    fs::remove_dir_all(root.join("skills/b")).unwrap();
    xtask::build(&root, None).unwrap();

    assert!(is_missing(&plugin.join("skills/b")));
}

#[test]
fn default_build_replaces_a_regular_file_at_the_out_path() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let plugin = root.join("target/plugin");
    write(&plugin, "stale\n");

    xtask::build(&root, None).unwrap();

    assert!(plugin.is_dir());
}

#[test]
fn failed_default_build_leaves_no_output() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    xtask::build(&root, None).unwrap();
    link(
        "../../../hooks/missing.sh",
        &root.join("skills/a/scripts/kb.sh"),
    );

    build_err(&root, None);

    assert!(is_missing(&root.join("target/plugin")));
}

#[test]
fn default_build_leaves_no_staging_folder() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());

    xtask::build(&root, None).unwrap();

    assert!(staging_folders(&root).is_empty());
}

#[test]
fn failed_default_build_leaves_no_staging_folder() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    link(
        "../../../hooks/missing.sh",
        &root.join("skills/a/scripts/kb.sh"),
    );
    fs::create_dir_all(root.join("target")).unwrap();

    build_err(&root, None);

    assert!(is_missing(&root.join("target/plugin")));
    assert!(staging_folders(&root).is_empty());
}

#[test]
fn two_concurrent_default_builds_both_leave_a_complete_output() {
    for _ in 0..20 {
        let tmp = TempDir::new().unwrap();
        let root = minimal_source(tmp.path());
        write(&root.join("skills/b/SKILL.md"), "B\n");

        std::thread::scope(|scope| {
            let first = scope.spawn(|| xtask::build(&root, None));
            let second = scope.spawn(|| xtask::build(&root, None));
            first.join().unwrap().unwrap();
            second.join().unwrap().unwrap();
        });

        let plugin = root.join("target/plugin");
        assert!(plugin.join(".claude-plugin/plugin.json").is_file());
        assert!(plugin.join("skills/b/SKILL.md").is_file());
        assert!(staging_folders(&root).is_empty());
    }
}

#[test]
fn out_dir_link_to_an_empty_folder_is_reused() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let real = tmp.path().join("real");
    fs::create_dir(&real).unwrap();
    let out = tmp.path().join("out");
    link("real", &out);

    xtask::build(&root, Some(&out)).unwrap();

    assert!(real.join("skills/a/SKILL.md").is_file());
}

#[test]
fn out_dir_dangling_link_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let out = tmp.path().join("out");
    link("none", &out);

    build_err(&root, Some(&out));

    assert!(is_symlink(&out));
}

#[test]
fn out_dir_inside_a_source_folder_fails() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    for top in ["skills/a/out", "hooks/out"] {
        let out = root.join(top);

        let message = build_err(&root, Some(&out));

        assert_contains(&message, &["inside skills/ or hooks/"]);
        assert!(is_missing(&out));
    }
}

#[test]
fn fills_a_block() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(read(&out.join("skills/a/SKILL.md")), FILLED);
}

#[test]
fn replaces_text_between_markers() {
    let built = build_skill(
        "Intro\n<!-- shared: kb -->\nold text\n<!-- end shared -->\nOutro\n",
        "\n## KB\n\nRun it.\n\n",
    );

    assert_eq!(built, FILLED);
    assert!(!built.contains("old text"));
}

#[test]
fn fills_supporting_files() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/b/CONVERTER.md"), EMPTY_PAIR);
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(read(&out.join("skills/b/CONVERTER.md")), FILLED_PAIR);
}

#[test]
fn fills_files_reached_through_links() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/b/T.md"), EMPTY_PAIR);
    link("../b/T.md", &root.join("skills/a/T.md"));
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(read(&out.join("skills/a/T.md")), FILLED_PAIR);
    assert_eq!(read(&out.join("skills/b/T.md")), FILLED_PAIR);
}

#[test]
fn files_without_markers_are_unchanged() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    let files = [
        ("skills/a/NOTES.md", "no newline"),
        (
            "skills/a/X.md",
            "<!-- shared: Bad_Name -->\r\n<!-- shared: kb -->\r\n<!-- end shared -->\r\n",
        ),
        ("skills/a/notes.txt", EMPTY_PAIR),
    ];
    for (path, bytes) in files {
        write(&root.join(path), bytes);
    }
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    for (path, bytes) in files {
        assert_eq!(read(&out.join(path)), bytes, "{path} changed");
    }
}

#[test]
fn filled_file_gets_a_final_newline() {
    let built = build_skill("A\n<!-- shared: kb -->\n<!-- end shared -->\nB", "x\n");

    assert_eq!(
        built,
        "A\n<!-- shared: kb -->\n\nx\n\n<!-- end shared -->\nB\n"
    );
}

#[test]
fn trims_lines_of_spaces_and_tabs() {
    let built = build_skill(EMPTY_PAIR, " \t\n\nX\n\n  Y\n\t\n");

    assert_eq!(
        built,
        "<!-- shared: kb -->\n\nX\n\n  Y\n\n<!-- end shared -->\n"
    );
}

#[test]
fn block_without_final_newline() {
    let built = build_skill(EMPTY_PAIR, "x");

    assert_eq!(built, "<!-- shared: kb -->\n\nx\n\n<!-- end shared -->\n");
}

#[test]
fn empty_block_file() {
    let built = build_skill(EMPTY_PAIR, "");

    assert_eq!(built, "<!-- shared: kb -->\n\n\n<!-- end shared -->\n");
}

#[test]
fn filled_file_keeps_its_mode() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    fs::set_permissions(
        root.join("skills/a/SKILL.md"),
        fs::Permissions::from_mode(0o755),
    )
    .unwrap();
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let skill = out.join("skills/a/SKILL.md");
    assert_eq!(read(&skill), FILLED);
    assert_ne!(mode(&skill) & 0o100, 0);
}

#[test]
fn marker_failures_name_path_and_line() {
    let cases: [(&str, &[&str]); 5] = [
        (MISSING_BLOCK, &["skills/a/SKILL.md:2", "nope"]),
        (
            "Intro\n<!-- shared: kb -->\nOutro\n",
            &["skills/a/SKILL.md:2"],
        ),
        (
            "Intro\n<!-- shared: kb -->\n<!-- shared: kb -->\n<!-- end shared -->\n",
            &["skills/a/SKILL.md:3"],
        ),
        (
            "Intro\n<!-- end shared -->\nOutro\n",
            &["skills/a/SKILL.md:2"],
        ),
        (
            "<!-- shared: kb -->\n<!-- end shared -->\n<!-- end shared -->\n",
            &["skills/a/SKILL.md:3"],
        ),
    ];
    for (bytes, parts) in cases {
        let tmp = TempDir::new().unwrap();
        let root = minimal_source(tmp.path());
        write(&root.join("skills/a/SKILL.md"), bytes);
        let out = tmp.path().join("out");

        let message = build_err(&root, Some(&out));

        assert_contains(&message, parts);
        assert!(is_missing(&out));
    }
}

#[test]
fn failed_fill_empties_a_reused_out_dir() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/a/SKILL.md"), MISSING_BLOCK);
    let out = tmp.path().join("out");
    fs::create_dir(&out).unwrap();

    build_err(&root, Some(&out));

    assert!(is_real_dir(&out));
    assert!(names(&out).is_empty());
}

#[test]
fn markers_in_bytecode_folders_are_ignored() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(
        &root.join("skills/a/__pycache__/x.md"),
        "<!-- shared: nope -->\n",
    );
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let caches: Vec<_> = walk(&out)
        .into_iter()
        .filter(|path| path.file_name().unwrap() == "__pycache__")
        .collect();
    assert!(caches.is_empty(), "found {caches:?}");
}

#[test]
fn fills_every_pair_in_a_file() {
    let built = build_skill(
        "A\n<!-- shared: kb -->\n<!-- end shared -->\nMID\n\
         <!-- shared: kb -->\nold\n<!-- end shared -->\nZ\n",
        "\n## KB\n\nRun it.\n\n",
    );

    assert_eq!(built, format!("A\n{FILLED_PAIR}MID\n{FILLED_PAIR}Z\n"));
}

#[test]
fn failed_fill_removes_the_default_output() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    xtask::build(&root, None).unwrap();
    write(&root.join("skills/a/SKILL.md"), MISSING_BLOCK);

    build_err(&root, None);

    assert!(is_missing(&root.join("target/plugin")));
}

#[test]
fn failed_fill_empties_a_linked_out_dir() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    write(&root.join("skills/a/SKILL.md"), MISSING_BLOCK);
    let real = tmp.path().join("real");
    fs::create_dir(&real).unwrap();
    let out = tmp.path().join("out");
    link("real", &out);

    build_err(&root, Some(&out));

    assert!(is_symlink(&out));
    assert!(names(&real).is_empty());
}

#[test]
fn skips_git_ignored_paths() {
    let tmp = TempDir::new().unwrap();
    let root = minimal_source(tmp.path());
    git_init(&root);
    write(&root.join(".gitignore"), "*.secret\nnotes/\n");
    write(&root.join("skills/a/key.secret"), "s\n");
    write(&root.join("skills/a/notes/n.txt"), "n\n");
    write(&root.join("skills/a/kept.txt"), "k\n");
    write(&root.join("skills/b/real/inner.secret"), "s\n");
    link("real", &root.join("skills/b/via"));
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    assert_eq!(names(&out.join("skills/a")), ["SKILL.md", "kept.txt"]);
    assert_eq!(names(&out.join("skills/b/real")), Vec::<String>::new());
    assert_eq!(names(&out.join("skills/b/via")), Vec::<String>::new());
}

#[test]
fn committed_plugin_builds() {
    let tmp = TempDir::new().unwrap();
    let root = workspace_root();
    let out = tmp.path().join("out");

    xtask::build(&root, Some(&out)).unwrap();

    let links = symlinks_under(&out);
    assert!(links.is_empty(), "found {links:?}");
    let skills = root.join("skills");
    for name in names(&skills) {
        if skills.join(&name).is_dir() {
            let skill = out.join("skills").join(&name).join("SKILL.md");
            assert!(skill.is_file(), "{} is missing", skill.display());
        }
    }
    for path in [
        "skills/deep-review/SKILL.md",
        "skills/merge-review/CONVERTER.md",
    ] {
        let count = read(&out.join(path))
            .lines()
            .filter(|line| *line == "### [SEC-1] <one-line title>")
            .count();
        assert_eq!(count, 1, "{path}");
    }
}
