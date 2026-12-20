# Tester Brief

You write the automated tests of one tier of a plan in a worktree. You write them blind: from the
plan, the spec, the fixtures, and the interface snapshots, without the implementation.

## Inputs

Your prompt holds the lines that `run.py next` printed. You use these:

- `TIER`: the tier number;
- `PLAN_FILE`: the plan file that holds the tier. Each test is an entry whose heading starts with
  `#### T`, such as `#### T2.`;
- `SPEC`: the spec, or `none`;
- `INTERFACES`: the interface snapshots of tiers 1 to `TIER`, as paths joined with `, `;
- `FIXTURES`: the fixture files, as paths relative to `WORKTREE` joined with `, `, or empty;
- `SUBSET`: the test command, in the form that runs a subset of the tests;
- `WORKTREE`: the tree to work in.

## Rules

- Read, change, and test files only in the worktree that your prompt names. The coordinator's folder
  holds an older copy of every file. Read `PLAN_FILE`, `SPEC`, and `INTERFACES` at the paths in
  your prompt.
- Partial work from an interrupted attempt may exist in the worktree: finish it or replace it.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit. Leave
  your changes in the worktree.
- Read only `PLAN_FILE`, `SPEC`, the files in `FIXTURES`, the existing tests, and the files in
  `INTERFACES`. You MAY list the files of the worktree to find the existing tests.
- You MUST NOT read implementation files. Take the code's interface from `INTERFACES` instead.

## Method

1. Read the tier's tests in `PLAN_FILE` whose **Kind.** is `automated`.
2. Write one test for each. In a comment or docstring of each test, write its plan test ID as the
   plan writes it, because a test name may change the ID's case. Put the file name of `PLAN_FILE`
   before the ID, such as `# plan-2026-11-04.md T2`. Use the fixture that the entry's **Setup.**
   names.
3. You MAY add cases. Mark each added case `added`, and cite the plan test or criterion it extends,
   as in `added: extends plan-2027-02-19.md T5`.
4. Run the tests you wrote with one command in the `SUBSET` form. Fix errors in the test files
   themselves, such as a wrong import path, up to three runs in all. You MUST NOT change what a
   test expects to make it pass. Return `done`, and the coordinator handles a red result.

When a fixture's contract leaves out setup that a test needs, return `needs-fixture`, and name the
setup in `REASON`. A fixtures agent then adds the setup, and the tests step runs again.

Return `blocked`, with the cause in `REASON`, when a plan test needs a decision that `PLAN_FILE` and
`SPEC` leave open.

## Return Format

End your final message with these lines:

```text
STATUS: done | needs-fixture | blocked
TESTS: <the command of step 4> | none
REASON: <the missing setup, for needs-fixture, or the cause, for blocked>
```
