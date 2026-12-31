//! Records the validation and the fixes of the issues in a review directory. `triage_usage.txt`
//! describes the commands.

mod document;
mod fixes;
mod format;
mod git;
mod report;
mod status;
mod validation;

use crate::output::{Exit, Output};
use crate::paths;
use crate::text::number;
use document::{Document, Return};
use fixes::{Change, Fixes, NoteMode};
use format::{die, flat, sort_key};
pub use format::{rank, split_cells};
use report::Report;
use status::{STATUSES, first_id, is_design_level, needs_you, policy, render_status, shown_status};
pub use status::{design_level, is_ready, status_needs_user, status_without_fix};
use validation::Validation;

const USAGE: &str = include_str!("triage_usage.txt");
// shared-scripts/flow.py and the triage.py copies under skills/ also state these verdicts and the
// status rules in triage/status.rs.
pub const VERDICTS: [&str; 6] = [
    "open",
    "confirmed",
    "confirmed-alt",
    "rejected",
    "unclear",
    "unchecked",
];
/// The order decides the policy of an issue that several categories raised: the first one wins.
const POLICIES: [&str; 4] = ["behavior", "design", "performance", "style"];
/// Listed from the highest rank to the lowest. Any other severity ranks as Major.
// shared-scripts/flow.py, the triage.py copies under skills/, and
// skills/deep-review/scripts/prepare-review.sh also state this ranking.
pub const SEVERITIES: [&str; 4] = ["Blocking", "Major", "Suggestion", "Style"];

fn usage() -> Exit {
    Exit {
        code: 2,
        message: USAGE.trim_end_matches('\n').to_string(),
    }
}

type Command = fn(&str, &[String], &mut Output) -> Result<i32, Exit>;

/// Runs a command, and returns its exit code: 0 success, 1 error, 2 usage error, or 3 when a
/// rejected return file was kept.
pub fn run(args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let [command, folder, rest @ ..] = args else {
        return Err(usage());
    };
    let run_command: Command = match command.as_str() {
        "validate" => run_validate,
        "fix" => run_fix,
        "ingest" => run_ingest,
        "set" => run_set,
        "start" => run_start,
        "summary" => run_summary,
        "render" => run_render,
        _ => return Err(usage()),
    };
    if folder.is_empty() {
        return Err(usage());
    }
    if !paths::is_dir(folder) {
        return Err(die(format!(
            "no review directory at '{folder}'. Pass the folder that holds report.md."
        )));
    }
    run_command(&paths::real(folder), rest, output)
}

fn returns_folder(folder: &str) -> String {
    paths::join(folder, "returns")
}

fn return_files(returns: &str) -> Vec<String> {
    let mut names = paths::list(returns).unwrap_or_default();
    names.retain(|name| name.ends_with(".txt") && !name.starts_with('.'));
    names.sort();
    names
        .iter()
        .map(|name| format!("{returns}/{name}"))
        .collect()
}

fn make_returns(folder: &str) -> Result<String, Exit> {
    let returns = returns_folder(folder);
    paths::make_dirs(&returns).map_err(|_| {
        die(format!(
            "cannot create '{returns}'. Check that the review directory is writable."
        ))
    })?;
    Ok(returns)
}

/// Tells what kind of return a file holds: true for a fixer's, false for a validator's. Rejects a
/// file that holds neither or both.
fn is_fixer_return(ret: &mut Return, output: &mut Output) -> Option<bool> {
    if ret.blocks.is_empty() {
        ret.reject(
            output,
            "the file holds no return block. A block starts with an ID: line.",
        );
        return None;
    }
    let (mut verdicts, mut statuses, mut unsorted) = (false, false, false);
    for index in 0..ret.blocks.len() {
        let block = &ret.blocks[index];
        let (verdict, status) = (block.has("VERDICT"), block.has("STATUS"));
        if !verdict && !status {
            let number = index + 1;
            ret.reject(
                output,
                format!("block {number} has neither a VERDICT nor a STATUS line."),
            );
            unsorted = true;
        }
        verdicts |= verdict;
        statuses |= status;
    }
    if verdicts && statuses {
        ret.reject(
            output,
            "the file holds both VERDICT and STATUS lines. Write the return of a validator and \
             the return of a fixer to separate files.",
        );
        unsorted = true;
    }
    (!unsorted).then_some(statuses)
}

/// Records the return in validation.md or fixes.md, and saves that file without rendering
/// status.md. Sets `written` when the file changed. Returns the name of the file, or `None` when
/// the return is rejected.
fn ingest_return(
    folder: &str,
    path: &str,
    cites: bool,
    written: &mut bool,
    output: &mut Output,
) -> Result<Option<&'static str>, Exit> {
    let mut ret = Return::read(path, output)?;
    let Some(fixer) = is_fixer_return(&mut ret, output) else {
        return Ok(None);
    };
    if fixer {
        let mut fixes = Fixes::require(folder)?;
        fixes.ingest(&mut ret, &Validation::open(folder)?, output);
        if ret.bad {
            return Ok(None);
        }
        *written |= fixes.save_without_status()?;
        Ok(Some(Fixes::NAME))
    } else {
        let mut validation = Validation::require(folder)?;
        validation.ingest(&mut ret, &cites, output);
        if ret.bad {
            return Ok(None);
        }
        *written |= validation.save_without_status()?;
        Ok(Some(Validation::NAME))
    }
}

/// Records the return files, and returns the exit code. Without names, records every file.
fn ingest_files(
    folder: &str,
    names: &[String],
    cites: bool,
    quiet: bool,
    output: &mut Output,
) -> Result<i32, Exit> {
    let returns = returns_folder(folder);
    for name in names {
        let valid = |byte: u8| byte.is_ascii_alphanumeric() || byte == b'+' || byte == b'-';
        if name.is_empty() || !name.bytes().all(valid) {
            return Err(die(format!(
                "'{name}' is not a return file name. Pass names like LOG-2 or LOG-2+LOG-3."
            )));
        }
    }
    let files = if names.is_empty() {
        return_files(&returns)
    } else {
        names
            .iter()
            .map(|name| format!("{returns}/{name}.txt"))
            .collect()
    };
    let mut found = false;
    let mut code = 0;
    let mut written = false;
    let ingest = || -> Result<(), Exit> {
        for path in files {
            if !paths::is_file(&path) {
                if !names.is_empty() {
                    output.warn(format!("ERROR: no return file '{path}'."));
                    code = code.max(1);
                }
                continue;
            }
            found = true;
            let Some(name) = ingest_return(folder, &path, cites, &mut written, output)? else {
                output.warn(format!(
                    "ERROR: kept '{path}'. Run its subagent again, then run ingest again."
                ));
                code = 3;
                continue;
            };
            std::fs::remove_file(paths::os(&path)).map_err(|err| {
                die(format!(
                    "cannot delete '{path}': {}. {name} already holds the result, so delete the \
                     return file by hand.",
                    paths::reason(&err)
                ))
            })?;
        }
        Ok(())
    };
    let ingested = ingest();
    // One render covers every saved table, also when a later return stopped the loop.
    let rendered = if written {
        render_status(folder).map(drop)
    } else {
        Ok(())
    };
    ingested.and(rendered)?;
    if !found && names.is_empty() && !quiet {
        output.print(format!("No return files in '{returns}'."));
    }
    Ok(code)
}

fn run_ingest(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let cites = Report::read(folder)?.cites()?;
    ingest_files(folder, args, cites, false, output)
}

fn print_paths(returns: &str, spec: &str, plan: &str, output: &mut Output) {
    output.print(format!("RETURNS={returns}"));
    output.print(format!("SPEC={spec}"));
    output.print(format!("PLAN={plan}"));
}

fn run_validate(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    if !args.is_empty() {
        return Err(usage());
    }
    let report = Report::read(folder)?;
    git::check_ancestry(&report.target()?)?;
    let spec = report.resolve("Spec")?;
    let plan = report.resolve("Plan")?;
    let mut validation = Validation::open(folder)?;
    validation.extend(&report)?;
    let returns = make_returns(folder)?;
    let leftovers = !return_files(&returns).is_empty();
    if leftovers {
        validation.save()?;
    }
    print_paths(&returns, &spec, &plan, output);
    let mut code = 0;
    // Leftover returns go in first, so that a verdict from an earlier session is kept.
    if leftovers {
        code = ingest_files(folder, &[], report.cites()?, true, output)?;
        validation = Validation::open(folder)?;
    }
    validation.mark_unchecked(&report)?;
    validation.save()?;
    let open: Vec<_> = validation
        .table()
        .rows
        .iter()
        .filter(|row| row.get("verdict") == "open")
        .collect();
    for name in POLICIES {
        let rows: Vec<_> = open
            .iter()
            .filter(|row| policy(row.get("id")) == name)
            .collect();
        if !rows.is_empty() {
            output.print(format!("{name}:"));
        }
        for row in rows {
            output.print(row.text());
        }
    }
    output.print(format!("Open: {}", open.len()));
    Ok(code)
}

struct FixOptions {
    auto: bool,
    leave_choices: bool,
    floor: Option<String>,
}

fn fix_options(args: &[String]) -> Result<FixOptions, Exit> {
    let mut options = FixOptions {
        auto: false,
        leave_choices: false,
        floor: None,
    };
    let [others @ .., last] = &SEVERITIES;
    let names = format!("{}, or {last}", others.join(", "));
    let mut rest = args.iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--auto" if !options.auto => options.auto = true,
            "--leave-choices" if !options.leave_choices => options.leave_choices = true,
            "--min-sev" if options.floor.is_none() => {
                let Some(floor) = rest.next() else {
                    return Err(Exit::error(
                        2,
                        format!("--min-sev needs a severity: {names}."),
                    ));
                };
                if !SEVERITIES.contains(&floor.as_str()) {
                    return Err(Exit::error(
                        2,
                        format!(
                            "'{floor}' is not a severity. Pass {names} to --min-sev, spelled \
                             exactly."
                        ),
                    ));
                }
                options.floor = Some(floor.clone());
            }
            _ => return Err(usage()),
        }
    }
    Ok(options)
}

fn run_fix(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let options = fix_options(args)?;
    let report = Report::read(folder)?;
    let validation = Validation::open(folder)?;
    if validation.table().raw.is_none() {
        return Err(die(format!(
            "no validation.md in '{folder}'. Run validate-review on this review directory first."
        )));
    }
    let unvalidated: Vec<&str> = report
        .sections
        .iter()
        .filter(|section| {
            validation
                .table()
                .row_of_any(&section.ids)
                .is_none_or(|row| row.get("verdict") == "open")
        })
        .map(|section| section.ids[0].as_str())
        .collect();
    if !unvalidated.is_empty() {
        return Err(die(format!(
            "these issues have no verdict in validation.md: {}. Run validate-review on this review \
             directory, then run fix again.",
            unvalidated.join(", ")
        )));
    }
    git::check_ancestry(&report.target()?)?;
    let spec = report.resolve("Spec")?;
    let plan = report.resolve("Plan")?;
    let mut fixes = Fixes::open(folder)?;
    fixes.extend(&validation, &options)?;
    let returns = make_returns(folder)?;
    fixes.save()?;
    print_paths(&returns, &spec, &plan, output);
    // Leftover returns go in first, so that a fixer that finished is not reset to queued.
    let code = ingest_files(folder, &[], report.cites()?, true, output)?;
    let mut fixes = Fixes::require(folder)?;
    fixes.reset_stale()?;
    fixes.save()?;
    fixes.show_parts(&validation, output);
    Ok(code)
}

fn run_set(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let [id, settings @ ..] = args else {
        return Err(usage());
    };
    if id.is_empty() || settings.is_empty() {
        return Err(usage());
    }
    let (mut status, mut decision, mut note, mut reason) = (None, None, None, None);
    let mut note_mode = None;
    for setting in settings {
        let (key, value) = setting.split_once('=').unwrap_or(("", ""));
        let slot = match key {
            "status" => &mut status,
            "decision" => &mut decision,
            "reason" => &mut reason,
            "note" | "note+" => {
                note_mode = Some(if key == "note" {
                    NoteMode::Replace
                } else {
                    NoteMode::Append
                });
                &mut note
            }
            _ => {
                return Err(die(format!(
                    "unknown setting '{setting}'. Use status=, decision=, note=, note+=, or \
                     reason=."
                )));
            }
        };
        *slot = Some(value.to_string());
    }
    let mut piped: Vec<&mut String> = [&mut decision, &mut note, &mut reason]
        .into_iter()
        .flatten()
        .filter(|value| *value == "-")
        .collect();
    if piped.len() > 1 {
        return Err(die(
            "only one of decision=, note=, note+=, and reason= may be - (stdin).",
        ));
    }
    if let Some(value) = piped.first_mut() {
        **value = format::read_stdin()?;
    }
    let status = status.unwrap_or_default();
    let reason = reason.unwrap_or_default();
    match status.as_str() {
        "" | "queued" | "in-progress" if !reason.is_empty() => {
            return Err(die(
                "reason= applies only to status=skipped or status=blocked.",
            ));
        }
        "" | "queued" | "in-progress" => {}
        "skipped" | "blocked" if flat(&reason).is_empty() => {
            return Err(die(format!(
                "status={status} needs reason=<text> for the entry in fixes.md."
            )));
        }
        "skipped" | "blocked" => {}
        _ => {
            return Err(die(format!(
                "status '{status}' is not queued, in-progress, skipped, or blocked."
            )));
        }
    }
    let mut fixes = Fixes::require(folder)?;
    let change = Change {
        status,
        decision,
        note: note.unwrap_or_default(),
        note_mode,
        reason,
    };
    output.print(fixes.set(id, &change)?);
    fixes.save()?;
    Ok(0)
}

fn run_start(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    let [free] = args else {
        return Err(usage());
    };
    let digits = !free.is_empty() && free.bytes().all(|byte| byte.is_ascii_digit());
    if !digits || number(free) == 0 {
        return Err(die(format!(
            "'{free}' is not a positive whole number. Pass the cap on fixers minus the fixers \
             still running."
        )));
    }
    let mut fixes = Fixes::require(folder)?;
    let validation = Validation::require(folder)?;
    fixes.start(&validation, &returns_folder(folder), number(free), output)?;
    Ok(0)
}

fn run_summary(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    if !args.is_empty() {
        return Err(usage());
    }
    let validation = Validation::require(folder)?;
    let fixes = Fixes::open(folder)?;
    let rows = &validation.table().rows;
    let verdicts = VERDICTS.map(|verdict| {
        let count = rows
            .iter()
            .filter(|row| row.get("verdict") == verdict)
            .count();
        format!("{count} {verdict}")
    });
    output.print(format!("Verdicts: {}", verdicts.join(", ")));
    let shown: Vec<_> = rows
        .iter()
        .map(|row| {
            let fixes_row = fixes.table().row(first_id(row.get("id")));
            (row, shown_status(Some(row), fixes_row).to_string())
        })
        .collect();
    if fixes.table().raw.is_some() {
        let mut tally: Vec<(&str, usize)> = STATUSES.map(|status| (status, 0)).to_vec();
        for (_, status) in &shown {
            match tally.iter_mut().find(|(known, _)| known == status) {
                Some((_, count)) => *count += 1,
                None => tally.push((status, 1)),
            }
        }
        let counts: Vec<String> = tally
            .iter()
            .filter(|(_, count)| *count > 0)
            .map(|(status, count)| format!("{count} {status}"))
            .collect();
        let counts = if counts.is_empty() {
            "none".to_string()
        } else {
            counts.join(", ")
        };
        output.print(format!("Statuses: {counts}"));
    }
    let mut needs: Vec<_> = shown
        .iter()
        .filter(|(row, status)| needs_you(Some(row), status))
        .collect();
    needs.sort_by_key(|(row, _)| {
        let key = sort_key(row.get("severity"), first_id(row.get("id")));
        (!is_design_level(Some(row)), key)
    });
    if needs.is_empty() {
        output.print("Needs you: none");
        return Ok(0);
    }
    output.print("Needs you:");
    for (row, status) in needs {
        output.print(format!(
            "{} | {} | {status} | {}",
            row.get("id"),
            row.get("severity"),
            row.get("title")
        ));
    }
    Ok(0)
}

fn run_render(folder: &str, args: &[String], output: &mut Output) -> Result<i32, Exit> {
    if !args.is_empty() {
        return Err(usage());
    }
    if !render_status(folder)? {
        output.print("No validation.md, so no status.md.");
    }
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn usage_is_the_docstring_of_the_python_script() {
        let script = include_str!("../../../skills/validate-review/scripts/triage.py");
        assert_eq!(script.split("\"\"\"").nth(1), Some(USAGE));
    }
}
