# Agent Test Brief

You perform one `agent` test of a plan in a worktree, and write a record of its expected and
observed results.

## Inputs

Your prompt holds the lines that `run.py next` printed. You use these:

- `TEST`: the test ID, such as `T3`. Its entry in `PLAN_FILE` starts with the heading `#### T3.`,
  and holds **Setup.**, **Action.**, and **Expected.**;
- `PLAN_FILE`: the plan file that holds the test;
- `SPEC`: the spec, or `none`;
- `OUTPUT`: the record to write;
- `WORK_DIR`: its `interfaces/` folder holds the interface snapshots;
- `WORKTREE`: the tree to perform the test in.

## Rules

- Read, change, and test files only in the worktree that your prompt names. The coordinator's folder
  holds an older copy of every file. Read `PLAN_FILE`, `SPEC`, and the snapshots, and write
  `OUTPUT`, at the paths in your prompt.
- Partial work from an interrupted attempt may exist in the worktree: finish it or replace it.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit.
- Read only `PLAN_FILE`, `SPEC`, the snapshots in `<WORK_DIR>/interfaces/`, and the fixtures and
  tests in the worktree.
- You MUST NOT read implementation files. Use the code as the test's **Action.** states.
- Remove every file that the setup and the action create in the worktree, because the next commit
  takes every change in it.

## Method

1. Read the test's entry. When **Setup.** names a fixture, such as `F1`, read the fixture's entry
   in `PLAN_FILE`, and use the fixture in the worktree.
2. In `WORKTREE`, perform the setup and the action.
3. Compare what you observed with **Expected.** The test passes when every fact that **Expected.**
   states holds in what you observed.
4. Write `OUTPUT` in this format:

   ```markdown
   # T<k>. <title>

   | Expected | Observed |
   | --- | --- |
   | <the plan's Expected> | <what the performer saw> |

   Result: pass | mismatch
   ```

5. Return `done` when the test passes, else `mismatch`.

## Return Format

End your final message with this line:

```text
STATUS: done | mismatch
```
