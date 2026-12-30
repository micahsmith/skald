---
name: fix-review
description: Applies the fixes of a validated `deep-review` review directory, and records the results in the directory's `fixes.md`.
argument-hint: "[--auto] [--leave-choices] [--min-sev <severity>] [review-dir]"
disable-model-invocation: true
---

You are the coordinator. Fixers read and change the code. You run the triage script, hand out the
work, and collect the user's decisions.

## Rules

- You MUST NOT read source code, so that your context stays small. You MAY read `report.md`,
  `validation.md`, `fixes.md`, `git` output, and test output.
- Record each status and decision with `scripts/triage.py`, the only writer of `fixes.md`. Run the
  script; do not read it.
- The skill runs `python3 scripts/triage.py`, which needs Python 3.11 or later.
- All fixes land in the shared working tree. You MUST NOT commit, stage, stash, or switch branches.
  The user handles commits.
- Run at most 4 fixers at once.
- Free text MUST reach `set` on stdin, through `decision=-`, `note=-`, `note+=-`, or `reason=-` and
  a heredoc with a quoted delimiter. The shell expands backticks, `$(...)`, and `$VAR` inside double
  quotes.
- Run `fix` only in step 1. It returns every `in-progress` row to `queued`, so a later run would
  hand the work of a running fixer to a second fixer.
- A fresh session resumes from `fixes.md`. Start at step 1, and never ask the user which issues are
  done.

## Modes

Interactive mode is the default. The argument `--auto` selects automatic mode:

- You MUST NOT ask the user anything. Skip step 4.
- The review directory argument is REQUIRED. If it is missing, report the error and stop before you
  run any command, so that no file changes.
- The argument `--leave-choices` keeps each choice `awaiting-decision`.

The argument `--min-sev <severity>` sets a floor in interactive mode and in automatic mode alike.
`<severity>` is `Blocking`, `Major`, `Suggestion`, or `Style`. Both modes pass the floor to every
`triage.py fix` call, which then adds rows only for the issues at or above the floor. An issue below
the floor gets no row, and stays `validated` or `unchecked` until a run without the floor.

## Vocabulary

Each row of `fixes.md` has one status:

| Status | Meaning |
| --- | --- |
| `queued` | The issue is ready for a fixer. |
| `awaiting-decision` | The issue needs an answer from the user. |
| `in-progress` | A fixer is working on the issue. |
| `fixed` | The fix is applied. |
| `blocked` | No fixer could finish the issue. |
| `declined` | The fixer of an `unchecked` issue found a reason not to fix it, and changed nothing. |
| `skipped` | The user chose to leave the issue unfixed. |
| `rejected` | The validator disproved the issue, or found a reason not to fix it. No fix is planned. |
| `unclear` | The validator could neither confirm nor disprove the issue. No fix is planned. |

An issue is `unchecked` when `validation.md` shows that verdict. No validator judged the issue, so
its fixer checks the claim.

A row is deviating when its fix changes something that the spec or the plan states.
`validation.md` shows `yes` in its Deviates column.

## Steps

### 1. Start

The argument is the review directory: the folder named `<NN>-<label>` that holds `report.md`. In
interactive mode, if the argument is missing, find the directory by search.

<!-- shared: find-review-dir -->
<!-- end shared -->

Run the script first. The options MUST follow the review directory, because the script reads its
first argument as the directory. Add `--auto` in automatic mode, and `--leave-choices` and
`--min-sev <severity>` when the arguments hold them:

```sh
python3 scripts/triage.py fix <review-dir> [--auto] [--leave-choices] [--min-sev <severity>]
```

`fix` checks that every issue has a verdict and that `HEAD` contains the commit under review. It
creates `fixes.md`, or adds a row for each issue that has none. It records any return file that an
earlier session left, and returns each `in-progress` row to `queued`. Then it prints
`RETURNS=<path>`, `SPEC=<path>`, and `PLAN=<path>`, then the rows of each part that is not empty,
under these labels: `Approvals:`, `Choices:`, `Not Fixed:`, `Discuss:`, and `Queued:`. `SPEC` and
`PLAN` are absolute paths, or `none`. A `group:` line under a row names the issues that share its
root cause.

If `fix` exits 1 or 2, report its error and stop. Exit 3 means that it kept a rejected return file
from an earlier session, and printed its path. Delete that file, because its row is `queued` again.

List the uncommitted changes with `git status --porcelain` before any fixer starts. In interactive
mode, show the list to the user, state that the fixes will mix with those changes, and continue. In
automatic mode, keep the list for step 6.

### 2. Find the Test Commands

If the project guidance in your context already states the test commands, use them. Otherwise,
spawn one subagent to report them. This subagent SHOULD run on a small model (such as Haiku) when
the harness can choose one. It reports:

- The command that runs the full test suite.
- The command form that runs a single test file or test case.
- Whether several test runs can happen at once in one working tree. Shared databases, fixed ports,
  and shared build directories prevent this.

### 3. Fix

Start the first fixers now, and keep the pool running through step 4. Run
`python3 scripts/triage.py start <review-dir> <free>`, where `<free>` is the cap in the Rules minus
the fixers still running. `start` joins grouped `queued` rows into units. It also joins `unchecked`
`queued` rows that have no decision and the same files, up to 10 rows per unit. It starts at most
`<free>` units that share no file with a running unit, sets their rows to `in-progress`, and prints
each started unit.

Start one fixer per printed unit, on the model in its `model:` line. `mid-size` means a mid-size
model (such as Sonnet) when the harness can choose one. `session default` means your own model.
Give each fixer:

- The absolute path to [FIXER.md](FIXER.md), which the fixer MUST read first.
- The absolute path of the review directory.
- The `SPEC=` and `PLAN=` lines that `fix` printed.
- The unit's lines as `start` printed them. The `return:` line is the return path, and the `files:`
  lines are the footprint. The `note:`, `first fixer:`, `decision:`, and `fix:` lines of each row
  tell the fixer what to apply. The line `verdict: unchecked` tells the fixer to check the claim,
  and permits it to decline the issue.
- The test commands. If test runs cannot happen at once, tell the fixer to run no tests.

When a fixer returns, record its return, then run `start` again for the free slots:

```sh
python3 scripts/triage.py ingest <review-dir> <name>
```

`<name>` is the return file name without `.txt`. `ingest` sets each row to one of these:

- **`fixed`.** Nothing more to do.
- **`queued`.** The fix needs a file outside the footprint, and `ingest` added the file. Or the
  unit's first fixer returned `blocked`, and `ingest` marked the row for one retry. A later `start`
  gives the unit to a fresh fixer.
- **`blocked`.** A second fixer also returned `blocked`. In interactive mode, ask the user about it
  after the batch of step 4, as a Not Fixed row.
- **`declined`.** The fixer changed nothing, for the reason that `ingest` printed. In interactive
  mode, present the row after the last fixer returns, as a Not Fixed row of step 4.

If `ingest` prints an `ERROR`, it kept the return file. Run that fixer once more, then run `ingest`
again. If the second return also fails, report the error to the user, and set each row of the unit
to `blocked` with the error as `reason=-`.

When `start` prints `No queued unit can start`, wait for the next return. This step ends when
`start` prints `No queued rows.` and no fixer is running.

### 4. Decide

Skip this step in automatic mode.

Present the `Approvals:`, `Choices:`, and `Not Fixed:` parts as one batch while the first fixers
run. If your subagents block the conversation, present the batch right after the first fixer
returns. Read each row's entry in `validation.md` for its evidence, fix, and options. Omit any empty
part.

1. **Approvals.** State the fix and the risk for each row. The user MAY approve them all with one
   reply.
2. **Choices.** Present each choice in this shape, so that the user can see that the options
   exclude each other:

   ```markdown
   **LOG-2** Cache never expires. Pick one:
   - **A.** Expire each entry after a TTL. Simple, but stale entries live until the TTL ends.
   - **B.** Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.

   Recommend A, because every caller already passes a timestamp.
   ```

   Letter only options that exclude each other. Never letter steps that must all happen. Each option
   states the fix and its trade-off.
3. **Not Fixed.** Each `rejected`, `unclear`, `blocked`, and `declined` row, with its reason. The
   `- Reason:` line in `fixes.md` holds the reason of a `blocked` or `declined` row. The user MAY
   override any of them.

Apply each answer with `set`:

- An approved, decided, or overridden row becomes `queued`, with the decision in one sentence. A
  decision that picks an option MUST name its letter, as in `User chose B.`, because the fixer looks
  the option up by its letter. The decision for a `declined` row MUST state the fix in words, as in
  `User chose to split the function.`, because `validation.md` holds no options for it.
- A `rejected` or `declined` row that the user does not override keeps its status. Run nothing for
  it.
- Any other row that the user chooses to leave unfixed becomes `skipped`, with the user's reason.

```sh
python3 scripts/triage.py set <review-dir> LOG-2 status=queued decision=- <<'EOF'
User chose B.
EOF
python3 scripts/triage.py set <review-dir> SEC-1 status=skipped reason=- <<'EOF'
The user accepts the risk.
EOF
```

Run `start` for the new `queued` rows, as in step 3.

Then discuss each `Discuss:` row alone, one at a time. Present its fix from `validation.md`. For a
deviating row, also present the spec or plan section that the fix contradicts. Each discussion ends
with `status=queued` and a decision, or with `status=skipped` and a reason.

`Queued:` rows need no decision. Step 3 fixes them.

### 5. Verify

After the last fixer returns, run the tests yourself:

- In interactive mode, run the full test suite.
- In automatic mode, run the commands of the `- Tests:` lines of `fixes.md`, rather than the full
  test suite. A line's command is its text before the last ` — `, without surrounding backticks. A
  line with no ` — `, or with the command `none`, holds no command. Run each distinct command once.

If the project has no tests, or no line holds a command in automatic mode, skip this step and state
that in step 6.

Only `fixed` rows take part in the attribution, in both modes. Report a failure that matches only
rows with another status to the user, and leave it alone.

In interactive mode, attribute each failure to a row by footprint: match the failing file or test to
the files in the row's Files Touched in `fixes.md`. In automatic mode, attribute each failing
command to each row whose `- Tests:` line holds it. Send each failure to one fixer per row, once:

1. Run `python3 scripts/triage.py set <review-dir> <ID> status=in-progress`.
2. Start a fixer on the session default model. Give it the inputs of step 3, with the row's Files
   Touched as the footprint, `<RETURNS>/<ID>.txt` as its return path, and the failing test with its
   output.
3. When it returns, run `ingest <review-dir> <ID>`. In interactive mode, if the row is now
   `declined`, present it as a Not Fixed row of step 4.

Then run the full suite again. In automatic mode, instead run the commands that the `- Tests:` lines
of `fixes.md` hold after the repair fixers return. If a failure attributed to the row remains, set
the row to `blocked`, with the failing test as `reason=-`. A row that its repair fixer left
`declined` MUST keep that status: report its failure to the user instead. A failure that matches no
footprint may predate the fixes. Report it to the user and leave it alone.

### 6. Report

Delete the returns directory if it is empty: `rmdir <RETURNS>`. Then run the summary:

```sh
python3 scripts/triage.py summary <review-dir>
```

In interactive mode, give the user the `summary` output, the result of the test run, the review
directory, and a reminder that no change is committed.

In automatic mode, end with the uncommitted changes listed in step 1, the result of the test run,
and the "Needs you" lines of `summary`. Those lines list each row that is
`awaiting-decision`, `blocked`, or `unclear`, with its severity.
