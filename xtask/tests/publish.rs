mod common;

use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Stdio;

use common::{FILLED, write, write_minimal_source, write_mode};
use tempfile::TempDir;
use xtask::{DIST_BRANCH, Git, Published, publish};

/// `<tmp>/origin.git` is a bare repository. `<tmp>/clone` holds the minimal source, committed, and
/// its `origin` is `<tmp>/origin.git`.
struct Fixture {
    tmp: TempDir,
    env: Vec<(OsString, OsString)>,
    git: Git,
}

impl Fixture {
    fn new() -> Fixture {
        let tmp = TempDir::new().unwrap();
        let config = tmp.path().join("gitconfig");
        write(
            &config,
            "[user]\n\tname = Test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n",
        );
        let env = vec![
            ("GIT_CONFIG_GLOBAL".into(), config.into()),
            ("GIT_CONFIG_NOSYSTEM".into(), "1".into()),
        ];
        let git = Git::new(&env).unwrap();
        let fixture = Fixture { tmp, env, git };
        let origin = fixture.origin_dir();
        let clone = fixture.clone_dir();
        fixture.git(
            fixture.tmp.path(),
            &["init", "--quiet", "--bare", as_str(&origin)],
        );
        write_minimal_source(&clone);
        fixture.git(&clone, &["init", "--quiet"]);
        fixture.git(&clone, &["remote", "add", "origin", as_str(&origin)]);
        fixture.git(&clone, &["add", "--all"]);
        fixture.git(&clone, &["commit", "--quiet", "-m", "source"]);
        fixture
    }

    fn tmp_path(&self, rel: &str) -> PathBuf {
        self.tmp.path().join(rel)
    }

    fn origin_dir(&self) -> PathBuf {
        self.tmp_path("origin.git")
    }

    fn clone_dir(&self) -> PathBuf {
        self.tmp_path("clone")
    }

    fn publish(&self, root: &Path, message: &str) -> Result<Published, xtask::Error> {
        publish(root, message, &self.env)
    }

    /// Runs git in `dir` with the isolated config, and returns its stdout.
    fn git(&self, dir: &Path, args: &[&str]) -> String {
        let output = self
            .git
            .command(dir, args)
            .stderr(Stdio::piped())
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?} failed: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap()
    }

    fn origin(&self, args: &[&str]) -> String {
        let git_dir = format!("--git-dir={}", as_str(&self.origin_dir()));
        let mut all = vec![git_dir.as_str()];
        all.extend_from_slice(args);
        self.git(self.tmp.path(), &all)
    }

    fn dist_tip(&self) -> String {
        self.origin(&["rev-parse", DIST_BRANCH]).trim().to_string()
    }

    fn dist_files(&self) -> Vec<String> {
        self.origin(&["ls-tree", "-r", "--name-only", DIST_BRANCH])
            .lines()
            .map(String::from)
            .collect()
    }

    /// Returns the `--format` field `format` of the tip of `dist` on origin, trimmed.
    fn last_commit(&self, format: &str) -> String {
        let format = format!("--format={format}");
        self.origin(&["log", "-1", &format, DIST_BRANCH])
            .trim()
            .to_string()
    }

    fn show(&self, rel: &str) -> String {
        self.origin(&["show", &format!("{DIST_BRANCH}:{rel}")])
    }

    /// Publishes from `<tmp>/earlier`, a second clone, as an earlier CI run would. `<tmp>/clone`
    /// then holds no `dist` ref, so its own publish has to fetch the branch. Returns the new tip.
    fn earlier(&self) -> String {
        let earlier = self.tmp_path("earlier");
        self.git(
            self.tmp.path(),
            &[
                "clone",
                "--quiet",
                as_str(&self.clone_dir()),
                as_str(&earlier),
            ],
        );
        self.git(
            &earlier,
            &["remote", "set-url", "origin", as_str(&self.origin_dir())],
        );
        assert!(matches!(
            self.publish(&earlier, "m1"),
            Ok(Published::Commit(_))
        ));
        self.dist_tip()
    }
}

fn as_str(path: &Path) -> &str {
    path.to_str().unwrap()
}

#[test]
fn creates_the_branch_when_missing() {
    let fixture = Fixture::new();

    let published = fixture.publish(&fixture.clone_dir(), "m1");

    assert!(matches!(published, Ok(Published::Commit(_))));
    assert_eq!(
        fixture.dist_files(),
        [
            ".claude-plugin/plugin.json",
            "hooks/hooks.json",
            "skills/a/SKILL.md"
        ]
    );
    assert_eq!(fixture.last_commit("%P"), "");
    assert_eq!(fixture.last_commit("%B"), "m1");
    assert_eq!(fixture.show("skills/a/SKILL.md"), FILLED);
}

#[test]
fn appends_a_commit_when_changed() {
    let fixture = Fixture::new();
    let first = fixture.earlier();
    write(&fixture.clone_dir().join("skills/a/extra.md"), "2\n");

    let published = fixture.publish(&fixture.clone_dir(), "m2");

    assert!(matches!(published, Ok(Published::Commit(_))));
    assert_eq!(fixture.last_commit("%P"), first);
    assert_eq!(fixture.show("skills/a/extra.md"), "2\n");
}

#[test]
fn unchanged_build_makes_no_commit() {
    let fixture = Fixture::new();
    let first = fixture.earlier();

    let published = fixture.publish(&fixture.clone_dir(), "m2");

    assert!(matches!(published, Ok(Published::Unchanged)));
    assert_eq!(fixture.dist_tip(), first);
}

#[test]
fn removed_file_leaves_the_branch() {
    let fixture = Fixture::new();
    fixture.earlier();
    fs::remove_file(fixture.clone_dir().join("skills/a/SKILL.md")).unwrap();
    write(&fixture.clone_dir().join("skills/b/SKILL.md"), "b\n");

    let published = fixture.publish(&fixture.clone_dir(), "m2");

    assert!(matches!(published, Ok(Published::Commit(_))));
    assert_eq!(
        fixture.dist_files(),
        [
            ".claude-plugin/plugin.json",
            "hooks/hooks.json",
            "skills/b/SKILL.md"
        ]
    );
}

#[test]
fn executable_bit_is_kept() {
    let fixture = Fixture::new();
    write_mode(
        &fixture.clone_dir().join("skills/a/run.sh"),
        "echo run\n",
        0o755,
    );

    let published = fixture.publish(&fixture.clone_dir(), "m1");

    assert!(matches!(published, Ok(Published::Commit(_))));
    let listed = fixture.origin(&["ls-tree", DIST_BRANCH, "skills/a/run.sh"]);
    assert!(listed.starts_with("100755 blob"), "{listed}");
}

#[test]
fn caller_checkout_is_untouched() {
    let fixture = Fixture::new();
    fixture.earlier();
    let clone = fixture.clone_dir();
    write(&clone.join("skills/a/extra.md"), "2\n");
    write(&clone.join("staged.txt"), "staged\n");
    fixture.git(&clone, &["add", "staged.txt"]);
    write(&clone.join("untracked.txt"), "untracked\n");
    let head = fixture.git(&clone, &["rev-parse", "HEAD"]);
    let status = fixture.git(&clone, &["status", "--porcelain"]);

    let published = fixture.publish(&clone, "m2");

    assert!(matches!(published, Ok(Published::Commit(_))));
    assert_eq!(fixture.git(&clone, &["rev-parse", "HEAD"]), head);
    assert_eq!(fixture.git(&clone, &["status", "--porcelain"]), status);
}

#[test]
fn failed_build_pushes_nothing() {
    let fixture = Fixture::new();
    let first = fixture.earlier();
    write(
        &fixture.clone_dir().join("skills/a/SKILL.md"),
        "<!-- shared: nope -->\n<!-- end shared -->\n",
    );

    let published = fixture.publish(&fixture.clone_dir(), "m2");

    assert!(published.is_err());
    assert_eq!(fixture.dist_tip(), first);
}

#[test]
fn unreachable_origin_fails() {
    let fixture = Fixture::new();
    let missing = fixture.tmp_path("missing.git");
    fixture.git(
        &fixture.clone_dir(),
        &["remote", "set-url", "origin", as_str(&missing)],
    );

    let err = fixture.publish(&fixture.clone_dir(), "m1").unwrap_err();

    assert!(
        err.to_string()
            .contains(&format!("cannot read {DIST_BRANCH} from origin")),
        "{err}"
    );
}

#[test]
fn rejected_push_fails() {
    let fixture = Fixture::new();
    write_mode(
        &fixture.origin_dir().join("hooks/pre-receive"),
        "#!/bin/sh\nexit 1\n",
        0o755,
    );

    let err = fixture.publish(&fixture.clone_dir(), "m1").unwrap_err();

    assert!(
        err.to_string()
            .contains(&format!("origin rejected the push to {DIST_BRANCH}")),
        "{err}"
    );
    assert_eq!(
        fixture.origin(&["for-each-ref", &format!("refs/heads/{DIST_BRANCH}")]),
        ""
    );
}

#[test]
fn published_displays_the_outcome() {
    assert_eq!(Published::Unchanged.to_string(), "unchanged");
    assert_eq!(
        Published::Commit("abc".into()).to_string(),
        format!("published abc to {DIST_BRANCH}")
    );
}

#[test]
fn git_removes_the_namespace_variable() {
    let git = Git::new(&[]).unwrap();

    let command = git.command(Path::new("."), &["status"]);

    assert!(
        command
            .get_envs()
            .any(|(name, value)| name == "GIT_NAMESPACE" && value.is_none())
    );
}

#[test]
fn ignored_file_does_not_reach_dist() {
    let fixture = Fixture::new();
    let clone = fixture.clone_dir();
    write(&clone.join(".gitignore"), "*.secret\n");
    write(&clone.join("skills/a/key.secret"), "s\n");

    let published = fixture.publish(&clone, "m1");

    assert!(matches!(published, Ok(Published::Commit(_))));
    assert_eq!(
        fixture.dist_files(),
        [
            ".claude-plugin/plugin.json",
            "hooks/hooks.json",
            "skills/a/SKILL.md"
        ]
    );
}
