//! Reads the stream-json log of the probe child, and checks what probe.sh promises.

use std::env;
use std::fs;

use serde_json::Value;

use crate::flow::Skill;
use crate::output::{Exit, Output};
use crate::paths;
use crate::text::{decode, from_os};

const NAME: &str = "skald probe-check";

/// Returns the texts that the skill's SKILL.md MUST hold, or the probe refuses the skill as
/// outdated: every option that a flow passes to the skill, and a word for a behavior that no option
/// shows.
fn required_texts(skill: Skill) -> &'static [&'static str] {
    match skill {
        Skill::Review => &[
            "--work-dir",
            "--base",
            "--spec",
            "--plan",
            "--label",
            "--min-sev",
            "--focus",
            "--no-fetch",
        ],
        Skill::Validate => &["unchecked"],
        Skill::Fix => &["--auto", "--min-sev", "--leave-choices", "declined"],
    }
}

fn read(path: &str) -> Option<String> {
    let bytes = fs::read(paths::os(path)).ok()?;
    Some(decode(String::from_utf8_lossy(&bytes).as_bytes()))
}

fn is_event(event: &Value, kind: &str) -> bool {
    event["type"] == kind
}

/// Finds the names of the review skills that the child lists, and adds a reason for each one that
/// is missing or ambiguous.
fn find_skills(init: &Value, reasons: &mut Vec<String>) -> Vec<(Skill, String)> {
    let names: Vec<&str> = init["skills"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|skill| match skill {
            Value::String(name) => name,
            skill => skill["name"].as_str().unwrap_or(""),
        })
        .collect();
    let mut found = Vec::new();
    for wanted in Skill::ALL {
        let skill = wanted.name();
        let suffix = format!(":{skill}");
        let prefixed: Vec<&str> = names
            .iter()
            .copied()
            .filter(|name| name.ends_with(&suffix))
            .collect();
        match prefixed[..] {
            _ if names.contains(&skill) => found.push((wanted, skill.to_string())),
            [name] => found.push((wanted, name.to_string())),
            [] => reasons.push(format!(
                "the child lacks the {skill} skill. Install it where a session in the worktree \
                 loads it."
            )),
            _ => reasons.push(format!(
                "the child lists {}, so the {skill} skill is ambiguous. Disable all but one.",
                prefixed.join(", ")
            )),
        }
    }
    found
}

/// Returns the folders that may hold the SKILL.md of a skill. The init event names no skill file.
/// It gives the path of each plugin, but for a bare skill it does not say which copy wins.
fn skill_roots(init: &Value, prefix: &str, worktree: &str) -> Vec<String> {
    if prefix.is_empty() {
        let config = env::var_os("CLAUDE_CONFIG_DIR").filter(|folder| !folder.is_empty());
        let config = config.map_or_else(
            || {
                let home = env::var_os("HOME").unwrap_or_default();
                paths::join(&from_os(&home), ".claude")
            },
            |folder| from_os(&folder),
        );
        return vec![paths::join(worktree, ".claude"), config];
    }
    let plugins = init["plugins"].as_array().into_iter().flatten();
    let path = plugins
        .filter(|plugin| plugin["name"] == prefix)
        .filter_map(|plugin| plugin["path"].as_str().filter(|path| !path.is_empty()))
        .next_back();
    path.map(str::to_string).into_iter().collect()
}

/// Returns the reason that the skill is outdated, if it is. The check reads the whole SKILL.md,
/// because argument hints do not change with every new behavior.
fn outdated(init: &Value, skill: Skill, name: &str, worktree: &str) -> Option<String> {
    let prefix = name.rsplit_once(':').map_or("", |(prefix, _)| prefix);
    for root in skill_roots(init, prefix, worktree) {
        let Some(text) = read(&format!("{root}/skills/{}/SKILL.md", skill.name())) else {
            continue;
        };
        let missing: Vec<&str> = required_texts(skill)
            .iter()
            .copied()
            .filter(|required| !text.contains(required))
            .collect();
        if !missing.is_empty() {
            return Some(format!(
                "the child's {name} skill is outdated: its SKILL.md lacks {}, which the run \
                 depends on. Install the same version of every review skill.",
                missing.join(", ")
            ));
        }
    }
    None
}

/// Returns the shell commands that the child ran.
fn shell_commands(events: &[Value]) -> Vec<&str> {
    events
        .iter()
        .filter(|event| is_event(event, "assistant"))
        .filter_map(|event| event["message"]["content"].as_array())
        .flatten()
        .filter(|item| is_event(item, "tool_use") && item["name"] == "Bash")
        .filter_map(|item| item["input"]["command"].as_str())
        .collect()
}

/// Prints one SKILL: line per required skill and returns 0, or prints one REASON: line per cause
/// and returns 1.
pub fn run(args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let usage = format!("Usage: {NAME} <log> <child-status> <worktree>");
    let [log, status, worktree] = args else {
        return Err(Exit::error(2, &usage));
    };
    let status: i32 = status.parse().map_err(|_| Exit::error(2, &usage))?;
    let text = read(log).ok_or_else(|| Exit::error(2, format!("cannot read {log}.")))?;
    let events: Vec<Value> = text
        .lines()
        .filter_map(|line| serde_json::from_str(line).ok())
        .filter(Value::is_object)
        .collect();
    let logs = paths::dirname(log);
    let mut reasons = Vec::new();
    if status != 0 {
        let errors = paths::join(logs, "probe.err");
        reasons.push(format!("the child session exited {status}. Read {errors}."));
    }

    // SessionStart hooks print their events before the init event.
    let is_init = |event: &&Value| is_event(event, "system") && event["subtype"] == "init";
    let mut found = Vec::new();
    match events.iter().find(is_init) {
        None => reasons.push(format!("the child printed no init event. Read {log}.")),
        Some(init) => {
            found = find_skills(init, &mut reasons);
            let names = found.iter();
            reasons
                .extend(names.filter_map(|(skill, name)| outdated(init, *skill, name, worktree)));
        }
    }

    let reply = paths::join(logs, "probe-reply.txt");
    let token = read(&paths::join(logs, "probe-token.txt"));
    let replied = token
        .zip(read(&reply))
        .is_some_and(|(token, reply)| reply.contains(token.trim()));
    if !replied {
        reasons.push(format!(
            "the child wrote no {reply} that holds the token of probe-token.txt, so it cannot \
             write in the work directory."
        ));
    }

    let ran = shell_commands(&events);
    for command in ["git status", "python3 --version"] {
        if !ran.iter().any(|line| line.contains(command)) {
            reasons.push(format!("the child ran no {command} with its shell tool."));
        }
    }

    match events.iter().rfind(|event| is_event(event, "result")) {
        None => reasons.push(format!("the child printed no result event. Read {log}.")),
        Some(result) => {
            for denial in result["permission_denials"]
                .as_array()
                .into_iter()
                .flatten()
            {
                let tool = match denial {
                    Value::String(tool) => tool,
                    denial => denial["tool_name"].as_str().unwrap_or(""),
                };
                reasons.push(format!("the settings denied the child the {tool} tool."));
            }
        }
    }

    if reasons.is_empty() {
        for (_, name) in found {
            output.print(format!("SKILL: {name}"));
        }
        return Ok(0);
    }
    let mut hint = String::from(
        "Check the permissions and additionalDirectories settings that a session in the \
         worktree loads.",
    );
    if !paths::exists(&paths::join(worktree, ".claude/settings.local.json")) {
        hint.push_str(
            " The git-ignored .claude/settings.local.json is absent from the worktree, so its \
             rules do not apply there.",
        );
    }
    reasons.push(hint);
    for reason in reasons {
        output.print(format!("REASON: {reason}"));
    }
    Ok(1)
}

#[cfg(test)]
mod tests {
    use std::process;

    use super::*;
    use crate::text::encode;

    #[test]
    fn read_keeps_a_character_that_looks_like_an_escaped_byte() {
        let file = env::temp_dir().join(format!("skald-probe-read-{}", process::id()));
        let path = from_os(file.as_os_str());
        fs::write(&file, "a\u{10FFC3}b").unwrap();
        let text = read(&path);
        fs::remove_file(&file).unwrap();
        assert_eq!(encode(&text.unwrap()), "a\u{10FFC3}b".as_bytes());
    }
}
