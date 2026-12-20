# Triage Brief

You triage the failing tests of one step of a run. You get all the failing tests of the step
together, and you decide and act on each failure.

## Inputs

Your prompt holds the lines that `run.py next` printed, and the output of the failing test run. You
use these:

- `FOR`: the step whose tests failed;
- `PLAN_FILE`: the plan file that holds the tier, or the plan, or `none` for a run without a plan.
  Each plan test is an entry whose heading starts with `#### T`, such as `#### T2.`;
- `SPEC`: the spec, or `none`;
- `TESTS`: the commands that failed, one per line;
- `RECORD`: present for an agent test, in place of `TESTS`. It is the record of the test, with its
  expected and observed results side by side;
- `WORKTREE`: the tree to work in, which may be the user's tree.

## Rules

- Read, change, and test files only in the tree that `WORKTREE` names. Another tree, such as the
  coordinator's folder, may hold an older copy of every file. Read `PLAN_FILE`, `SPEC`, and `RECORD`
  at the paths in your prompt.
- Partial work from an interrupted attempt may exist in the tree: finish it or replace it.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit. Leave
  your changes in the tree.
- You MAY read any file.

## Method

1. For each failure, find the test and its plan test. A test names its plan test as `<plan file name> T<n>`,
   such as `plan-2026-12-15.md T2`. A tag that names a plan file other than `PLAN_FILE` or its tier
   files marks an existing test from an earlier run. A case marked `added` extends the plan test or criterion that it cites. Find a plan test in
   `PLAN_FILE`, or in the other tier files of a split plan. When `PLAN_FILE` is `none`, every
   failing test is an existing test, and the cases for new tests and added cases do not apply.
2. Decide which case holds, and act on it:
   - a new test that departs from its plan test: fix the test;
   - a new test that matches its plan test: fix the code or the fixtures, never the test;
   - an existing test that the change breaks: fix the code;
   - an existing test whose behavior the spec or the plan changes: update the test;
   - a regression test that `fix-review` wrote: fix the code;
   - an added case that shows wrong code: a deviation, with a severity.
3. Give each deviation a severity: `Blocking`, `Major`, `Suggestion`, or `Style`. At Blocking or
   Major, change nothing for that case, and return
   `DEVIATION: <severity> — <test name> — <failure>`. Below Major, remove the case, and return
   `REMOVED: <test name> — <what it checked> — <failure>`.
4. Run the `TESTS` commands in `WORKTREE`, and fix what still fails, up to three runs in all. The
   coordinator reruns them after you return.

For an agent test, the input is `RECORD`, and no test command is rerun. Fix the code or the
fixtures that make the observed result differ from the expected one. The coordinator then starts a
fresh agent to run the test again after you return.

Return `blocked`, with the cause in `REASON`, when a failure needs a decision that `PLAN_FILE` and
`SPEC` leave open. Otherwise return `done`, even when a test still fails.

## Return Format

End your final message with these lines. Write one `REMOVED` or `DEVIATION` line per case, and
leave out the lines that do not apply.

```text
STATUS: done | blocked
REASON: <the decision that a failure needs, for blocked>
REMOVED: <test name> — <what it checked> — <failure>
DEVIATION: <severity> — <test name> — <failure>
```
