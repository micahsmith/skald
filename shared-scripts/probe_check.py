#!/usr/bin/env python3
"""Usage: probe_check.py <log> <child-status> <worktree>
Reads the stream-json <log> of the probe child and checks what probe.sh promises. Prints one
SKILL: line per required skill and exits 0, or prints one REASON: line per cause and exits 1.
"""

import json
import os
import sys

# Importing flow.py would otherwise leave a __pycache__ in the skill folder.
sys.dont_write_bytecode = True

from flow import SKILLS

log, child_status, worktree = sys.argv[1], int(sys.argv[2]), sys.argv[3]
logs = os.path.dirname(log)
reasons = []
events = []
with open(log, encoding="utf-8", errors="replace") as handle:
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
    reasons.append("the child printed no init event. Read %s." % log)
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

# Each marker is a text that only a SKILL.md new enough for the shared loop holds. The check reads
# the whole file, because argument hints do not change with every new behavior. The init event names
# no skill file, so the check reads each prefixed skill's SKILL.md under its plugin path. A bare
# skill has no path in the init event, and the event does not say which copy wins, so the check reads
# both the worktree's copy and the user's copy, and skips a copy that does not exist.
MARKERS = {"deep-review": "--focus", "validate-review": "unchecked", "fix-review": "declined"}
plugin_paths = {}
for plugin in (init or {}).get("plugins") or []:
    if isinstance(plugin, dict) and plugin.get("name") and plugin.get("path"):
        plugin_paths[plugin["name"]] = plugin["path"]
config_dir = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
for name in found:
    prefix, _, skill = name.rpartition(":")
    marker = MARKERS.get(skill)
    if marker is None:
        continue
    if prefix:
        roots = [plugin_paths[prefix]] if prefix in plugin_paths else []
    else:
        roots = [os.path.join(worktree, ".claude"), config_dir]
    for root in roots:
        try:
            with open(os.path.join(root, "skills", skill, "SKILL.md"),
                      encoding="utf-8", errors="replace") as handle:
                text = handle.read()
        except OSError:
            continue
        if marker not in text:
            reasons.append("the child's %s skill is outdated: its SKILL.md lacks the text %s, "
                           "which the run depends on. Install the same version of every review "
                           "skill." % (name, marker))
            break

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
                   % log)
for denial in (results[-1].get("permission_denials") or []) if results else []:
    tool = denial.get("tool_name", "") if isinstance(denial, dict) else str(denial)
    reasons.append("the settings denied the child the %s tool." % tool)

if reasons:
    hint = ("Check the permissions and additionalDirectories settings that a session in the "
            "worktree loads.")
    if not os.path.exists(os.path.join(worktree, ".claude", "settings.local.json")):
        hint += (" The git-ignored .claude/settings.local.json is absent from the worktree, so "
                 "its rules do not apply there.")
    reasons.append(hint)
    for reason in reasons:
        print("REASON: " + reason)
    sys.exit(1)
for name in found:
    print("SKILL: " + name)
