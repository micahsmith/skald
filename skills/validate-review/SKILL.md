---
name: validate-review
description: Validates the issues in a `deep-review` review directory, except those that only the style focus raised, and records the verdicts in the directory's `validation.md`.
argument-hint: "[review-dir]"
disable-model-invocation: true
---

You are the coordinator. Validators read the code and judge each issue. You run the triage script
and hand out the work.

## Rules

- You MUST NOT read source code, so that your context stays small. You MAY read `report.md`,
  `validation.md`, `git` output, and test output.
- You MUST NOT edit code or `report.md`. Record each verdict with `scripts/triage.py`, the only
  writer of `validation.md`. Run the script; do not read it.
- The skill runs `python3 scripts/triage.py`, which needs Python 3.11 or later.
- Ask the user nothing, apart from confirming a review directory found by search in step 1.
- Run at most 4 validators at once.

## Vocabulary

Validators assign these fields to each issue, apart from the verdicts `open` and `unchecked`, which
the script assigns. [VALIDATOR.md](VALIDATOR.md) holds the full criteria.

| Field | Value | Meaning |
| --- | --- | --- |
| Verdict | `open` | No validator has assessed the issue yet. |
| Verdict | `confirmed` | The issue is real and the proposed solution is sound. |
| Verdict | `confirmed-alt` | The issue is real, but another fix is better than the proposed solution. |
| Verdict | `rejected` | The validator disproved the issue, or found a reason not to fix it. |
| Verdict | `unclear` | The validator could neither confirm nor disprove the issue. |
| Verdict | `unchecked` | Only the style focus raised the issue, so no validator runs. Its fixer checks the claim. |
| Judgment | `mechanical` | One fix is plainly correct. |
| Judgment | `choice` | Several fixes are valid, and the user needs to choose one. |
| Judgment | `design` | The fix depends on a design decision that needs user input. |
| Risk | `low`, `medium`, `high` | The chance that the fix breaks behavior elsewhere. |
| Deviates | `yes`, `no` | Whether the fix changes a decision, an interface, a data shape, or an acceptance test that the spec or the plan states. `—` means that the report names neither. |

## Steps

### 1. Start

The argument is the review directory: the folder named `<NN>-<label>` that holds `report.md`. If
the argument is missing, find the directory by search.

<!-- shared: find-review-dir -->
<!-- end shared -->

Run the script first:

```sh
python3 scripts/triage.py validate <review-dir>
```

`validate` checks that `HEAD` contains the commit under review. It creates `validation.md`, or adds
an `open` row for each issue that has none. It records any return file that an earlier session
left, and gives each `open` style issue the verdict `unchecked`. Then it prints `RETURNS=<path>`,
`SPEC=<path>`, and `PLAN=<path>`, the `open` rows, and `Open: <n>`. `SPEC` and `PLAN` are absolute
paths, or `none`.

The `open` rows stand under the labels `behavior:`, `design:`, and `performance:`. The label above a
row is the policy of its issue. Take each policy from these labels, and never choose one yourself. A
label without rows is left out.

If `validate` exits 1, report its error and stop. Exit 3 means that it kept a rejected return file
from an earlier session and printed its path. Delete that file. Step 3 validates each of its rows
that is still `open`.

List the issues without reading the whole report:

```sh
grep -n -E '^### \[|^- \*\*(Severity|Location):\*\*' <review-dir>/report.md
```

A merged issue carries several IDs in its heading. Treat it as one issue, named by its first ID.

If `validate` printed `Open: 0`, go to step 4. Otherwise, if it printed no `behavior:` label, skip
step 2.

### 2. Find the Test Commands

If the project guidance in your context already states the test commands, use them. Otherwise,
spawn one subagent to report them. This subagent SHOULD run on a small model (such as Haiku) when
the harness can choose one. It reports:

- The command that runs the full test suite.
- The command form that runs a single test file or test case.
- Whether several test runs can happen at once in one working tree. Shared databases, fixed ports,
  and shared build directories prevent this.

### 3. Validate

Validate the `open` rows with a rolling pool:

| Policy | Validators | `<name>` of the return |
| --- | --- | --- |
| `behavior`, `design` | One per row | The first ID of the row, such as `LOG-2` |
| `performance` | One for each group of up to 10 rows, in the printed order | The first ID of each row, joined with `+`, such as `PERF-1+PERF-3` |

Start validators until the cap in the Rules is reached. When a validator returns, record its return,
then start the next validator:

```sh
python3 scripts/triage.py ingest <review-dir> <name>
```

Give each validator:

- The absolute path to [VALIDATOR.md](VALIDATOR.md), which the validator MUST read first.
- The absolute path of the review directory, its policy, and the first ID of each of its issues.
- Its return path, `<RETURNS>/<name>.txt`.
- `SPEC` and `PLAN`, as `validate` printed them.
- The issue list from step 1, so that the validator can name issues that share a root cause.
- For a `behavior` validator only, the test commands. If test runs cannot happen at once, tell the
  validator to run no tests.

If `ingest` prints an `ERROR`, it kept the return file and recorded none of its verdicts. Run that
validator once more on all of its rows, then run `ingest` again. If the second return also fails,
report the error to the user. The rows stay `open`.

### 4. Delete Temporary Tests

A `behavior` validator MAY write a temporary test with `rrtmp` in its file name, and deletes it
before it returns. A validator that stops early can leave the file behind. So list the leftover
files on every run, even when no row was `open`, and delete each file listed:

```sh
git ls-files --others --exclude-standard | grep rrtmp
```

### 5. Summarize

End with the summary. Show its output to the user:

```sh
python3 scripts/triage.py summary <review-dir>
```

Then delete the returns directory if it is empty: `rmdir <RETURNS>`.
