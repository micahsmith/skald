---
name: deep-review
description: Runs a read-only deep review of a branch with six focuses (security and privacy, performance, logic, compatibility, design, style) and writes a consolidated report.
argument-hint: "[target] [base] [--work-dir DIR] [--spec FILE] [--plan FILE] [--base DIR] [--label LABEL] [--min-sev SEVERITY] — base defaults to the project's base branch, else `main`/`master`"
disable-model-invocation: true
---

The review is read-only. It MUST NOT switch branches or touch the user's working tree, so it cannot
interfere with other work in progress.

## Arguments

The arguments name the branch under review (`TARGET`) and the branch to compare against (`BASE`).
Accept either positional references or plain language ("review this branch against the `dev`
branch").

- No reference: `TARGET` is the current branch.
- One reference: it is `TARGET`.
- Two references: the first is `TARGET` and the second is `BASE`.

If the user names no `BASE`, use the base branch that the project guidance in your context names,
such as a `Base branch: dev` line in `CLAUDE.md`. If the guidance names none, pass no `BASE`, so that
the prep script uses `main` or `master`.

The caller MAY also give these options, as flags or in plain language. Pass each one to the prep
script as the same flag:

- `--work-dir <dir>`: the folder that holds the spec, the plan, and the reviews of the work.
- `--spec <file>` and `--plan <file>`: the spec and the plan of the change. Pass `--spec none` when
  the change has no spec, so that the script does not look for one.
- `--base <dir>`: the folder that holds the reviews folder, when there is no work directory.
  `--base` always names a folder, never a branch. Pass the base branch to the prep script only as
  the positional `BASE`.
- `--label <label>`: the name of the review directory after its number.
- `--min-sev <severity>`: the floor, which is `Blocking`, `Major`, `Suggestion`, or `Style`. The
  review reports only the issues at or above the floor.

Pass `--no-fetch` to the prep script when the user asks to skip the fetch or is offline.

## Steps

### 1. Prepare

The prep script creates the review directory under the work directory, spec, plan, or `--base`
folder that the caller gave. If the caller gave none of them, pass `--base` with the first of these
that exists:

1. **Reviews Directory.** A directory conventionally used for reviews (`reviews/` or similar).
2. **Scratch Directory.** An existing scratch directory at the repository root (`tmp/`, `temp/`,
   `scratch/`, or similar, especially if git-ignored).
3. **Fallback.** The repository root, or the current working directory if not in a repository.

Use `mktemp` or a system temp directory only inside a script bundled with this skill.

Run the prep script with the resolved references and options:

```sh
bash scripts/prepare-review.sh [--no-fetch] [--label LABEL] [--work-dir DIR] [--spec FILE] \
  [--plan FILE] [--base DIR] [--min-sev SEVERITY] [TARGET] [BASE]
```

The script prints the values that later steps use: `WORKDIR`, `MERGE_BASE`, `TARGET_SHA`,
`DIFF_CMD`, `REVIEW_DIR`, `SPEC_PATH`, `PLAN_PATH`, the diffstat, the changed-file list, the report
header under `=== report header ===`, and `CLEANUP` when it created a worktree. `REVIEW_DIR` is the
new review directory, named `<NN>-<LABEL>`. If the script fails, report the cause to the user.

The script prints `STACK_PARENTS` when `TARGET` holds the commits of another local branch that
`BASE` lacks. If the user did not name `BASE`, stop and ask whether to review against the first
branch in that list. If the user agrees, run the `CLEANUP` command if there is one, then run
`rmdir "<REVIEW_DIR>"`. Then run the script again with the same options and with that branch as
`BASE`.

### 2. First Pass Summary

Spawn one subagent with the diffstat and the changed-file list. It SHOULD run on a small model (such as
Haiku) when the harness can choose one. It writes a 3-6 sentence plain-language summary of the
changes.

### 3. Parallel Fan-Out

Launch the six reviewers in parallel, as six `Agent` calls in one message. Give each reviewer the
same context and its own focus:

- `WORKDIR`, `MERGE_BASE`, `TARGET_SHA`, `DIFF_CMD`, the diffstat, and the changed-file list.
- `SPEC_PATH` and `PLAN_PATH`, the spec and the plan of the change, each when it is not `none`.
- The first pass summary from step 2.
- The floor, when the caller gave one.
- The issue format and its focus.
- The drop rule and the "Considered, Not Reported" table format, both as written below.

Pass each focus exactly as written below. You MUST NOT add example issues, suspected problems, or
areas to check, because you have not read the code and your guesses can bias what a reviewer
reports. Do not paste the diff into the prompts.

Each reviewer MUST run `DIFF_CMD` itself and read the whole diff, test files included. A reviewer
MAY read any code under `WORKDIR`. A reviewer is done when it has checked every changed hunk against
each item of its focus and has run its passes. Launch all six reviewers however small the diff is.
A reviewer MAY report "No issues found".

The six focuses:

- **Security and Privacy**
  - Leaked secrets
  - Injection threats
  - Authentication/authorization failures
  - Unsafe input handling
  - Unsafe handling of sensitive data
- **Performance**
  - Needless work or complexity
  - N+1 queries
  - Wasteful memory allocations or I/O ops
- **Logic**
  - Errors in logic
  - Mismatch with intent
  - Broken edge cases
  - Race conditions
  - Incorrect or incomplete error handling
  - Tests that pass for the wrong reason, or that leak state into later tests

  The logic reviewer MUST search in these passes, in order:

  1. **Line by line.** Read every changed hunk and the whole function around it. For each line, ask
     what input, state, or timing makes the line wrong. Bugs in unchanged lines of a changed
     function are in scope.
  2. **Removed behavior.** For each deleted or replaced line, name the rule it enforced. Then find
     where the new code enforces that rule. If no code does, report it.
  3. **Swallowed errors.** Find each catch, recover, or fallback that the diff adds or touches.
     Check that it logs or rethrows. Check that it does not also catch cancellation or interrupts.
  4. **Language traps.** Check the diff for the known traps of its language and framework.
  5. **Tests.** Check that each test's assertion holds because of the code under test, not because
     of a mock. Check that each test's teardown undoes its setup.
  6. **Gaps.** Re-read the diff one last time, looking only for issues not yet listed.
- **Compatibility**
  - Unintended breaks in backwards compatibility

  The compatibility reviewer MUST search in these passes, in order:

  1. **Callers.** For each changed function, find every caller. Check each caller against the new
     preconditions, return values, exceptions, and ordering.
  2. **Gaps.** Re-read the diff one last time, looking only for issues not yet listed.
- **Design**
  - The same fact kept in more than one place
  - Values that must agree but travel by separate paths
  - Defaults, parameters, branches, or fields that nothing uses
  - Fixes at the wrong depth

  The design reviewer MUST search in these passes, in order:

  1. **One fact, one place.** For each list, rule, number, order, or default that the diff writes,
     search the codebase for every other place that states the same fact. Report each copy that
     only a comment or a naming convention keeps in step. A test that fails when the copies
     disagree counts as a guard.
  2. **Values that travel together.** For each value that the diff passes between functions, check
     whether the receiver also needs a second value that arrives by another path. Report each pair
     that a caller can pass out of step.
  3. **Unused paths.** For each default, parameter, branch, or field that the diff adds, find a
     caller or an input that uses it. Report each one that nothing uses.
  4. **Altitude.** For each problem that the diff fixes, name its root cause. Then check whether the
     fix changes the mechanism that causes the problem or adds a special case beside it. Report a
     special case when a change to the shared mechanism would remove the problem.
  5. **Gaps.** Re-read the diff one last time, looking only for issues not yet listed.

  A design issue whose scenario needs a later edit is a Suggestion or a Style issue.
- **Style**
  - Non-idiomatic use of language or framework
  - Violation of existing codebase patterns
  - Illegible or hard to decipher code blocks
  - Excessive or trivial comments on well-written code
  - Violation of any rules provided in `AGENTS.md`, `CLAUDE.md`, and the like

  For each rule in those files that requires a test, the style reviewer MUST find the changed code
  that the rule covers. The reviewer reports each piece of that code that has no such test.

On top of their passes, each reviewer whose issue ID prefix the Issue Format section lists as
requiring a Failure Scenario MUST apply the scenario rule:

1. For each candidate problem, write the concrete scenario. For a logic, edge case, or error
   handling problem, write the input or state, then the wrong output or crash. For an intent or
   compatibility problem, write the behavior that a caller or the first pass summary expects, then
   the behavior the code gives. For a design problem, write a plausible later edit that changes
   only one copy or one path, then the wrong output or crash that follows.
2. Drop any candidate that has no concrete scenario.

Each reviewer reports only issues in its focus. A reviewer reports an issue that might belong to its
focus, even when the issue also belongs to another focus. Several reviewers MAY report the same
issue.

Every reviewer MUST apply the drop rule to each candidate in its focus. A reviewer MAY leave such a
candidate out of its issues for only these reasons:

- **False.** The reviewer checked the candidate, and the code does not behave as the candidate
  claims.
- **No scenario.** The candidate has no concrete scenario under the scenario rule. Only the
  reviewers that apply the scenario rule MAY use this reason.
- **Accepted by intent.** A spec, plan, or ticket that the reviewer read accepts this exact
  behavior. The reviewer MUST cite the document and the section.
- **Below floor.** The candidate's severity ranks below the floor. The ranks are Blocking, Major,
  Suggestion, then Style. Under a floor, a reviewer MUST drop every such candidate.

Any other doubt lowers the severity or the confidence of the issue. Such a doubt MUST NOT remove the
issue. Examples are "no current caller triggers it", "the cost is small", and "an earlier decision
seems related". The reviewer MUST state the doubt in the Confidence Note. The one exception is a
floor: a doubt that lowers the severity below the floor drops the candidate as `Below floor`.

Every reviewer MUST end its report with a "Considered, Not Reported" section. The section holds one
table row per dropped candidate:

```markdown
| Location | Candidate | Reason | Detail |
|---|---|---|---|
| `path/to/file.js:120` | One sentence that states the candidate | False | The evidence that the claim is false |
```

`Reason` is `False`, `No scenario`, `Accepted by intent`, or `Below floor`.
For `Accepted by intent`, `Detail` cites the document and the section. A reviewer that dropped no
candidate writes "None." under the heading.

### 4. Consolidated Report

Collate, deduplicate, and organize the six reports. Do not overrule a reviewer: every issue a
reviewer flags MUST reach the final report. Merge an issue raised by several reviewers into a single
entry that names every ID which reported it. A merged entry MUST have the heading
`### [A] [B] <title>`, with each ID in its own brackets and one space between them. A merged entry
MUST have a single Context block and at most one Failure Scenario. Rewrite each rather than concatenating versions from each reviewer.

Collect the "Considered, Not Reported" rows of all six reports into one table. Add a `Reviewer`
column that names the focus. Merge rows that describe the same candidate, and name every reviewer
that dropped it. Leave out a row when another reviewer reported the same problem as an issue. In
that case, add one sentence to the issue's Confidence Note. The sentence names the reviewer that
dropped the candidate and states that reviewer's reason. Keep every other row.

### 5. Final Report and Summary

Write the full report to `<REVIEW_DIR>/report.md`, beginning with the printed report header.

Report the file location to the user with a short summary of findings: the count of issues by
severity, the top-level blocking issues, and the count of rows in the "Considered, Not Reported"
table for each reason. Reproduce the entire report only when it contains three or fewer issues.

### 6. Cleanup

If the prep script returned a `CLEANUP` line, run that command to remove the worktree.

## Issue Format

Every reviewer MUST use this format for every issue. Write each issue in plain language. Use
technical terms that developers commonly know, and avoid other jargon. A reader MUST be able to
understand each issue from the report alone.

Use this format:

<!-- shared: review-issue-format -->

```markdown
### [SEC-1] <one-line title>
- **Severity:** Blocking | Major | Suggestion | Style
- **Confidence:** High | Medium | Low
- **Location:** `path/to/file.js:120-134`

<code snippet>

**Context:** Why this code exists: what the file or class is responsible for, what job this code
does for the work on the branch, and who consumes it. Do NOT describe the problem here. Write 3-6
sentences, grounded in code you have read. If the purpose is unclear, state plainly that the purpose
is unclear.

**Failure Scenario:** (REQUIRED when any ID in the heading is `LOG`, `COM`, or `DES`, OPTIONAL
otherwise)
The input, state, or expected behavior, then the wrong output, crash, or actual behavior. One or
two sentences.

**Issue Statement:** What is the problem and why is it a problem.

**Proposed Solution:** How the problem could be resolved, and why the proposed solution fixes it.
Propose ONE solution. If other fixes are also valid, name them in a separate sentence that starts
with "Alternatives:", joined by "or". A list of steps means steps that all happen; never use a
list for alternatives.

**Confidence Note:** (REQUIRED when Confidence is Medium or Low) Why confidence was not High and
what ambiguity or intent needs to be resolved in order to confirm status.
```

<!-- end shared -->

Use one ID prefix per focus:

- `SEC` for security and privacy
- `PERF` for performance
- `LOG` for logic
- `COM` for compatibility
- `DES` for design
- `STY` for style

Group issues by severity, blocking first. Open each report with a 2-3 sentence summary.

## Report Structure

The final report MUST use this format:

1. **Header.** The lines under `=== report header ===`, exactly as the prep script printed them.
2. **What This Branch Does.** The first pass summary from step 2.
3. **Summary.** Under the heading `## Summary` (level 2, no number), a table of issue counts per
   severity per focus followed by the list of blocking issues.
4. **Issues by Severity.** Issues in order: Blocking → Major → Suggestion → Style. Each issue keeps
   its ID and focus tag.
5. **Considered, Not Reported.** The merged table from step 4. Sort its rows by reason:
   `Accepted by intent` first, then `No scenario`, then `False`, then `Below floor`.
