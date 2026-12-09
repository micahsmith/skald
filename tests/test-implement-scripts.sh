# Tests for the shell scripts of the implement skill.

# Keeps __pycache__ out of skills/, which the build copies to the dist branch.
export PYTHONDONTWRITEBYTECODE=1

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
  probe_sh "$WT" "$WD"
  assert_status 0
  assert_eq "$(printf '%s\n' 'SKILL: code-skillset:deep-review' \
    'SKILL: code-skillset:validate-review' 'SKILL: code-skillset:fix-review')" "$stdout"
}

test_probe_prefers_the_exact_name() {
  setup_scripts
  FAKE_SKILLS=code-skillset:deep-review,deep-review,validate-review,fix-review probe_sh "$WT" "$WD"
  assert_status 0
  assert_eq "$(printf '%s\n' 'SKILL: deep-review' 'SKILL: validate-review' 'SKILL: fix-review')" \
    "$stdout"
}

test_probe_fails_on_two_prefixed_matches() {
  setup_scripts
  FAKE_SKILLS=a:fix-review,b:fix-review,deep-review,validate-review probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" a:fix-review
  assert_contains "$stdout" b:fix-review
}

test_probe_fails_without_fix_review() {
  setup_scripts
  FAKE_SKILLS=code-skillset:deep-review,code-skillset:validate-review probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" fix-review
  assert_contains "$stdout" permissions
  assert_contains "$stdout" additionalDirectories
  assert_contains "$stdout" .claude/settings.local.json
}

test_probe_fails_without_the_reply_file() {
  setup_scripts
  FAKE_NO_REPLY=1 probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" probe-reply.txt
}

test_probe_fails_on_a_permission_denial() {
  setup_scripts
  FAKE_DENIAL=Write probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" Write
}

test_probe_fails_without_shell_commands() {
  setup_scripts
  FAKE_NO_SHELL=1 probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" 'git status'
}

test_probe_fails_when_the_child_fails() {
  setup_scripts
  FAKE_EXIT=1 probe_sh "$WT" "$WD"
  assert_status 1
  assert_reason_lines
  assert_contains "$stdout" logs/probe.err
}

test_probe_runs_the_child_as_specified() {
  setup_scripts
  FAKE_RECORD=$SANDBOX/rec probe_sh "$WT" "$WD"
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
  [ -f "$WD/logs/probe.jsonl" ] || fail "$WD/logs/probe.jsonl is missing"
}

test_probe_usage_exits_2() {
  setup_scripts
  probe_sh "$WT"
  assert_status 2
  assert_contains "$stderr" probe.sh
}

test_child_runs_in_the_worktree_with_exact_flags() {
  setup_scripts
  FAKE_RECORD=$SANDBOX/rec FAKE_SLEEP=1 child_sh "$WT" "$WD" t1-implementation-review '/x a b'
  assert_status 0
  [ -f "$SANDBOX/rec.done" ] || fail "child.sh returned before the child ended"
  assert_eq 7 "$(grep -c '' "$SANDBOX/rec")"
  assert_eq "$(printf '%s\n' "$WT" -p '/x a b' --output-format json --add-dir "$WD")" \
    "$(cat "$SANDBOX/rec")"
  grep -q '"type":"result"' "$WD/logs/t1-implementation-review.json" ||
    fail "the log lacks the result event: $(cat "$WD/logs/t1-implementation-review.json")"
}

test_child_exits_with_the_child_code() {
  setup_scripts
  FAKE_EXIT=3 child_sh "$WT" "$WD" t1-implementation-review '/x a b'
  assert_status 3
}

test_child_passes_the_prompt_unchanged() {
  setup_scripts
  prompt='/x $HOME `y` "z"  two'
  FAKE_RECORD=$SANDBOX/rec child_sh "$WT" "$WD" t1-implementation-review "$prompt"
  assert_status 0
  assert_eq "$prompt" "$(sed -n 3p "$SANDBOX/rec")"
}

test_child_usage_exits_2() {
  setup_scripts
  child_sh "$WT" "$WD" t1-implementation-review
  assert_status 2
  assert_contains "$stderr" child.sh
}
