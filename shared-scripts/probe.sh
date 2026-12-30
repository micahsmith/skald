#!/usr/bin/env bash
# Usage: probe.sh <worktree> <work-dir> <log>
# Starts one child session of claude in the worktree, on the smallest model, and checks that the
# settings let it do what a run needs: it lists the three review skills, writes a file in the work
# directory, runs shell commands, and meets no permission denial. It also checks that the SKILL.md
# of each of the child's review skills holds the text that probe_check.py requires of it. It finds
# the skills of a plugin, and bare ones in the worktree's .claude/skills or in
# ${CLAUDE_CONFIG_DIR:-~/.claude}/skills. On a pass, prints one SKILL: <name> line for deep-review,
# validate-review, and fix-review, and exits 0. On a failure, prints one REASON: <text> line per
# cause, and exits 1. Exits 2 when it cannot run. The stream goes to <log>, and the probe's other
# files go in the folder of <log>.
set -uo pipefail

# A set CDPATH makes cd print the new folder, which corrupts the $(cd ...) capture below.
unset CDPATH

usage="Usage: probe.sh <worktree> <work-dir> <log>"
[ "$#" -eq 3 ] || {
  echo "ERROR: probe.sh takes 3 arguments, the worktree, the work directory, and the log, but got $#." \
    "$usage" >&2
  exit 2
}
for tool in claude python3; do
  command -v "$tool" > /dev/null 2>&1 || {
    echo "ERROR: probe.sh needs $tool, which is not on PATH." \
      "Install it, then run probe.sh again." >&2
    exit 2
  }
done
worktree=$1
[ -d "$worktree" ] || {
  echo "ERROR: the worktree $worktree is not a folder." \
    "Pass the WORKTREE that run.py next printed." >&2
  exit 2
}
mkdir -p "$(dirname "$3")" || {
  echo "ERROR: probe.sh cannot create the folder of $3. Pass the LOG that run.py next printed." >&2
  exit 2
}
work_dir=$(cd "$2" && pwd)
logs=$(cd "$(dirname "$3")" && pwd)
log=$logs/$(basename "$3")

rm -f "$logs/probe-token.txt" "$logs/probe-reply.txt"
python3 -c 'import secrets; print(secrets.token_hex(16))' > "$logs/probe-token.txt"

prompt="This session checks permissions. Do these steps in order, then stop.
1. Read the file $logs/probe-token.txt.
2. With your file-writing tool, write its exact content to $logs/probe-reply.txt.
3. With your shell tool, run: git status
4. With your shell tool, run: python3 --version"

(cd "$worktree" && claude -p "$prompt" --model haiku --output-format stream-json --verbose \
  --add-dir "$work_dir") < /dev/null > "$log" 2> "$logs/probe.err"
child_status=$?

python3 "$(dirname "${BASH_SOURCE[0]}")/probe_check.py" "$log" "$child_status" "$worktree"
