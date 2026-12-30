# Helpers that the tests of implement-flow and run-review-flow share. A test file that sources this
# file defines run_py, which runs its flow's run.py, and sets LOG, the run log; TREE, the run's tree;
# and REVIEWS, the reviews folder.

# Sets OUT to the output of next, and STEP to its step.
next_step() {
  run_py next "$LOG"
  assert_status 0
  OUT=$stdout
  STEP=$(key STEP)
}

# Fails unless OUT is the 4-line stop block.
assert_stopped() {
  assert_eq stopped "$(key STEP)"
  assert_eq 'STEP REASON DETAIL NEXT' "$(printf '%s\n' "$OUT" | sed 's/=.*//' | paste -s -d ' ' -)"
}

# Prints the value of the first $1= line of OUT.
key() {
  printf '%s\n' "$OUT" |
    awk -v k="$1=" 'index($0, k) == 1 && !done { print substr($0, length(k) + 1); done = 1 }'
}

# Prints the value of every $1= line of OUT, one per line.
keys() {
  printf '%s\n' "$OUT" | awk -v k="$1=" 'index($0, k) == 1 { print substr($0, length(k) + 1) }'
}

# Prints the names of the keys of OUT after the 7 that every step prints, on one line.
kind_keys() {
  printf '%s\n' "$OUT" |
    awk 'NR > 7 { sub(/=.*/, ""); printf "%s%s", sep, $0; sep = " " } END { print "" }'
}

# Pipes each argument after the result, as one line, into record for the current step.
rec() {
  local result=$1
  shift
  printf '%s\n' "$@" > "$SANDBOX/.stdin"
  run_py record "$LOG" "$STEP" "$result" < "$SANDBOX/.stdin"
}

# Does what a passing coordinator does for the current step. A kind that only one flow has goes to
# advance_other, which that flow's test file defines.
advance() {
  case $(key KIND) in
    probe)
      rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review' \
        'SKILL: code-skillset:fix-review' ;;
    find-tests) rec ok 'SUITE: python3 -m unittest' 'SUBSET: python3 -m unittest <module>' ;;
    run-tests | triage) rec ok ;;
    child)
      fake_review
      rec done ;;
    commit) run_py commit "$LOG" "$STEP" ;;
    *)
      declare -F advance_other > /dev/null ||
        fail "advance has no action for KIND=$(key KIND)"
      advance_other ;;
  esac
  assert_status 0
}

# Does what the child of the current step does, with the files of the review variant that
# REVIEW_<label> names, else $REVIEW, else clean. A -review child makes the next numbered review
# directory in REVIEWS. A -validate, -fix, or -polish child writes into the directory at the end of
# its PROMPT. A -fix child also changes TREE, unless FIX_CHANGE_<label> or FIX_CHANGE is 0. A -polish
# child copies the variant's polish-fixes.md, else its fixes.md, and changes TREE unless
# POLISH_CHANGE_<label> is 0.
fake_review() {
  local label name variant change polish dir last
  label=${STEP%-*}
  name=$(printf '%s' "$label" | tr - _)
  variant=REVIEW_$name
  variant=$REPO/tests/fixtures/flow/reviews/${!variant:-${REVIEW:-clean}}
  change=FIX_CHANGE_$name
  change=${!change:-${FIX_CHANGE:-1}}
  polish=POLISH_CHANGE_$name
  polish=${!polish:-1}
  dir=$(key PROMPT)
  dir=${dir##* }
  case $STEP in
    *-review)
      mkdir -p "$REVIEWS"
      last=$(ls "$REVIEWS" | sed -n 's/^\([0-9][0-9]*\)-.*/\1/p' | sort -n | tail -n 1)
      dir=$REVIEWS/$(printf '%02d' $((10#${last:-0} + 1)))-$label
      mkdir "$dir"
      cp "$variant/report.md" "$dir/" ;;
    *-validate)
      cp "$variant/validation.md" "$dir/"
      python3 "$REPO/skills/validate-review/scripts/triage.py" render "$dir" > /dev/null ;;
    *-fix)
      [ ! -f "$variant/fixes.md" ] || cp "$variant/fixes.md" "$dir/"
      python3 "$REPO/skills/validate-review/scripts/triage.py" render "$dir" > /dev/null
      [ "$change" = 0 ] || printf '%s\n' "$label" > "$TREE/$label-fix.txt" ;;
    *-polish)
      if [ -f "$variant/polish-fixes.md" ]; then
        cp "$variant/polish-fixes.md" "$dir/fixes.md"
      else
        cp "$variant/fixes.md" "$dir/fixes.md"
      fi
      python3 "$REPO/skills/validate-review/scripts/triage.py" render "$dir" > /dev/null
      [ "$polish" = 0 ] || printf '%s\n' "$label" > "$TREE/$label-polish.txt" ;;
  esac
}

# Writes $1 to the LOG of the current step, as child.sh does with the child's JSON result.
write_child_log() {
  mkdir -p "$(dirname "$(key LOG)")"
  printf '%s\n' "$1" > "$(key LOG)"
}

# Calls next_step and advance until STEP is $1, and fails when it meets stopped or done first. When
# ON_STEP names a function, calls it after each next_step.
drive_to() {
  while :; do
    next_step
    [ -z "${ON_STEP:-}" ] || "$ON_STEP"
    [ "$STEP" != "$1" ] || return 0
    case $STEP in
      stopped | done) fail "$(printf 'drive_to %s met STEP=%s:\n%s' "$1" "$STEP" "$OUT")" ;;
    esac
    advance
  done
}

# Prints the Commit cell of the newest row of step $1.
commit_of() {
  awk -F ' *[|] *' -v step="$1" '/^## / { exit } $2 == step { commit = $5 } END { print commit }' \
    "$LOG"
}

# Prints the step and the result of each row of the log's step table, one row per line.
rows() {
  awk -F ' [|] ' '/^## / { exit } /^[|] / && $1 != "| Step" && $1 != "| ---" { print substr($1, 3), $3 }' "$LOG"
}

save_log() {
  cp "$LOG" "$SANDBOX/saved-log"
}

assert_log_unchanged() {
  cmp -s "$SANDBOX/saved-log" "$LOG" || fail "$(diff "$SANDBOX/saved-log" "$LOG")"
}

# Appends "<STEP> <KIND>" to $SANDBOX/steps, or "done" for STEP=done. Checks that every other step
# prints the 7 common keys first, at attempt 1.
collect_steps() {
  if [ "$STEP" = done ]; then
    printf 'done\n' >> "$SANDBOX/steps"
    return
  fi
  printf '%s %s\n' "$STEP" "$(key KIND)" >> "$SANDBOX/steps"
  assert_eq "$(printf '%s\n' STEP KIND ATTEMPT WORK_DIR WORKTREE SPEC SUBSET)" \
    "$(printf '%s\n' "$OUT" | sed -n '1,7s/=.*//p')"
  assert_eq 1 "$(key ATTEMPT)"
}

# Appends "<STEP> <PROMPT>" to $SANDBOX/prompts for each child step.
collect_prompts() {
  [ "$(key KIND)" != child ] || printf '%s %s\n' "$STEP" "$(key PROMPT)" >> "$SANDBOX/prompts"
}

# Prints the PROMPT that collect_prompts saved for step $1.
prompt_of() {
  awk -v step="$1" '$1 == step { sub(/^[^ ]+ /, ""); print; exit }' "$SANDBOX/prompts"
}

# Prints each text that the probe requires of the skill $1, one per line. The probe names them when
# it refuses a plugin whose SKILL.md files are empty.
probe_texts() {
  local root=$SANDBOX/probe-texts skill
  if [ ! -d "$root" ]; then
    mkdir -p "$root/bin"
    ln -s "$REPO/tests/fixtures/flow/fake-claude" "$root/bin/claude"
    git init -q "$root/wt"
    for skill in deep-review validate-review fix-review; do
      mkdir -p "$root/plugin/skills/$skill"
      : > "$root/plugin/skills/$skill/SKILL.md"
    done
    PATH=$root/bin:$PATH FAKE_PLUGIN_ROOT=$root/plugin \
      bash "$REPO/skills/implement-flow/scripts/probe.sh" "$root/wt" "$root/wd" \
      "$root/wd/logs/probe.jsonl" > "$root/reasons" || true
  fi
  sed -n "s/^REASON: .*:$1 skill is outdated: its SKILL.md lacks \(.*\), which the run .*/\1/p" \
    "$root/reasons" | awk '{ gsub(/, /, "\n"); print }'
}

# Fails unless the probe requires each option of the child prompts $1, one per line, from the skill
# that the prompt runs.
assert_probe_covers_prompts() {
  local prompt skill word seen=0
  while IFS= read -r prompt; do
    skill=${prompt%% *}
    skill=${skill##*[:/]}
    for word in $prompt; do
      case $word in --*) ;; *) continue ;; esac
      seen=1
      probe_texts "$skill" | grep -q -x -F -e "$word" ||
        fail "PROBE_TEXTS in shared-scripts/flow.py lacks $word for $skill"
    done
  done <<< "$1"
  [ "$seen" -eq 1 ] || fail "the prompts hold no option: $1"
}

# Appends "<KIND> <key names>" to $SANDBOX/kind-keys at the first step of each kind that
# tests/fixtures/flow/keys.txt lists. A key on adjacent lines, such as TESTS, is named once.
collect_kind_keys() {
  local kind
  kind=$(key KIND)
  [ -n "$kind" ] || return 0
  grep -q "^$kind " "$REPO/tests/fixtures/flow/keys.txt" || return 0
  ! grep -q "^$kind " "$SANDBOX/kind-keys" 2> /dev/null || return 0
  printf '%s %s\n' "$kind" "$(printf '%s\n' "$OUT" | sed 's/=.*//' | uniq | paste -s -d ' ' -)" \
    >> "$SANDBOX/kind-keys"
}

# Fails unless collect_kind_keys saved each line of tests/fixtures/flow/keys.txt, and each line
# starts with the 7 keys that every step prints.
assert_kind_keys() {
  local fixture=$REPO/tests/fixtures/flow/keys.txt
  assert_eq "$(sort "$fixture")" "$(sort "$SANDBOX/kind-keys" 2> /dev/null)"
  assert_eq '' "$(awk -v common='STEP KIND ATTEMPT WORK_DIR WORKTREE SPEC SUBSET' \
    '$2 " " $3 " " $4 " " $5 " " $6 " " $7 " " $8 != common' "$SANDBOX/kind-keys")"
}

collect_steps_and_prompts() {
  collect_steps
  collect_prompts
}

# Prints the base commit of the PROMPT that collect_prompts saved for step $1.
base_of() {
  prompt_of "$1" | awk '{ print $3 }'
}

# Fails unless commits $1 and $2 are the same commit in PROJ, or when either does not resolve. PROJ
# shares its object store with the run's worktree and outlives it.
assert_same_commit() {
  local a b
  a=$(git -C "$PROJ" rev-parse "$1^{commit}") || fail "cannot resolve $1 in $PROJ"
  b=$(git -C "$PROJ" rev-parse "$2^{commit}") || fail "cannot resolve $2 in $PROJ"
  assert_eq "$a" "$b"
}

# Prints the step that collect_steps saved after step $1.
step_after() {
  awk -v step="$1" 'found { print $1; exit } $1 == step { found = 1 }' "$SANDBOX/steps"
}

# Prints every step after step $1, one per line, from the steps file $2, by default the steps that
# collect_steps saved.
steps_after() {
  awk -v step="$1" 'on { print $1 } $1 == step { on = 1 }' "${2:-$SANDBOX/steps}"
}

# Fails when the steps that collect_steps saved hold step $1.
assert_no_step() {
  if awk '{ print $1 }' "$SANDBOX/steps" | grep -q -x -F -e "$1"; then
    fail "$(printf 'the run gave %s:\n%s' "$1" "$(cat "$SANDBOX/steps")")"
  fi
}

# Prints the lines of stdout under the heading "### $1", up to the next heading.
section() {
  printf '%s\n' "$stdout" | awk -v heading="### $1" '/^#/ { on = ($0 == heading); next } on'
}

# Prints the IDs of the issue lines "- <ID> | ..." on stdin, on one line.
issue_ids() {
  sed -n 's/^- \([A-Z]*-[0-9]*\) [|].*/\1/p' | paste -s -d ' ' -
}

# Prints the row of the gate of label $1 in the log's step table.
gate_row() {
  grep "^| $1-gate |" "$LOG" || fail "the log has no row for $1-gate: $(rows)"
}

# Fails unless the PROMPT that collect_prompts saved for step $1 holds the focus of a later review.
assert_focus() {
  assert_contains "$(prompt_of "$1") " ' --focus LOG+SEC+COM+DES '
}

# Fails when the PROMPT that collect_prompts saved for step $1 holds --focus, or when none is saved.
assert_no_focus() {
  local prompt
  prompt=$(prompt_of "$1")
  assert_contains "$prompt" deep-review
  assert_lacks "$prompt" --focus
}

# Does the work of the child of the current step and records done, twice. Fails unless the check of
# the child fails each time and the run then stops at that step.
assert_child_fails_twice() {
  local step=$STEP attempt
  for attempt in 1 2; do
    assert_eq "$step" "$STEP"
    assert_eq "$attempt" "$(key ATTEMPT)"
    fake_review
    rec done
    assert_status 0
    assert_eq RESULT=failed "$stdout"
    next_step
  done
  assert_stopped
  assert_contains "$(key REASON)" "$step"
}

# Fails unless the batch in stdout names the STY-1 of the declined-major variant in Declined Issues,
# after a link to the status.md path that ends with $1, and in no other list.
assert_declined() {
  local declined
  declined=$(section 'Declined Issues')
  assert_contains "$declined" "$1)"
  grep -q -x -F -e '- STY-1 | Major | Long function | The project guide asks for this form.' \
    <<< "$declined" || fail "$(printf 'Declined Issues lacks STY-1:\n%s' "$stdout")"
  assert_eq 1 "$(grep -c '^- STY-1 |' <<< "$stdout")"
}

# Fails when a step has two ok or empty rows in the log. Each resume adds a resume row and a probe.
assert_no_repeated_step() {
  local repeated
  repeated=$(rows |
    awk '$1 != "probe" && $1 != "resume" && ($2 == "ok" || $2 == "empty") { print $1 }' |
    sort |
    uniq -d)
  assert_eq '' "$repeated"
}
