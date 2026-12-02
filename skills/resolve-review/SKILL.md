---
name: resolve-review
description: Triage and resolve issues from a `deep-review` report. Validates every issue, delegates simple low-risk fixes, walks through more complex review items, and tracks the status of review items.
argument-hint: "[report-path]"
disable-model-invocation: true
---

You are the coordinator. Subagents read and change the code. You handle verdicts, decisions, and
statuses.

## Rules

- You MUST NOT read source code, so that your context stays small. You MAY read the report, `git`
  status output, and test output.
- You alone edit the report, and only with `scripts/triage.sh`. Run the script; do not read it.
- Record each change in the report as soon as it happens, so that a fresh session can resume from
  the report alone.
- All fixes land in the shared working tree. You MUST NOT commit, stage, stash, or switch branches.
  The user handles commits.
- Run at most 4 subagents (validators or fixers) at once.
- Accept only a `deep-review` report. For findings from another review, tell the user to run
  `merge-review` first.

## Vocabulary

Validators assign a verdict, a judgment, and a risk to each issue. [VALIDATOR.md](VALIDATOR.md)
holds the full criteria.

| Field | Value | Meaning |
| --- | --- | --- |
| Verdict | `confirmed` | The issue is real and the proposed solution is sound. |
| Verdict | `confirmed-alt` | The issue is real, but another fix is better than the proposed solution. |
| Verdict | `rejected` | The validator disproved the issue. |
| Verdict | `unclear` | The validator could neither confirm nor disprove the issue. |
| Judgment | `mechanical` | One fix is plainly correct. |
| Judgment | `choice` | Several fixes are valid, and the user needs to choose one. |
| Judgment | `design` | The fix depends on a design decision that needs user input. |
| Risk | `low`, `medium`, `high` | The chance that the fix breaks behavior elsewhere. |

Each issue has one status at a time:

| Status | Meaning |
| --- | --- |
| `open` | No validator has assessed the issue. |
| `rejected` | The verdict is `rejected`. No fix is planned. |
| `unclear` | The verdict is `unclear`. No fix is planned. |
| `queued` | The issue is ready for a fixer. |
| `awaiting-decision` | The issue needs an answer from the user. |
| `in-progress` | A fixer is working on the issue. |
| `fixed` | The fix is applied. |
| `blocked` | The fixer could not finish. |
| `skipped` | The user chose to leave the issue unfixed. |

## Steps

### 1. Load the Report

The argument is the path to the report. If the argument is missing, look for the newest
`review-*.md` file. Search in this order:

1. A directory conventionally used for reviews (`reviews/` or similar).
2. An existing scratch directory at the repository root (`tmp/`, `temp/`, `scratch/`, or similar).
3. The repository root, or the current working directory if not in a repository.

If you found the report by search, confirm it with the user before you continue.

List the issues without reading the whole report:

```sh
grep -n -E '^### \[|^- \*\*(Severity|Location):\*\*' <report-path>
```

A merged issue carries several IDs in its heading. Treat the merged issue as one issue, and keep
every ID.

Check the working tree before any work starts:

- The report is named `review-<target>-<date>.md`. If the current branch differs from `<target>`,
  ask the user whether to continue.
- If `git status --porcelain` shows uncommitted changes, list them to the user. State that the fixes
  will mix with those changes. Then continue.

### 2. Build or Resume the Triage Table

Run the script:

```sh
bash scripts/triage.sh ingest <report-path>
bash scripts/triage.sh load <report-path>
```

`ingest` records any return file that an earlier session left. `load` adds the triage table if the
report has none, with every issue `open`. If the table lacks a row for an issue, `load` adds that
row as `open`. It prints the returns directory as `RETURNS=<path>`, then
each row that is not `fixed`, `rejected`, or `skipped`. Handle each row by its status:

| Status | Action |
| --- | --- |
| `open` | Validate the issue in step 3. |
| `queued` | Fix the issue in step 4. |
| `awaiting-decision`, `unclear`, `blocked` | Include the issue in the decision batch in step 5. |
| `in-progress` | The row is stale, because no fixer survives a session. See below. |

For each stale `in-progress` row, run `git status --porcelain -- <files>` on the files in the row.
Then set the status to `queued`. If any file has changes, append "partial fix may exist" to the
note with `note+=`, so that you never retype the existing note:

```sh
bash scripts/triage.sh set <report-path> <ID> status=queued note+=- <<'EOF'
Partial fix may exist.
EOF
```

### 3. Validate

First, find out how tests run. If the project guidance in your context already states the test
commands, use them. Otherwise, spawn one subagent to report. This subagent SHOULD run on a small
model (such as Haiku) when the harness can choose one. It reports:

- The command that runs the full test suite.
- The command form that runs a single test file or test case.
- Whether several test runs can happen at once in one working tree. Shared databases, fixed ports,
  and shared build directories prevent this.

Then validate the `open` issues with a rolling pool. Start one validator per issue until the cap in
the Rules is reached. When a validator returns, run
`bash scripts/triage.sh ingest <report-path> <ID>`, then start the next validator. Give each
validator:

- The absolute path to [VALIDATOR.md](VALIDATOR.md), which the validator MUST read first.
- The report path and the ID of its issue.
- Its return path, `<RETURNS>/<ID>.txt`.
- The issue list from step 1, so that the validator can name issues that share a root cause.
- The test commands. If test runs cannot happen at once, tell the validator to run no tests.

If `ingest` prints an `ERROR`, it keeps the return file. Run that subagent once more, then run
`ingest` again. If the second return also fails, report the error to the user. This rule also covers
steps 4 and 6.

A validator MAY write a temporary test when reading the code cannot settle an issue. Every temporary
test has `rrtmp` in its file name, and the validator deletes it before returning. A validator that
stops early can leave the file behind. So end this step by listing the leftover temporary tests,
even when no issue was `open`. Delete each file listed:

```sh
git ls-files --others --exclude-standard | grep rrtmp
```

### 4. Fix in Waves

Start the first wave as soon as validation ends. Do not wait for the user.

Keep fixers running as a pool. Run `bash scripts/triage.sh wave <report-path> <free>`, where
`<free>` is the cap in the Rules minus the subagents still running. It groups the queued issues that
share a root cause into units. It picks at most `<free>` units whose footprints share no file with
each other or with an `in-progress` unit, and it sets their issues to `in-progress`. For each unit,
it prints the IDs, the footprint, the notes, a `fix:` line for each issue the validator gave a
different fix, a `model:` line for a unit that a fixer already blocked once, and the return path. A unit of
several rows has a return path named for the first ID of every row, joined with `+`.

Start one fixer per unit. Each fixer SHOULD run on a mid-size model (such as Sonnet) when the
harness can choose one, except a unit with a `model:` line, which runs on the model that line
names. Give each fixer:

- The absolute path to [FIXER.md](FIXER.md), which the fixer MUST read first.
- The report path, and the unit's IDs, footprint, notes, `fix:` line, and return path, as `wave`
  printed them.
- The fix to apply to each issue: the validator's fix when `wave` printed a `fix:` line for the
  issue, the option the user chose when the note names one, and the proposed solution otherwise. A
  chosen option overrides the `fix:` line.
- The test commands. If test runs cannot happen at once, tell the fixer to run no tests.

When a fixer returns, run `ingest <report-path> <name>`, where `<name>` is its return file name
without `.txt`, such as `LOG-2+LOG-3`. It sets each issue to `fixed`, `queued`, or `blocked`. Then run
`wave` again for the free slots. Do not wait for the other fixers.
Handle each issue that is not `fixed` as follows:

- **`queued`.** Either the fix needs a file outside the footprint, and `ingest` added the file to
  the footprint, or the unit's first fixer returned `blocked`, and `ingest` appended that fixer's
  note to the row's Note. A later `wave` gives the unit to a fresh fixer. For the first cause, use
  the mid-size model. For the second, `wave` prints `model: session default`, so use that model.
  The report holds the retry, so you need not remember it.
- **`blocked`.** A second fixer also returned `blocked`. Include the issue in the decision batch.

Run `wave` after each return until it prints `No queued issues.` and no fixer is running. If it
prints that no queued unit can start, wait for the next return.

### 5. Ask the User in One Batch

Present every open decision in one message while the first wave runs. If your subagents block the
conversation, present the batch right after the first wave returns.

The batch has three parts. Omit any empty part.

1. **Approvals.** Every `awaiting-decision` issue whose judgment is `mechanical`. State the fix and the risk for each.
   The user MAY approve them all with one reply.
2. **Choices.** Every `choice` issue. Present each choice in this shape, so that the user can see
   that the options exclude each other:

   ```markdown
   **LOG-2** Cache never expires. Pick one:
   - **A.** Expire each entry after a TTL. Simple, but stale entries live until the TTL ends.
   - **B.** Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.

   Recommend A, because every caller already passes a timestamp.
   ```

   Letter only options that exclude each other. Never letter steps that must all happen. Each option
   states the fix and its trade-off.
3. **Not Fixed.** Every `rejected`, `unclear`, and `blocked` issue, each with its reason. The user
   MAY override any of them. An overridden issue becomes `queued`.

Apply each answer with `set`. An approved or decided issue becomes `queued`, with the decision in
its note. A declined issue becomes `skipped`, with the user's reason. Keep each note to one or two
sentences, and do not repeat the validator's evidence, which the report already holds:

```sh
bash scripts/triage.sh set <report-path> LOG-2 status=queued note=- <<'EOF'
User chose A.
EOF
bash scripts/triage.sh set <report-path> SEC-1 status=skipped reason=- <<'EOF'
The user accepts the risk.
EOF
```

Free text MUST go to `set` on stdin, through `note=-`, `note+=-`, or `reason=-` and a heredoc with a quoted
delimiter. The shell expands backticks, `$(...)`, and `$VAR` inside double quotes.

Fix the new `queued` issues in further waves.

Discuss the `design` issues last, one at a time. Each discussion ends with a decision (`queued`) or
with `skipped`.

### 6. Verify

After the last wave, run the full test suite yourself.

Attribute each failure to an issue by footprint: match the failing file or test to the files each
fixer touched, which the triage table lists. Send the failure back to one fixer for that issue, on
the session default model. Set the issue to `in-progress` first, give the fixer the issue's return
path, and run `ingest <report-path> <name>` when it returns. If the suite fails again, set the issue to `blocked`, with
the failing test as the reason. You MUST pass that reason as `reason=-` on stdin, through a quoted
heredoc. A failure that matches no footprint may predate the fixes. Report it to the user and leave
it alone.

If the project has no tests, state that in the final summary.

### 7. Report

Run `bash scripts/triage.sh load <report-path>` for the final rows. Give the user a short summary:

- The count of issues per status.
- Every issue that is still `blocked`, `unclear`, or `awaiting-decision`, with its reason.
- The result of the full test suite.
- The report path, and a reminder that no change is committed.

Then delete the returns directory if it is empty: `rmdir <RETURNS>`.
