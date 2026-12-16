# Interface Brief

You write a snapshot of the public interface that tiers 1 to `TIER` of a plan built or changed. The
tests agent reads the snapshot in place of the code.

## Inputs

Your prompt holds the lines that `run.py next` printed. You use these:

- `TIER`: the number of the last tier to cover;
- `RANGE`: the commit range that tiers 1 to `TIER` built;
- `OUTPUT`: the file to write;
- `WORKTREE`: the tree to read.

## Rules

- Read, change, and test files only in the worktree that your prompt names. The coordinator's folder
  holds an older copy of every file. Write `OUTPUT` at the path in your prompt.
- Partial work from an interrupted attempt may exist in the worktree: finish it or replace it. This
  includes a partial `OUTPUT`.
- You MUST NOT commit, stage, stash, or switch branches, because `run.py` makes every commit.
- Write no function bodies.

## Method

1. Find the files that tiers 1 to `TIER` changed. In `WORKTREE`, run
   `git log --name-only --format= RANGE`, with the value of `RANGE`. Take every file that the
   output lists.
2. Read those files. Their public interface is what other files, users, or programs call, run, or
   read: functions, classes, types, constants, commands with their options, and file formats.
3. Write `OUTPUT` in Markdown, with one section per file, headed by its path relative to
   `WORKTREE`. In each section, give each signature with its types, the usage of each command, and
   the format of each file that the code reads or writes.

Return `blocked`, with the cause in `REASON`, when you cannot write `OUTPUT`.

## Return Format

End your final message with these lines:

```text
STATUS: done | blocked
REASON: <why OUTPUT is missing, for blocked>
```
