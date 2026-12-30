# Tests for the shell scripts and the briefs of the implement-flow skill.

. "$REPO/tests/flow-helpers.sh"

# The only places that name the scripts, so that a port of a script changes only its helper.
probe_sh() {
  run bash "$REPO/skills/implement-flow/scripts/probe.sh" "$@"
}

child_sh() {
  run bash "$REPO/skills/implement-flow/scripts/child.sh" "$@"
}

# Sets WT, a git repository, and WD, a work directory, and puts the fake claude first on PATH.
setup_scripts() {
  WT=$SANDBOX/wt
  WD=$SANDBOX/wd
  PROBE_LOG=$WD/logs/probe.jsonl
  CHILD_LOG=$WD/logs/t1-tier-review.json
  git init -q "$WT"
  mkdir -p "$SANDBOX/bin"
  ln -s "$REPO/tests/fixtures/flow/fake-claude" "$SANDBOX/bin/claude"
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
  cp -RL "$REPO/skills/implement-flow/scripts" "$SANDBOX/copy"
  rm -rf "$SANDBOX/copy/__pycache__"
  PYTHONDONTWRITEBYTECODE= run bash "$SANDBOX/copy/probe.sh" "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
  [ ! -e "$SANDBOX/copy/__pycache__" ] || fail "probe.sh left a __pycache__ beside the scripts"
}

# Writes a skill $2 whose SKILL.md body is $3 under the skills folder of $1.
make_skill() {
  mkdir -p "$1/skills/$2"
  printf -- '---\nname: %s\n---\n\n%s\n' "$2" "$3" > "$1/skills/$2/SKILL.md"
}

# Sets PLUGIN to a plugin root whose deep-review, validate-review, and fix-review bodies hold $1,
# $2, and $3.
make_plugin() {
  PLUGIN=$SANDBOX/plugin
  make_skill "$PLUGIN" deep-review "$1"
  make_skill "$PLUGIN" validate-review "$2"
  make_skill "$PLUGIN" fix-review "$3"
}

# Fails unless the probe refuses the plugin skill $1 and names the marker $2.
assert_probe_refuses() {
  local reason
  FAKE_PLUGIN_ROOT=$PLUGIN probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  reason=$(grep -F "code-skillset:$1" <<< "$stdout") || fail "no line names the skill: $stdout"
  assert_contains "$reason" "$2"
  assert_contains "$reason" 'same version of every review skill'
}

test_probe_passes_when_the_review_skills_hold_their_markers() {
  setup_scripts
  make_plugin "$(probe_texts deep-review)" "$(probe_texts validate-review)" \
    "$(probe_texts fix-review)"
  FAKE_PLUGIN_ROOT=$PLUGIN probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
}

# Fails when an edit of the repository's own skills removes a marker.
test_probe_passes_with_the_skills_of_this_repository() {
  setup_scripts
  FAKE_PLUGIN_ROOT=$REPO probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
}

test_probe_fails_when_fix_review_lacks_declined() {
  setup_scripts
  make_plugin '--focus' 'unchecked' '--leave-choices'
  assert_probe_refuses fix-review declined
}

test_probe_fails_when_validate_review_lacks_unchecked() {
  setup_scripts
  make_plugin '--focus' 'open' 'declined'
  assert_probe_refuses validate-review unchecked
}

# plan-2026-12-29.md T26
test_probe_refuses_a_deep_review_without_focus() {
  setup_scripts
  make_plugin '--min-sev' 'unchecked' 'declined'
  assert_probe_refuses deep-review --focus
}

test_probe_refuses_a_skill_that_lacks_any_one_text() {
  local skill text
  setup_scripts
  make_plugin "$(probe_texts deep-review)" "$(probe_texts validate-review)" \
    "$(probe_texts fix-review)"
  for skill in deep-review validate-review fix-review; do
    while IFS= read -r text; do
      make_skill "$PLUGIN" "$skill" "$(probe_texts "$skill" | grep -v -x -F -e "$text")"
      assert_probe_refuses "$skill" "lacks $text,"
    done < <(probe_texts "$skill")
    make_skill "$PLUGIN" "$skill" "$(probe_texts "$skill")"
  done
}

test_probe_passes_when_a_bare_skill_holds_its_marker() {
  setup_scripts
  make_skill "$HOME/.claude" fix-review "$(probe_texts fix-review)"
  FAKE_SKILLS=deep-review,validate-review,fix-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 0
}

test_probe_fails_when_a_bare_skill_lacks_its_marker() {
  setup_scripts
  make_skill "$HOME/.claude" fix-review '--leave-choices'
  FAKE_SKILLS=deep-review,validate-review,fix-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" fix-review
  assert_contains "$stdout" declined
}

test_probe_fails_when_a_bare_worktree_skill_lacks_focus() {
  setup_scripts
  make_skill "$WT/.claude" deep-review '--min-sev'
  FAKE_SKILLS=deep-review,validate-review,fix-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" deep-review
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

test_probe_hint_omits_the_absent_settings_claim_when_the_file_exists() {
  setup_scripts
  mkdir -p "$WT/.claude"
  : > "$WT/.claude/settings.local.json"
  FAKE_SKILLS=code-skillset:deep-review,code-skillset:validate-review probe_sh "$WT" "$WD" "$PROBE_LOG"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" additionalDirectories
  case "$stdout" in
    *"is absent from the worktree"*) fail "hint claims settings.local.json is absent" ;;
  esac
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
  brief=$(tr '\n' ' ' < "$REPO/skills/implement-flow/TESTER.md" | tr -s ' ')
  assert_contains "$brief" \
    'In a comment or docstring of each test, write its plan test ID as the plan writes it'
  case $brief in
    *'in its name or'*) fail "TESTER.md lets a test name alone carry the plan test ID" ;;
  esac
}

# plan-2026-12-15.md T12
test_implement_flow_links_the_shared_files() {
  local dir=$REPO/skills/implement-flow name
  for name in flow.py child.sh probe.sh probe_check.py; do
    assert_link_to "$dir/scripts/$name" "$REPO/shared-scripts/$name"
  done
  assert_link_to "$dir/TRIAGE.md" "$REPO/shared-scripts/TRIAGE.md"
  [ -f "$dir/scripts/run.py" ] && [ ! -L "$dir/scripts/run.py" ] ||
    fail "skills/implement-flow/scripts/run.py is not a regular file"
}

# Prints each line of tests/*.sh that matches the extended pattern $1, outside comment lines.
code_lines() {
  (cd "$REPO" && grep -n -E -e "$1" tests/*.sh) | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*#' || true
}

# plan-2026-12-15.md T15: the pattern and the sample statements are built from pieces, so that this
# test does not match itself.
test_no_test_imports_a_run_script_or_the_shared_module() {
  local statement='(^|[^[:alnum:]_])(import|from)[[:space:]]+([[:alnum:]_.]+[[:space:]]*,[[:space:]]*)*' module='(run|flow)([^[:alnum:]_]|$)'
  local pattern=$statement$module
  assert_eq 3 "$(printf '%s\n' "imp""ort run" "x; fr""om flow import Run" "imp""ort sys, run" | grep -c -E -e "$pattern")"
  assert_eq '' "$(code_lines "$pattern")"
}

# BSD sed reads the script of `sed -i` as the backup suffix. The pattern is built from pieces, so
# that this test does not match itself.
test_no_test_edits_a_file_with_sed_dash_i() {
  local pattern='(^|[^[:alnum:]_])se''d([[:space:]]+[^|;&]*)?[[:space:]](-[[:alnum:]]*i|--in-place)'
  assert_eq 7 "$(printf '%s\n' "se""d -i s/a/b/ f" "x; se""d -n -i s/a/b/ f" "se""d -Ei s/a/b/ f" "se""d -e s/a/b/ -i f" \
    "se""d --in-place s/a/b/ f" "se""d --in-place=.bak s/a/b/ f" "se""d -i.bak s/a/b/ f" | grep -c -E -e "$pattern")"
  assert_eq 0 "$(printf '%s\n' "rewrite f se""d s/a/b/" "se""d -n 1p f | grep -i x" | grep -c -E -e "$pattern")"
  assert_eq '' "$(code_lines "$pattern")"
}
