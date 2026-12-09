#!/usr/bin/env bash
# Usage: probe.sh <worktree> <work-dir>
# Starts one child session of claude in the worktree, on the smallest model, and checks that the
# settings let it do what a run needs: it lists the three review skills, writes a file in the work
# directory, runs shell commands, and meets no permission denial. On a pass, prints one
# SKILL: <name> line for deep-review, validate-review, and fix-review, and exits 0. On a failure,
# prints one REASON: <text> line per cause, and exits 1. Exits 2 when it cannot run.
set -uo pipefail

usage="Usage: probe.sh <worktree> <work-dir>"
[ "$#" -eq 2 ] || {
  echo "ERROR: probe.sh takes 2 arguments, the worktree and the work directory, but got $#." \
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
mkdir -p "$2/logs" || {
  echo "ERROR: probe.sh cannot create $2/logs. Pass the WORK_DIR that run.py next printed." >&2
  exit 2
}
work_dir=$(cd "$2" && pwd)
logs=$work_dir/logs

rm -f "$logs/probe-token.txt" "$logs/probe-reply.txt"
python3 -c 'import secrets; print(secrets.token_hex(16))' > "$logs/probe-token.txt"

prompt="This session checks permissions. Do these steps in order, then stop.
1. Read the file $logs/probe-token.txt.
2. With your file-writing tool, write its exact content to $logs/probe-reply.txt.
3. With your shell tool, run: git status
4. With your shell tool, run: python3 --version"

(cd "$worktree" && claude -p "$prompt" --model haiku --output-format stream-json --verbose \
  --add-dir "$work_dir") < /dev/null > "$logs/probe.jsonl" 2> "$logs/probe.err"
child_status=$?

python3 - "$logs" "$child_status" << 'EOF'
import json
import os
import sys

logs, child_status = sys.argv[1], int(sys.argv[2])
SKILLS = ("deep-review", "validate-review", "fix-review")
reasons = []
events = []
with open(os.path.join(logs, "probe.jsonl"), encoding="utf-8", errors="replace") as handle:
    for line in handle:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            events.append(event)

if child_status != 0:
    reasons.append("the child session exited %d. Read %s."
                   % (child_status, os.path.join(logs, "probe.err")))

# SessionStart hooks print their events before the init event.
init = next((event for event in events
             if event.get("type") == "system" and event.get("subtype") == "init"), None)
names = []
if init is None:
    reasons.append("the child printed no init event. Read %s." % os.path.join(logs, "probe.jsonl"))
else:
    for skill in init.get("skills") or []:
        names.append(skill.get("name", "") if isinstance(skill, dict) else str(skill))
found = []
for skill in SKILLS if init is not None else ():
    prefixed = [name for name in names if name.endswith(":" + skill)]
    if skill in names:
        found.append(skill)
    elif len(prefixed) == 1:
        found.append(prefixed[0])
    elif prefixed:
        reasons.append("the child lists %s, so the %s skill is ambiguous. Disable all but one."
                       % (", ".join(prefixed), skill))
    else:
        reasons.append("the child lacks the %s skill. Install it where a session in the worktree "
                       "loads it." % skill)

try:
    with open(os.path.join(logs, "probe-token.txt"), encoding="utf-8") as handle:
        token = handle.read().strip()
    with open(os.path.join(logs, "probe-reply.txt"), encoding="utf-8", errors="replace") as handle:
        replied = token in handle.read()
except OSError:
    replied = False
if not replied:
    reasons.append("the child wrote no %s that holds the token of probe-token.txt, so it cannot "
                   "write in the work directory." % os.path.join(logs, "probe-reply.txt"))

commands = []
for event in events:
    if event.get("type") != "assistant":
        continue
    content = (event.get("message") or {}).get("content")
    for item in content if isinstance(content, list) else []:
        if isinstance(item, dict) and item.get("type") == "tool_use" and item.get("name") == "Bash":
            commands.append(str((item.get("input") or {}).get("command", "")))
for command in ("git status", "python3 --version"):
    if not any(command in ran for ran in commands):
        reasons.append("the child ran no %s with its shell tool." % command)

results = [event for event in events if event.get("type") == "result"]
if not results:
    reasons.append("the child printed no result event. Read %s."
                   % os.path.join(logs, "probe.jsonl"))
for denial in (results[-1].get("permission_denials") or []) if results else []:
    tool = denial.get("tool_name", "") if isinstance(denial, dict) else str(denial)
    reasons.append("the settings denied the child the %s tool." % tool)

if reasons:
    reasons.append("Check the permissions and additionalDirectories settings that a session in the "
                   "worktree loads. The git-ignored .claude/settings.local.json is absent from the "
                   "worktree, so its rules do not apply there.")
    for reason in reasons:
        print("REASON: " + reason)
    sys.exit(1)
for name in found:
    print("SKILL: " + name)
EOF
