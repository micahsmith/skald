//! POSIX path operations on text. They keep a path as the user wrote it where `std::path` would
//! change it, because the paths go into messages and files.

use std::path::PathBuf;
use std::{env, fs, io};

use crate::text::{from_os, to_os};

pub fn os(path: &str) -> PathBuf {
    PathBuf::from(to_os(path))
}

pub fn join(folder: &str, path: &str) -> String {
    if path.starts_with('/') {
        path.to_string()
    } else if folder.is_empty() || folder.ends_with('/') {
        format!("{folder}{path}")
    } else {
        format!("{folder}/{path}")
    }
}

pub fn basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or("")
}

pub fn dirname(path: &str) -> &str {
    let head = &path[..path.rfind('/').map_or(0, |index| index + 1)];
    let trimmed = head.trim_end_matches('/');
    if trimmed.is_empty() { head } else { trimmed }
}

/// Removes `.`, `..`, and repeated slashes without reading the file system.
pub fn normalize(path: &str) -> String {
    let root = match path.bytes().take_while(|byte| *byte == b'/').count() {
        0 => "",
        2 => "//",
        _ => "/",
    };
    let mut parts: Vec<&str> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." if parts.last().is_some_and(|last| *last != "..") => {
                parts.pop();
            }
            ".." if !root.is_empty() => {}
            _ => parts.push(part),
        }
    }
    let joined = format!("{root}{}", parts.join("/"));
    if joined.is_empty() {
        ".".to_string()
    } else {
        joined
    }
}

pub fn current_dir() -> String {
    env::current_dir().map_or_else(|_| "/".to_string(), |path| from_os(path.as_os_str()))
}

/// Reads the current folder only for a relative path.
fn from_current_dir(path: &str) -> String {
    if path.starts_with('/') {
        path.to_string()
    } else {
        join(&current_dir(), path)
    }
}

pub fn absolute(path: &str) -> String {
    normalize(&from_current_dir(path))
}

pub fn relative(path: &str, start: &str) -> String {
    let path = absolute(path);
    let start = absolute(start);
    let to: Vec<&str> = path.split('/').filter(|part| !part.is_empty()).collect();
    let from: Vec<&str> = start.split('/').filter(|part| !part.is_empty()).collect();
    let shared = to.iter().zip(&from).take_while(|(a, b)| a == b).count();
    let mut parts = vec![".."; from.len() - shared];
    parts.extend(&to[shared..]);
    if parts.is_empty() {
        ".".to_string()
    } else {
        parts.join("/")
    }
}

/// Resolves every symlink of `path`. A part that does not exist stays as it is.
pub fn real(path: &str) -> String {
    const MAX_LINKS: usize = 40;
    let full = from_current_dir(path);
    let mut rest: Vec<String> = full.split('/').rev().map(str::to_string).collect();
    let mut done = String::new();
    let mut links = 0;
    while let Some(part) = rest.pop() {
        match part.as_str() {
            "" | "." => continue,
            ".." => {
                done.truncate(done.rfind('/').unwrap_or(0));
                continue;
            }
            _ => {}
        }
        let next = format!("{done}/{part}");
        match fs::read_link(os(&next)) {
            Ok(target) if links < MAX_LINKS => {
                links += 1;
                let target = from_os(target.as_os_str());
                if target.starts_with('/') {
                    done.clear();
                }
                rest.extend(target.split('/').rev().map(str::to_string));
            }
            _ => done = next,
        }
    }
    if done.is_empty() {
        "/".to_string()
    } else {
        done
    }
}

pub fn is_file(path: &str) -> bool {
    os(path).is_file()
}

pub fn is_dir(path: &str) -> bool {
    os(path).is_dir()
}

pub fn exists(path: &str) -> bool {
    os(path).exists()
}

/// Tells whether `path` exists, and counts a broken symlink as existing.
pub fn is_present(path: &str) -> bool {
    fs::symlink_metadata(os(path)).is_ok()
}

pub fn list(folder: &str) -> io::Result<Vec<String>> {
    fs::read_dir(os(folder))?
        .map(|entry| entry.map(|entry| from_os(&entry.file_name())))
        .collect()
}

/// Creates `path` and each missing parent. An error names the folder that could not be made.
pub fn make_dirs(path: &str) -> Result<(), (String, io::Error)> {
    if is_dir(path) {
        return Ok(());
    }
    let parent = dirname(path);
    if !parent.is_empty() && parent != path && !exists(parent) {
        make_dirs(parent)?;
    }
    match fs::create_dir(os(path)) {
        Err(_) if is_dir(path) => Ok(()),
        result => result.map_err(|err| (path.to_string(), err)),
    }
}

/// Returns the message of `err` without the error number that `io::Error` adds.
pub fn reason(err: &io::Error) -> String {
    let text = err.to_string();
    match text.find(" (os error ") {
        Some(end) => text[..end].to_string(),
        None => text,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_follows_posix() {
        for (path, expected) in [
            ("", "."),
            ("a/./b//c", "a/b/c"),
            ("a/../..", ".."),
            ("/../a", "/a"),
            ("//a", "//a"),
            ("///a/", "/a"),
            ("../../x", "../../x"),
        ] {
            assert_eq!(normalize(path), expected, "{path}");
        }
    }

    #[test]
    fn dirname_and_basename_split_at_the_last_slash() {
        assert_eq!((dirname("/a"), basename("/a")), ("/", "a"));
        assert_eq!((dirname("a/b/"), basename("a/b/")), ("a/b", ""));
        assert_eq!((dirname("a"), basename("a")), ("", "a"));
    }

    #[test]
    fn relative_climbs_to_the_shared_folder() {
        assert_eq!(relative("/a/b/c", "/a/d"), "../b/c");
        assert_eq!(relative("/a", "/a"), ".");
    }
}
