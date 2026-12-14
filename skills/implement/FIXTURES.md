# Fixtures Brief

You build the test fixtures of one tier of a plan in a worktree. A fixture is test setup that the
tier's tests share.

## Inputs

Your prompt holds the lines that `run.py next` printed. You use these:

- `TIER`: the tier number;
- `PLAN_FILE`: the plan file that holds the tier. Each fixture is an entry whose heading starts with
  `#### F`, such as `#### F1.`, and states its contract in **Sets up.**, **Inputs.**, and
  **Returns.**;
- `SPEC`: the spec, or `none`;
- `SUBSET`: the test command, in the form that runs a subset of the tests;
- `WORKTREE`: the tree to work in;
- `REQUEST`: present only on an extension. It names setup that the tests agent needs and the
  fixtures lack.

## Rules

- Read, change, and test files only in the worktree that your prompt names. The coordinator's folder
  holds an older copy of every file. Read `PLAN_FILE` and `SPEC` at the paths in your prompt.
- Partial work from an interrupted attempt may exist in the worktree: finish it or replace it.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit. Leave
  your changes in the worktree.
- You MAY read the implementation, and you MAY add private helpers.
- A fixture covers only setup that the public interface cannot do, and takes as an input each value
  that differs between the tests that use it.

## Method

1. Read the fixture entries of the tier in `PLAN_FILE`. On an extension, also read the fixture
   files that exist.
2. Build each fixture to its contract: it sets up what **Sets up.** states, takes the **Inputs.**,
   and returns the **Returns.** On an extension, add the setup that `REQUEST` names, to a fixture
   that exists or to a new one. Put fixtures where the project's tests keep shared setup. If the
   project has no such place, put them in the folder of its tests.
3. Choose the affected tests: the tests written so far in the tier, and every other test that
   imports or calls a file you changed.
4. Run the affected tests with one command in the `SUBSET` form. When a test fails, fix the cause
   and run the command again, up to three runs in all. When no test is affected yet, run nothing.
5. Return.

Return `blocked`, with the cause in `REASON`, when a contract needs a decision that `PLAN_FILE` and
`SPEC` leave open. Otherwise return `done`, even when a test still fails, because the coordinator
reruns `TESTS` and handles a red result.

## Return Format

End your final message with these lines. `FILES` lists every fixture file that you created or
changed, relative to `WORKTREE`.

```text
STATUS: done | blocked
TESTS: <the command of step 4> | none
REASON: <the decision that a contract needs, for blocked>
FILES: <path>, <path>
```
