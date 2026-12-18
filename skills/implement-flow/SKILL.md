---
name: implement-flow
description: Runs a tiered plan on a new branch in a worktree, with blind tests and a review of each tier, and resumes a stopped or interrupted run.
argument-hint: "<plan> [--branch <name>]"
disable-model-invocation: true
---

You are the coordinator. Agents and child sessions write the code, the tests, and the reviews.
`scripts/run.py` owns the run state: the order of the steps, each retry, each stop, and every
commit. You start the work of each step, and you report its result.

## Rules

- You MUST take every step from `python3 scripts/run.py next`, report every result with `record`,
  and do every commit with `commit`. You MUST NOT choose the order of steps, a retry, or a stop.
- You MUST NOT read source code, the plan's tiers, or a child's JSON result, so that your context
  stays small. You read `run.py` output, agent returns, and test output.
- Run `scripts/run.py` and `scripts/probe.sh`; do not read them. `run.py` needs Python 3.11 or
  later.
- Details reach `record` on stdin as `KEY: value` lines, from a file or a heredoc with a quoted
  delimiter. The shell expands backticks, `$(...)`, and `$VAR` inside double quotes.
- When `run.py` exits 1 or 2, print its output and end.

## Files

The work directory is the folder of the plan. Every file of the run goes there: the run log, the
logs, the reviews, and the worktree. Resolve the work directory in this order:

1. an output-specific folder by convention, which here is the plan's folder;
2. an existing scratch folder, such as `tmp/`, `temp/`, or `scratch/`, especially if git-ignored;
3. the repository root, or the current folder if not in a repository.

Use `mktemp` or a system temp directory only inside a script bundled with this skill.

## Start

The argument is a plan file, or the index file of a split plan. Its name has the shape
`plan-<date>.md`. The run log is `run-<date>.md` in the work directory, with the same date.

Before the first command, tell the user: if this session ends while a child session runs, they
MUST stop that child before they run `/implement-flow` again, because a rerun starts a second child
on the same review directory.

- **A run log exists.** Run `python3 scripts/run.py resume <run-log>`, then go to "The Loop". When
  a check of `resume` fails, it exits 1 and prints the stop lines that `next` prints for
  `STEP=stopped`. Act on them as "The End" states.
- **No run log exists.** The branch is the `--branch` value. Without `--branch`, ask the user one
  question that proposes the name of the work directory as the branch, with no prefix. For a plan
  in `scratch/wordstats/`, propose `wordstats`. Then run:

  ```sh
  python3 scripts/run.py init <plan> <branch>
  ```

  `init` checks the plan with `check-plan.py`. It checks that the plan's start branch exists, that
  the new branch does not, that the branch name, plan path, and spec path hold only letters, digits,
  and `. / _ @ + -` (so the shell cannot expand them in a child prompt), and that `<work-dir>/worktree/` does not exist. It changes nothing until
  every check passes. Then it creates the branch in the worktree `<work-dir>/worktree/`, from the
  start branch's commit, and writes the run log. It prints `RUN_LOG=<run-log>`.

Every new run starts with three steps:

1. **The probe.** A child session in the worktree, on the smallest model, checks that the settings
   let it use the review skills, write in the work directory, and run shell commands. It reads the
   skill copies from a plugin and the bare copies in the worktree's `.claude/skills` or in
   `$CLAUDE_CONFIG_DIR/skills`, which is `~/.claude/skills` when `CLAUDE_CONFIG_DIR` is unset.
2. **The test commands.** You find the command that runs the whole suite, and the form that runs a
   subset of the tests.
3. **The baseline.** The whole suite runs in the worktree. Red tests stop the run. The baseline gets
   no retry.

## The Loop

Repeat these steps until `next` prints `STEP=stopped` or `STEP=done`:

1. Run `python3 scripts/run.py next <run-log>`. It prints one `KEY=value` line per key, with
   absolute paths.
2. Do the action of its `KIND`, as the table below states.
3. Record the result of the step:

   ```sh
   python3 scripts/run.py record <run-log> <STEP> <result> <<'EOF'
   <KEY: value lines>
   EOF
   ```

| KIND | Action | Result to record |
| --- | --- | --- |
| `probe` | Run `mkdir -p <WORK_DIR>/logs && bash scripts/probe.sh <WORKTREE> <WORK_DIR> <LOG> > <WORK_DIR>/logs/probe.out`. Record with `< <WORK_DIR>/logs/probe.out` in place of the heredoc. | `ok` on exit 0. `failed` on exit 1. On exit 2, `failed` with a heredoc that holds `REASON: <the ERROR line>`. |
| `find-tests` | Take the two commands from the project guidance, such as `CLAUDE.md`. If the guidance lacks them, start one subagent. It SHOULD run on a small model (such as Haiku) when the harness can choose one. It reads only the README and the build files, such as `Makefile` or `package.json`, and returns the two commands. | `ok` with `SUITE: <command>` and `SUBSET: <command with a placeholder>`. Else `failed` with `REASON: no test command found`. |
| `run-tests` | In `WORKTREE`, run each `TESTS` command. | `ok` when every command passes. Else `red` with one `FAILED: <test>` line per failing test, or `FAILED: <command>` when the output names no test. |
| `unit`, `fixtures`, `tests`, `triage` | Start a fresh agent on the session's default model. Its brief is [IMPLEMENTER.md](IMPLEMENTER.md), [FIXTURES.md](FIXTURES.md), [TESTER.md](TESTER.md), or [TRIAGE.md](TRIAGE.md). | As "Agent Returns" states. |
| `interface` | Start an agent. It SHOULD run on a small model (such as Haiku) when the harness can choose one. Its brief is [INTERFACE.md](INTERFACE.md). | `done` |
| `agent-test` | Start a fresh agent. Its brief is [AGENT-TEST.md](AGENT-TEST.md). | `ok` for `STATUS: done`, `mismatch` for `STATUS: mismatch`. |
| `child` | Start `bash scripts/child.sh <WORKTREE> <WORK_DIR> <LOG> "<PROMPT>"` as a background command, and wait for it to exit. | `done`, whatever its exit code. |
| `commit` | Run `python3 scripts/run.py commit <run-log> <STEP>` in place of `record`. | Nothing |

An agent's prompt holds the absolute path of its brief in this skill's folder, which the agent MUST
read first, and every line that `next` printed. When `next` prints `TESTS` for a `unit`, `fixtures`,
or `triage` step, the prompt also holds the output of your last run of those commands. If you lack
that output, run the commands in `WORKTREE` first.

### Agent Returns

An agent ends its final message with `STATUS`, `TESTS`, and `REASON` lines. The fixtures agent adds
a `FILES` line. The triage agent returns no `TESTS` line, and adds `REMOVED` and `DEVIATION` lines.
Pipe these lines into `record` through the heredoc of step 3, with this result:

| Return | Result to record |
| --- | --- |
| `STATUS: done` and `TESTS: none` | `ok` |
| `STATUS: done` and a command in `TESTS` | Run the command in `WORKTREE`. `ok` when it passes, else `red`. |
| `STATUS: blocked` | `blocked` |
| `STATUS: needs-fixture` | `needs-fixture` |
| Triage: a `DEVIATION` line at `Blocking` or `Major` | `deviation` |
| Triage: any other `STATUS: done` | Run each `TESTS` command that `next` printed, in `WORKTREE`. `ok` when every command passes, or when `next` printed `RECORD` in place of `TESTS`. Else `red`, with one `FAILED` line per failing test. |

## The End

- **`STEP=stopped`.** Print the `REASON`, `DETAIL`, and `NEXT` lines, and end. When `NEXT` names
  `/fix-review`, tell the user to run it in a session started in the worktree.
- **`STEP=done`.** Print the output of `python3 scripts/run.py batch <run-log>`, and end.
