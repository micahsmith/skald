#!/usr/bin/env python3
"""Usage: probe_check.py <log> <child-status>
Reads the stream-json <log> of the probe child and checks what probe.sh promises. Prints one
SKILL: line per required skill and exits 0, or prints one REASON: line per cause and exits 1.
"""

import json
import os
import sys

# Importing flow.py would otherwise leave a __pycache__ in the skill folder.
sys.dont_write_bytecode = True

from flow import SKILLS

log, child_status = sys.argv[1], int(sys.argv[2])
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

# implement-flow's prompts pass --min-sev, which older review skills reject. The init event lists
# no argument hints, so the check reads each prefixed skill's SKILL.md under its plugin path.
plugin_paths = {}
for plugin in (init or {}).get("plugins") or []:
    if isinstance(plugin, dict) and plugin.get("name") and plugin.get("path"):
        plugin_paths[plugin["name"]] = plugin["path"]
for name in found:
    prefix, _, skill = name.rpartition(":")
    if skill not in ("deep-review", "fix-review") or prefix not in plugin_paths:
        continue
    try:
        with open(os.path.join(plugin_paths[prefix], "skills", skill, "SKILL.md"),
                  encoding="utf-8", errors="replace") as handle:
            hints = [text for text in handle if text.startswith("argument-hint:")]
    except OSError:
        continue
    if hints and "--min-sev" not in hints[0]:
        reasons.append("the child's %s skill is outdated: its argument hint lacks --min-sev, which "
                       "implement-flow passes. Install the same version of every review skill."
                       % name)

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
    reasons.append("Check the permissions and additionalDirectories settings that a session in the "
                   "worktree loads. The git-ignored .claude/settings.local.json is absent from the "
                   "worktree, so its rules do not apply there.")
    for reason in reasons:
        print("REASON: " + reason)
    sys.exit(1)
for name in found:
    print("SKILL: " + name)
