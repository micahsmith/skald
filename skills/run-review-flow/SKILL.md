---
name: run-review-flow
description: Reviews a branch and validates its issues, except style issues, in child sessions. With `--fix`, it also fixes the issues, reviews the fixes, and commits them to the branch. Resumes a stopped or interrupted run.
argument-hint: "[target] [base] [--fix] [--work-dir <dir>] [--fetch]"
disable-model-invocation: true
---

You are the coordinator. Child sessions write the reviews and the fixes, and agents triage red
tests. `scripts/run.py` owns the run state: the order of the steps, each retry, each stop, and every
commit. You start the work of each step, and you report its result.

## Rules

- You MUST take every step from `python3 scripts/run.py next`, report every result with `record`,
  and do every commit with `commit`. You MUST NOT choose the order of steps, a retry, or a stop.
- You MUST NOT read source code or a child's JSON result, so that your context stays small. You
  read `run.py` output, agent returns, and test output.
- Call `scripts/run.py`, `scripts/probe.sh`, and `scripts/child.sh` by their absolute paths in this
  skill's folder; do not read them. `run.py` needs Python 3.11 or later.
- Details reach `record` on stdin as `KEY: value` lines, from a file or a heredoc with a quoted
  delimiter. The shell expands backticks, `$(...)`, and `$VAR` inside double quotes.
- Show the user each `WARNING:` line that `run.py` prints, and go on.
- When `run.py` exits 1 or 2, print its output and end.

## Arguments

Accept the target and the base as positional references or in plain language, such as "review
`feature/x` against `dev`".

- **Target.** The branch or commit to review. If the user names none, pass no target, so that
  `start` uses the current branch. With `--fix`, the target MUST be a local branch.
- **Base.** The base that the user names. Otherwise, pass the base branch that the project guidance
  in your context names, such as a `Base branch: dev` line in `CLAUDE.md`. If the guidance names
  none, pass no base, so that `start` uses `main`, else `master`.
- **`--fix`.** Fix the issues, and commit the fixes to the target branch.
- **`--fetch`.** Fetch all remotes before a new run resolves the refs.

## Files

Pass `start` exactly one of these folders, the first that applies:

1. `--work-dir <dir>` when the user gives it.
2. Otherwise, `--folder` with the first of these that exists:
   1. a folder conventionally used for reviews, such as `reviews/`;
   2. an existing scratch folder at the repository root, such as `tmp/`, `temp/`, or `scratch/`,
      especially if git-ignored;
   3. the repository root.

A folder named `reviews` is the reviews folder itself. Any other folder gets `reviews/` inside it.

`start` refuses a reviews folder inside the repository that git does not ignore.

Use `mktemp` or a system temp directory only inside a script bundled with this skill.

## Start

Before the first command, tell the user two things:

- A run loads the target's Claude Code configuration, such as its `CLAUDE.md` and `.claude/`
  folder, into each child session, and it runs the target's tests. So a run is only for branches
  the user trusts. The `WARNING:` line about changed configuration files names only the paths that
  changed, so it misses a change to a file that the configuration links to, imports, or runs.
- If this session ends while a child session runs, they MUST stop that child before they run
  `/run-review-flow` again, because a rerun starts a second child on the same review directory.

Then run `start` in the session's current folder, because it reads the current branch and tree
there:

```sh
python3 scripts/run.py start [<target>] [<base>] [--fix] \
  (--work-dir <dir> | --folder <dir>) [--fetch]
```

`start` resumes the newest unfinished run of the target in the reviews folder, with the mode and the
base that its run log records. Otherwise it creates a new run. It prints `RUN_LOG`, `MODE`, `TREE`,
and `RESUMED`. Below, `<RUN>` is the folder of `RUN_LOG`.

When `TREE` is not `<RUN>/worktree`, the run works in place, in the user's tree, and commits on
their branch. Tell the user that they MUST NOT change the tree of an in-place run until the run
stops or ends, because `commit` stages every change that git does not ignore.

## The Loop

Repeat these steps until `next` prints `STEP=stopped` or `STEP=done`:

1. Run `python3 scripts/run.py next <RUN_LOG>`. It prints one `KEY=value` line per key, with
   absolute paths.
2. Do the action of its `KIND`, as the table below states.
3. Record the result of the step:

   ```sh
   python3 scripts/run.py record <RUN_LOG> <STEP> <result> <<'EOF'
   <KEY: value lines>
   EOF
   ```

| KIND | Action | Result to record |
| --- | --- | --- |
| `probe` | Run `bash scripts/probe.sh <WORKTREE> <WORK_DIR> <LOG> > <RUN>/logs/probe.out`. Record with `< <RUN>/logs/probe.out` in place of the heredoc. | `ok` on exit 0. `failed` on exit 1. On exit 2, `failed` with a heredoc that holds `REASON: <the ERROR line>`. |
| `find-tests` | Take the two commands from the project guidance in `WORKTREE`, such as its `CLAUDE.md`. If the guidance lacks them, start one subagent. It SHOULD run on a small model (such as Haiku) when the harness can choose one. It reads only the README and the build files in `WORKTREE`, such as `Makefile` or `package.json`, and returns the two commands. | `ok` with `SUITE: <command>` and `SUBSET: <command with a placeholder>`. Else `failed` with `REASON: no test command found`. |
| `run-tests` | In `WORKTREE`, run each `TESTS` command. | `ok` when every command passes. Else `red` with one `FAILED: <test>` line per failing test, or `FAILED: <command>` when the output names no test. |
| `triage` | Start a fresh agent on the session's default model. Its brief is [TRIAGE.md](TRIAGE.md). | As "Triage Returns" states. |
| `child` | Start `bash scripts/child.sh <WORKTREE> <WORK_DIR> <LOG> "<PROMPT>"` as a background command, and wait for it to exit. | `done`, whatever its exit code. |
| `commit` | Run `python3 scripts/run.py commit <RUN_LOG> <STEP>` in place of `record`. | Nothing |

The triage agent's prompt holds three things: the absolute path of its brief in this skill's folder,
every line that `next` printed, and the output of your last run of the `TESTS` commands. The agent
MUST read the brief first. If you lack that output, run the commands in `WORKTREE` first.

### Triage Returns

The triage agent ends its final message with `STATUS` and `REASON` lines. Pipe these lines into
`record` through the heredoc of step 3, with this result:

| Return | Result to record |
| --- | --- |
| `STATUS: blocked` | `blocked` |
| `STATUS: done` | Run each `TESTS` command that `next` printed, in `WORKTREE`. `ok` when every command passes. Else `red`, with one `FAILED` line per failing test. |

## The End

- **`STEP=stopped`.** Print the `REASON`, `DETAIL`, and `NEXT` lines, and end. When `NEXT` names
  `fix-review`, tell the user to run it in a session started in the tree that `NEXT` names.
- **`STEP=done`.** Print the output of `python3 scripts/run.py batch <RUN_LOG>`, and end.
