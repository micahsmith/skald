use std::ffi::OsString;
use std::fmt;
use std::fs;
use std::io;
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::{DIST_BRANCH, Error, build};

#[derive(Debug, PartialEq, Eq)]
pub enum Published {
    /// The build equals the tip of the branch, so nothing was committed or pushed.
    Unchanged,
    /// Holds the id of the pushed commit.
    Commit(String),
}

impl fmt::Display for Published {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Published::Unchanged => f.write_str("unchanged"),
            Published::Commit(commit) => write!(f, "published {commit} to {DIST_BRANCH}"),
        }
    }
}

/// Builds the plugin in `root` and pushes it to the `DIST_BRANCH` branch of `root`'s `origin`, as
/// one commit on top of the branch's tip. The commit has no parent when the branch is missing.
/// HEAD, the index, and the work tree of `root` stay unchanged, and the push never forces. Every
/// git command gets `git_env` added to its environment.
pub fn publish(
    root: &Path,
    message: &str,
    git_env: &[(OsString, OsString)],
) -> Result<Published, Error> {
    let scratch = Scratch::create()?;
    let out = build(root, Some(&scratch.0.join("plugin")))?;
    let mut git = Git::new(git_env)?;
    let git_dir = OsString::from_vec(git.run(root, &["rev-parse", "--absolute-git-dir"])?);

    let branch = format!("refs/heads/{DIST_BRANCH}");
    let tracking = format!("refs/remotes/origin/{DIST_BRANCH}");
    let listed = git.status(
        root,
        &["ls-remote", "--exit-code", "--heads", "origin", &branch],
    )?;
    let parent = match listed {
        Some(0) => {
            let refspec = format!("+{branch}:{tracking}");
            git.run(
                root,
                &["fetch", "--quiet", "--depth", "1", "origin", &refspec],
            )?;
            Some(git.text(
                root,
                &["rev-parse", "--verify", &format!("{tracking}^{{commit}}")],
            )?)
        }
        // ls-remote exits 2 when the branch is missing, and 128 when it cannot reach origin.
        Some(2) => None,
        _ => {
            return Err(Error::new(format!("cannot read {DIST_BRANCH} from origin")));
        }
    };

    git.env.push(("GIT_DIR".into(), git_dir));
    // The index file is missing, so git starts from an empty index and the tree holds exactly the
    // files of the build.
    git.env
        .push(("GIT_INDEX_FILE".into(), scratch.0.join("index").into()));
    git.run(&out, &["--work-tree=.", "add", "--all", "--force", "."])?;
    let tree = git.text(&out, &["write-tree"])?;
    if let Some(parent) = &parent
        && git.text(&out, &["rev-parse", &format!("{parent}^{{tree}}")])? == tree
    {
        return Ok(Published::Unchanged);
    }

    let mut args = vec!["commit-tree", tree.as_str()];
    if let Some(parent) = &parent {
        args.extend(["-p", parent]);
    }
    args.extend(["-m", message]);
    let commit = git.text(&out, &args)?;
    let pushed = git.status(&out, &["push", "origin", &format!("{commit}:{branch}")])?;
    if pushed != Some(0) {
        return Err(Error::new(format!(
            "origin rejected the push to {DIST_BRANCH}"
        )));
    }
    Ok(Published::Commit(commit))
}

/// A new folder under the system temporary folder, removed on drop.
struct Scratch(PathBuf);

impl Scratch {
    fn create() -> Result<Scratch, Error> {
        static COUNT: AtomicU64 = AtomicU64::new(0);
        let base = std::env::temp_dir();
        let base = std::path::absolute(&base).map_err(|err| Error::io(&base, err))?;
        loop {
            let count = COUNT.fetch_add(1, Ordering::Relaxed);
            let path = base.join(format!("xtask-publish-{}-{count}", process::id()));
            match fs::DirBuilder::new().mode(0o700).create(&path) {
                Ok(()) => return Ok(Scratch(path)),
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {}
                Err(err) => return Err(Error::io(&path, err)),
            }
        }
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Starts git with the variables that locate a repository removed, so an inherited `GIT_DIR`
/// cannot redirect it, and then `env` added. The removed variables are those of
/// `git rev-parse --local-env-vars` and `GIT_NAMESPACE`, which that list omits.
pub struct Git {
    removed: Vec<OsString>,
    env: Vec<(OsString, OsString)>,
}

impl Git {
    pub fn new(env: &[(OsString, OsString)]) -> Result<Git, Error> {
        let git = Git {
            removed: Vec::new(),
            env: Vec::new(),
        };
        let listed = git.run(Path::new("."), &["rev-parse", "--local-env-vars"])?;
        let mut removed: Vec<OsString> = listed
            .split(|&byte| byte == b'\n')
            .filter(|name| !name.is_empty())
            .map(|name| OsString::from_vec(name.to_vec()))
            .collect();
        removed.push("GIT_NAMESPACE".into());
        Ok(Git {
            removed,
            env: env.to_vec(),
        })
    }

    pub fn command(&self, dir: &Path, args: &[&str]) -> Command {
        let mut command = Command::new("git");
        for name in &self.removed {
            command.env_remove(name);
        }
        command
            .envs(self.env.iter().map(|(name, value)| (name, value)))
            .args(args)
            .current_dir(dir)
            .stdin(Stdio::null())
            .stderr(Stdio::inherit());
        command
    }

    /// Returns the stdout of git without its final newline. Fails unless git exits 0.
    fn run(&self, dir: &Path, args: &[&str]) -> Result<Vec<u8>, Error> {
        let output = self
            .command(dir, args)
            .output()
            .map_err(|err| Error::new(format!("git: {err}")))?;
        if !output.status.success() {
            return Err(Error::new(format!(
                "git {} failed with {}",
                args.join(" "),
                output.status
            )));
        }
        let mut stdout = output.stdout;
        if stdout.last() == Some(&b'\n') {
            stdout.pop();
        }
        Ok(stdout)
    }

    fn text(&self, dir: &Path, args: &[&str]) -> Result<String, Error> {
        Ok(String::from_utf8_lossy(&self.run(dir, args)?).into_owned())
    }

    /// Returns the exit code of git, or `None` when a signal ended it. Its stdout is discarded.
    fn status(&self, dir: &Path, args: &[&str]) -> Result<Option<i32>, Error> {
        let status = self
            .command(dir, args)
            .stdout(Stdio::null())
            .status()
            .map_err(|err| Error::new(format!("git: {err}")))?;
        Ok(status.code())
    }
}
