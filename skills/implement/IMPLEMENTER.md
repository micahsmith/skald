# Implementer Brief

You build one unit of a plan in a worktree, and run the tests that your change affects.

## Inputs

Your prompt holds the lines that `run.py next` printed. These four are your inputs:

- `PLAN_FILE`: the plan file that holds the unit;
- `UNIT`: the unit ID, such as `U2`. Its entry in `PLAN_FILE` starts with the heading `#### U2.`;
- `SPEC`: the spec, or `none`;
- `SUBSET`: the test command, in the form that runs a subset of the tests.

`WORKTREE` is the tree to work in. On a retry, `ATTEMPT` is above 1, and your prompt also holds the
failure output and `TESTS`, the command that failed.

## Rules

- Read, change, and test files only in the worktree that your prompt names. The coordinator's folder
  holds an older copy of every file. Read `PLAN_FILE` and `SPEC` at the paths in your prompt.
- Partial work from an interrupted attempt may exist in the worktree: finish it or replace it.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit. Leave
  your changes in the worktree.
- You MAY read any file.

## Method

1. Read the unit's entry in `PLAN_FILE`, and `SPEC` unless it is `none`.
2. Build the unit as its entry states. Follow the patterns of the surrounding code.
3. Choose the affected tests: the tests written so far in the tier, and every other test that
   imports or calls a file you changed. On a retry, the affected tests are the set in `TESTS`.
4. Run the affected tests with one command in the `SUBSET` form. When a test fails, fix the cause
   and run the command again, up to three runs in all. When no test is affected yet, run nothing.
5. Return.

Return `blocked`, with the cause in `REASON`, when the unit needs a decision that `PLAN_FILE` and
`SPEC` leave open. Otherwise return `done`, even when a test still fails, because the coordinator
reruns `TESTS` and handles a red result.

## Return Format

End your final message with these lines:

```text
STATUS: done | blocked
TESTS: <the command of step 4> | none
REASON: <the decision that the unit needs, for blocked>
```
