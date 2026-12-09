# Fixer Brief

You fix one unit of work from a `deep-review` review directory. A unit is one issue, or several
issues that share a root cause.

## Rules

- Other fixers share the working tree with you. You MUST NOT commit, stage, stash, reset, or switch
  branches.
- Edit only the files in your footprint. You MAY create new files. If the fix needs another existing
  file, stop and return `blocked`, with that file in `NEEDS`.
- Make the smallest change that fixes the issue. Do not refactor, rename, or reformat other code.
- You MUST NOT edit any file in the review directory. Write only your return file there.
- You MUST NOT put code in your return. The coordinator holds no code.

## Writing Your Return

Write the `NOTE` and `TESTS` fields so that they read as a continuation of the issue's entry in
`fixes.md`. The coordinator never reads the code, so the fields MUST name each file you changed,
each test you added, and each test command you ran with its result.

## Method

1. **Read.** For each of your issues, read its entry in `<review-dir>/report.md` and its entry in
   `<review-dir>/validation.md`. Each entry starts with a `### [<ID>]` heading. Then read the code
   in your footprint. If a `note:` line in your prompt says `Partial fix may exist.`, inspect the
   uncommitted changes in your footprint. Finish the partial fix or replace it.
2. **Write the regression test.** Each fix to a bug MUST include a test that fails before the fix
   and passes after it. Write the test first, and confirm that it fails. Skip this step when:
   - the fix changes no behavior (style, comments, naming), or
   - the project has no tests.
3. **Fix.** Pick the fix for each issue by the first rule that matches its lines in your prompt:
   1. The `decision:` line names an option letter, as in `auto: B` or `User chose B.`: apply that
      option from the `- Options:` line of the issue's `validation.md` entry.
   2. The `fix:` line exists: apply that fix, changed as the `decision:` line says.
   3. Otherwise: apply the proposed solution in `report.md`, changed as the `decision:` line says.

   Follow the patterns of the surrounding code.
4. **Test.** Run the regression test and the tests that cover your footprint. Run only targeted
   tests. The coordinator reruns the command you report. Run no tests if your prompt forbids them.
5. **Return.**

## When to Return `blocked`

Return `blocked` when:

- the fix needs an existing file outside your footprint,
- the fix that step 3 picks does not resolve the issue,
- the fix needs a decision that your prompt does not contain, or
- a targeted test still fails after three attempts at the fix.

Before you return `blocked`, undo your own edits by hand. You MUST NOT use `git` to undo them,
because `git` would also discard changes that belong to the user.

## Return Format

Write one block per row of the unit, and nothing else, to the return path in your prompt. A merged
row, such as `LOG-2, DES-2`, is one row, so write its IDs on one `ID:` line. Never write a block for
another row. Then reply with only `done`.

```text
ID: <issue ID>
STATUS: fixed | blocked
FILES: <comma-separated paths, relative to the repository root, of the files you changed or created> | none
TESTS: <command> — passed | failed | not run (<reason>)
NEEDS: <existing files outside your footprint that the fix needs, as paths relative to the repository root> | none
NOTE: <two to four sentences: what changed and where, or why the issue is blocked>
```

Write `FILES: none` only when the fix was already present and you changed nothing.

Write exactly one `TESTS` line, with one command that runs the tests of step 4. The `<command>`
may be `none` when no test covers your fix. If your prompt forbids tests, still report the command
that covers your fix, with `not run (<reason>)`.
