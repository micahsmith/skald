#!/usr/bin/env bash
# Usage: child.sh <worktree> <work-dir> <log> <prompt>
# Runs one child session of claude in the worktree, in the foreground, and exits with the child's
# exit code. The child's JSON result goes to <log>, a path ending in .json, and its stderr to the
# same path with .err in place of .json. Exits 2 when it cannot start the child.
set -uo pipefail

# A set CDPATH makes cd print the new folder, which corrupts the $(cd ...) capture below.
unset CDPATH

usage="Usage: child.sh <worktree> <work-dir> <log> <prompt>"
[ "$#" -eq 4 ] || {
  echo "ERROR: child.sh takes 4 arguments, the worktree, the work directory, the log, and the" \
    "prompt, but got $#. $usage" >&2
  exit 2
}
command -v claude > /dev/null 2>&1 || {
  echo "ERROR: child.sh needs claude, which is not on PATH. Install it, then run child.sh again." >&2
  exit 2
}
mkdir -p "$(dirname "$3")" || {
  echo "ERROR: child.sh cannot create the folder of $3. Pass the LOG that run.py next printed." >&2
  exit 2
}
work_dir=$(cd "$2" && pwd)
log=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
cd "$1" || {
  echo "ERROR: child.sh cannot enter the worktree $1. Pass the WORKTREE that run.py next printed." >&2
  exit 2
}

# Without stdin from /dev/null, claude -p waits 3 seconds for input and prints a warning.
# claude -p 2.1.341 stops background subagents 10 minutes after its last turn, which cut off
# deep-review's reviewers before they wrote report.md. A ceiling of 0 waits for them.
CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 claude -p "$4" --output-format json --add-dir "$work_dir" \
  > "$log" 2> "${log%.json}.err" < /dev/null
