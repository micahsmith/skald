---
name: validate-review
description: Validates every issue in a `deep-review` review directory, and records each verdict in the directory's `validation.md`.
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

Validators assign these fields to each issue. [VALIDATOR.md](VALIDATOR.md) holds the full criteria.

| Field | Value | Meaning |
| --- | --- | --- |
| Verdict | `open` | No validator has assessed the issue yet. |
| Verdict | `confirmed` | The issue is real and the proposed solution is sound. |
| Verdict | `confirmed-alt` | The issue is real, but another fix is better than the proposed solution. |
| Verdict | `rejected` | The validator disproved the issue. |
| Verdict | `unclear` | The validator could neither confirm nor disprove the issue. |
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

Search these bases in order:

1. A directory conventionally used for reviews (`reviews/` or similar).
2. An existing scratch directory at the repository root (`tmp/`, `temp/`, `scratch/`, or similar).
3. The repository root, or the current working directory if not in a repository.

In each base, look for review directories in `<base>/reviews/`. When the base is itself the reviews
directory, look directly in the base. A review directory is a folder named `<NN>-<label>` that
holds `report.md`. This command prints the report of the highest-numbered review directory in a
folder, or nothing:

```sh
(cd <folder> && ls [0-9]*-*/report.md 2>/dev/null | sort -n | tail -n 1)
```

Use the first base that holds a review directory, and the highest-numbered directory in that base.
Confirm the directory with the user before you continue.

<!-- end shared -->

Run the script first:

```sh
python3 scripts/triage.py validate <review-dir>
```

`validate` checks that `HEAD` contains the commit under review. It creates `validation.md`, or adds
an `open` row for each issue that has none. It records any return file that an earlier session
left. Then it prints `RETURNS=<path>`, `SPEC=<path>`, and `PLAN=<path>`, each `open` row, and
`Open: <n>`. `SPEC` and `PLAN` are absolute paths, or `none`.

If `validate` exits 1, report its error and stop. Exit 3 means that it kept a rejected return file
from an earlier session. That row stays `open`, so validate it with the others.

List the issues without reading the whole report:

```sh
grep -n -E '^### \[|^- \*\*(Severity|Location):\*\*' <review-dir>/report.md
```

A merged issue carries several IDs in its heading. Treat it as one issue, named by its first ID.

If `validate` printed `Open: 0`, go to step 4.

### 2. Find the Test Commands

If the project guidance in your context already states the test commands, use them. Otherwise,
spawn one subagent to report them. This subagent SHOULD run on a small model (such as Haiku) when
the harness can choose one. It reports:

- The command that runs the full test suite.
- The command form that runs a single test file or test case.
- Whether several test runs can happen at once in one working tree. Shared databases, fixed ports,
  and shared build directories prevent this.

### 3. Validate

Validate the `open` rows with a rolling pool. Start one validator per row until the cap in the
Rules is reached. When a validator returns, record its return, then start the next validator:

```sh
python3 scripts/triage.py ingest <review-dir> <ID>
```

Give each validator:

- The absolute path to [VALIDATOR.md](VALIDATOR.md), which the validator MUST read first.
- The absolute path of the review directory, and the first ID of its issue.
- Its return path, `<RETURNS>/<ID>.txt`.
- `SPEC` and `PLAN`, as `validate` printed them.
- The issue list from step 1, so that the validator can name issues that share a root cause.
- The test commands. If test runs cannot happen at once, tell the validator to run no tests.

If `ingest` prints an `ERROR`, it kept the return file. Run that validator once more, then run
`ingest` again. If the second return also fails, report the error to the user. The row stays
`open`.

### 4. Delete Temporary Tests

A validator MAY write a temporary test with `rrtmp` in its file name, and deletes it before it
returns. A validator that stops early can leave the file behind. So list the leftover files on every
run, even when no row was `open`, and delete each file listed:

```sh
git ls-files --others --exclude-standard | grep rrtmp
```

### 5. Summarize

End with the summary. Show its output to the user:

```sh
python3 scripts/triage.py summary <review-dir>
```

Then delete the returns directory if it is empty: `rmdir <RETURNS>`.
