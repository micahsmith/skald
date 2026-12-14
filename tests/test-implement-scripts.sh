# Tests for the shell scripts and the briefs of the implement skill.

# The only places that name the scripts, so that a port of a script changes only its helper.
probe_sh() {
  run bash "$REPO/skills/implement/scripts/probe.sh" "$@"
}

child_sh() {
  run bash "$REPO/skills/implement/scripts/child.sh" "$@"
}

# Sets WT, a git repository, and WD, a work directory, and puts the fake claude first on PATH.
setup_scripts() {
  WT=$SANDBOX/wt
  WD=$SANDBOX/wd
  PROBE_LOG=$WD/logs/probe.jsonl
  CHILD_LOG=$WD/logs/t1-implementation-review.json
  git init -q "$WT"
  mkdir -p "$SANDBOX/bin"
  ln -s "$REPO/tests/fixtures/implement/fake-claude" "$SANDBOX/bin/claude"
  PATH=$SANDBOX/bin:$PATH
}

# Fails unless every line of stdout starts with "REASON: ".
assert_reason_lines() {
  [ -n "$stdout" ] || fail "stdout is empty"
  if grep -v -q '^REASON: ' <<< "$stdout"; then
    fail "$(printf 'a stdout line does not start with REASON:\n%s' "$stdout")"
  fi
}

test_probe_passes_with_prefixed_skills() {
  setup_scripts
  probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
  assert_eq "$(printf '%s\n' 'SKILL: code-skillset:deep-review' \
    'SKILL: code-skillset:validate-review' 'SKILL: code-skillset:fix-review')" "$stdout"
}

test_probe_leaves_no_bytecode_in_the_skill_folder() {
  setup_scripts
  cp -RL "$REPO/skills/implement/scripts" "$SANDBOX/copy"
  rm -rf "$SANDBOX/copy/__pycache__"
  PYTHONDONTWRITEBYTECODE= run bash "$SANDBOX/copy/probe.sh" "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
  [ ! -e "$SANDBOX/copy/__pycache__" ] || fail "probe.sh left a __pycache__ beside the scripts"
}

test_probe_prefers_the_exact_name() {
  setup_scripts
  FAKE_SKILLS=code-skillset:deep-review,deep-review,validate-review,fix-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
  assert_eq "$(printf '%s\n' 'SKILL: deep-review' 'SKILL: validate-review' 'SKILL: fix-review')" \
    "$stdout"
}

test_probe_fails_on_two_prefixed_matches() {
  setup_scripts
  FAKE_SKILLS=a:fix-review,b:fix-review,deep-review,validate-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" a:fix-review
  assert_contains "$stdout" b:fix-review
}

test_probe_fails_without_fix_review() {
  setup_scripts
  FAKE_SKILLS=code-skillset:deep-review,code-skillset:validate-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" fix-review
  assert_contains "$stdout" permissions
  assert_contains "$stdout" additionalDirectories
  assert_contains "$stdout" .claude/settings.local.json
}

test_probe_fails_without_the_reply_file() {
  setup_scripts
  FAKE_NO_REPLY=1 probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" probe-reply.txt
}

test_probe_fails_on_a_permission_denial() {
  setup_scripts
  FAKE_DENIAL=Write probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" Write
}

test_probe_fails_without_shell_commands() {
  setup_scripts
  FAKE_NO_SHELL=1 probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" 'git status'
}

test_probe_fails_when_the_child_fails() {
  setup_scripts
  FAKE_EXIT=1 probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" logs/probe.err
}

test_probe_runs_the_child_as_specified() {
  setup_scripts
  FAKE_RECORD=$SANDBOX/rec probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
  assert_eq "$WT" "$(sed -n 1p "$SANDBOX/rec")"
  args=$(sed 1d "$SANDBOX/rec")
  for arg in -p --model haiku --output-format stream-json --verbose --add-dir "$WD"; do
    grep -q -x -F -e "$arg" <<< "$args" || fail "no argument is $arg: $args"
  done
  for flag in --permission-mode --dangerously-skip-permissions --allowedTools --disallowedTools \
    --settings; do
    if grep -q -x -F -e "$flag" <<< "$args"; then
      fail "an argument is $flag: $args"
    fi
  done
  [ -f "$PROBE_LOG" ] || fail "$PROBE_LOG is missing"
}

test_probe_and_child_write_the_log_they_are_given() {
  setup_scripts
  probe_sh "$WT" "$WD" "$WD/elsewhere/p.jsonl"
  assert_status 0
  [ -f "$WD/elsewhere/p.jsonl" ] || fail "probe.sh did not write the log it was given"
  [ ! -e "$PROBE_LOG" ] || fail "probe.sh wrote its own log path"
  child_sh "$WT" "$WD" "$WD/elsewhere/c.json" '/x a b'
  assert_status 0
  [ -f "$WD/elsewhere/c.json" ] || fail "child.sh did not write the log it was given"
  [ -f "$WD/elsewhere/c.err" ] || fail "child.sh did not write the .err beside the log"
  [ ! -e "$CHILD_LOG" ] || fail "child.sh wrote its own log path"
}

test_probe_usage_exits_2() {
  setup_scripts
  probe_sh "$WT" "$WD"
  assert_status 2
  assert_contains "$stderr" probe.sh
}

test_child_runs_in_the_worktree_with_exact_flags() {
  setup_scripts
  FAKE_RECORD=$SANDBOX/rec FAKE_SLEEP=1 child_sh "$WT" "$WD" "$CHILD_LOG" '/x a b'
  assert_status 0
  [ -f "$SANDBOX/rec.done" ] || fail "child.sh returned before the child ended"
  assert_eq 7 "$(grep -c '' "$SANDBOX/rec")"
  assert_eq "$(printf '%s\n' "$WT" -p '/x a b' --output-format json --add-dir "$WD")" \
    "$(cat "$SANDBOX/rec")"
  grep -q '"type":"result"' "$CHILD_LOG" ||
    fail "the log lacks the result event: $(cat "$CHILD_LOG")"
}

test_child_exits_with_the_child_code() {
  setup_scripts
  FAKE_EXIT=3 child_sh "$WT" "$WD" "$CHILD_LOG" '/x a b'
  assert_status 3
}

test_child_passes_the_prompt_unchanged() {
  setup_scripts
  prompt='/x $HOME `y` "z"  two'
  FAKE_RECORD=$SANDBOX/rec child_sh "$WT" "$WD" "$CHILD_LOG" "$prompt"
  assert_status 0
  assert_eq "$prompt" "$(sed -n 3p "$SANDBOX/rec")"
}

# claude -p stops background subagents 10 minutes after its last turn, which cut off deep-review's
# reviewers in the end-to-end run. child.sh lifts that ceiling, even when the caller set one.
test_child_lets_background_tasks_finish() {
  setup_scripts
  rm "$SANDBOX/bin/claude"
  cat > "$SANDBOX/bin/claude" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS-unset}" > "$CEILING_FILE"
EOF2
  chmod +x "$SANDBOX/bin/claude"
  CEILING_FILE=$SANDBOX/ceiling CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=600000 \
    child_sh "$WT" "$WD" "$CHILD_LOG" '/x a b'
  assert_status 0
  assert_eq 0 "$(cat "$SANDBOX/ceiling")"
}

test_child_usage_exits_2() {
  setup_scripts
  child_sh "$WT" "$WD" "$CHILD_LOG"
  assert_status 2
  assert_contains "$stderr" child.sh
}

# The end-to-end check finds plan test IDs with git grep -w, which a name such as
# test_t2_counts does not match.
test_tester_brief_asks_for_the_plan_id_in_a_comment() {
  local brief
  brief=$(tr '\n' ' ' < "$REPO/skills/implement/TESTER.md" | tr -s ' ')
  assert_contains "$brief" \
    'In a comment or docstring of each test, write its plan test ID as the plan writes it'
  case $brief in
    *'in its name or'*) fail "TESTER.md lets a test name alone carry the plan test ID" ;;
  esac
}

# Each brief MUST print every key that run.py requires in a return. RESULTS leaves out STATUS and
# REMOVED on purpose, so the check runs one way only.
test_brief_return_formats_hold_the_keys_of_results() {
  run python3 - "$REPO/skills/implement" <<'PY'
import re, sys
sys.path.insert(0, sys.argv[1] + "/scripts")
import run
briefs = {"unit": "IMPLEMENTER", "fixtures": "FIXTURES", "tests": "TESTER", "triage": "TRIAGE",
          "agent-test": "AGENT-TEST", "interface": "INTERFACE"}
bad = []
for kind, name in briefs.items():
    text = open("%s/%s.md" % (sys.argv[1], name)).read()
    section = text.split("## Return Format", 1)[1]
    block = re.search(r"```text\n(.*?)```", section, re.S).group(1)
    present = set(re.findall(r"^([A-Z]+):", block, re.M))
    for keys in run.RESULTS[kind].values():
        bad += ["%s lacks %s" % (name, key) for key in keys if key not in present]
print("\n".join(sorted(set(bad))))
sys.exit(1 if bad else 0)
PY
  assert_status 0
}
