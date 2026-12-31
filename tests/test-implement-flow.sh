# Tests for run.py of the implement-flow skill.

. "$REPO/tests/plan-helpers.sh"
. "$REPO/tests/flow-helpers.sh"

# The only place that names the script, so that a port of the script changes only this variable.
RUN_PY=$REPO/skills/implement-flow/scripts/run.py

run_py() {
  run python3 "$RUN_PY" "$@"
}

# Builds $SANDBOX/proj, a repository on main with one commit, and changes into it. Its .gitignore
# lists scratch/. Copies the fixture plan and its spec into the work directory $1, by default
# scratch/wordstats.
new_repo() {
  local dir=${1:-scratch/wordstats}
  PROJ=$SANDBOX/proj
  mkdir -p "$PROJ/$dir"
  cd "$PROJ"
  git init -q
  printf '# proj\n' > README.md
  printf 'scratch/\n' > .gitignore
  git add README.md .gitignore
  git commit -q -m 'Add the README'
  cp "$REPO/tests/fixtures/implement-flow/plan-2026-12-09.md" \
    "$REPO/tests/fixtures/check-plan/spec-2026-12-08.md" "$dir/"
  WD=$PROJ/$dir
  WT=$WD/worktree
  TREE=$WT
  REVIEWS=$WD/reviews
  [ "${WD##*/}" != reviews ] || REVIEWS=$WD
  LOG=$WD/run-2026-12-09.md
  START=$(git rev-parse main)
}

new_run() {
  new_repo "$@"
  run_py init "${1:-scratch/wordstats}/plan-2026-12-09.md" feature/wordstats
  assert_status 0
}

# new_run with a plan whose Spec is None and whose own Acceptance Criteria section holds the six
# criteria of the spec. The spec is not copied.
nospec_run() {
  new_repo
  nospec_plan "$WD/plan-2026-12-09.md" "$WD/spec-2026-12-08.md"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
}

# new_run with the plan split into one tier file per tier.
split_run() {
  new_repo
  split_plan "$WD/plan-2026-12-09.md" 2
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
}

# Does what a passing coordinator does for a step of a kind that only implement-flow has.
advance_other() {
  case $(key KIND) in
    unit)
      printf '%s\n' "$STEP" > "$WT/$STEP.txt"
      rec ok "TESTS: python3 -m unittest tests.$STEP" ;;
    fixtures)
      mkdir -p "$WT/fixtures"
      printf '%s\n' "$STEP" > "$WT/fixtures/$STEP.txt"
      rec ok "FILES: fixtures/$STEP.txt" 'TESTS: none' ;;
    tests)
      mkdir -p "$WT/tests"
      printf '%s\n' "$STEP" > "$WT/tests/$STEP.txt"
      rec ok "TESTS: python3 -m unittest tests.$STEP" ;;
    interface)
      write_output
      rec done ;;
    agent-test)
      write_output
      rec ok ;;
    *) fail "advance has no action for KIND=$(key KIND)" ;;
  esac
}

# Writes the file that OUTPUT names.
write_output() {
  mkdir -p "$(dirname "$(key OUTPUT)")"
  printf '# %s\n' "$STEP" > "$(key OUTPUT)"
}

# Prints the keys of the log's Hashes table, one per line.
hash_keys() {
  awk '/^## / { on = ($0 == "## Hashes"); next } on && /^[|] / { print $2 }' "$LOG" |
    grep -v -x -e Entry -e ---
}

# Prints the path of the file that git rev-parse --git-path info/exclude names.
exclude_file() {
  local path
  path=$(git -C "$PROJ" rev-parse --git-path info/exclude)
  case $path in
    /*) printf '%s\n' "$path" ;;
    *) printf '%s\n' "$PROJ/$path" ;;
  esac
}

# Fails when $1 exists in the repository as a branch.
assert_no_branch() {
  if git -C "$PROJ" show-ref --verify --quiet "refs/heads/$1"; then
    fail "the branch $1 exists"
  fi
}

test_init_creates_branch_worktree_and_log() {
  new_repo plans/wordstats
  run_py init plans/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
  assert_eq "RUN_LOG=$PROJ/plans/wordstats/run-2026-12-09.md" "$stdout"
  assert_eq "$START" "$(git rev-parse feature/wordstats)"
  assert_eq "$PROJ/plans/wordstats/worktree" "$(git -C "$WT" rev-parse --show-toplevel)"
  assert_eq feature/wordstats "$(git -C "$WT" symbolic-ref --short HEAD)"
  grep -q -x -F /plans/wordstats/worktree/ "$(exclude_file)" ||
    fail "the exclude file lacks /plans/wordstats/worktree/"
  grep -q -x -F /plans/wordstats/logs/ "$(exclude_file)" ||
    fail "the exclude file lacks /plans/wordstats/logs/"
  listed=$(git status --porcelain --untracked-files=all)
  case $listed in *worktree*) fail "git status lists the worktree: $listed" ;; esac
  assert_eq '# Run: Word stats' "$(sed -n 1p "$LOG")"
  log=$(cat "$LOG")
  assert_contains "$log" '[plan-2026-12-09.md](plan-2026-12-09.md)'
  assert_contains "$log" '[spec-2026-12-08.md](spec-2026-12-08.md)'
  assert_contains "$log" \
    "- **Branch:** \`feature/wordstats\` in \`worktree/\`, from \`main\` at \`$(git rev-parse main)\`"
  assert_contains "$log" '- **Status:** running'
  assert_eq "$(printf '%s\n' header t1-table t2-table t1-U1 t1-U2 t1-F1 t1-T1 t1-T2 t1-T3 t2-U3 \
    t2-T4 t2-T5 | sort)" "$(hash_keys | sort)"
}

test_init_in_an_ignored_folder_adds_no_exclude_entry() {
  new_run
  if [ -f "$(exclude_file)" ] && grep -q worktree "$(exclude_file)"; then
    fail "the exclude file names the worktree: $(cat "$(exclude_file)")"
  fi
}

test_init_refuses_a_failing_plan() {
  new_repo
  rewrite "$WD/plan-2026-12-09.md" awk '
    !done && $0 == "- **Kind.** automated" { $0 = "- **Kind.** manual"; done = 1 }
    1
  '
  exclude=$(cat "$(exclude_file)" 2> /dev/null || true)
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  grep -q -E 'T1.*manual|manual.*T1' <<< "$stdout" || fail "no stdout line names T1 and manual"
  assert_no_branch feature/wordstats
  assert_missing "$WT"
  assert_missing "$LOG"
  assert_eq "$exclude" "$(cat "$(exclude_file)" 2> /dev/null || true)"
}

test_init_refuses_a_branch_name_the_shell_would_expand() {
  new_repo
  run_py init scratch/wordstats/plan-2026-12-09.md 'feat$(id)'
  assert_status 1
  assert_contains "$stdout" 'branch name'
  assert_missing "$WT"
  assert_missing "$LOG"
}

test_init_refuses_a_spec_path_the_shell_would_expand() {
  new_repo
  rewrite "$WD/plan-2026-12-09.md" sed 's/^\*\*Spec\.\*\* .*/**Spec.** [s](s`touch${IFS}pwned`.md)/'
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_missing "$WT"
  assert_missing "$LOG"
}

# A value edited in the run log must pass the same prompt-safe check as `init`.
test_unsafe_text_in_the_run_log_is_refused_by_later_commands() {
  new_run
  rewrite "$LOG" sed 's|`feature/wordstats` in|`feature/x --spec /o/s.md` in|'
  run_py next "$LOG"
  assert_status 2
  assert_contains "$stderr" 'branch name'
  assert_eq '' "$stdout"
}

test_unsafe_run_folder_is_refused_without_blaming_the_run_log() {
  new_run
  mkdir "$WD/my run"
  cp "$LOG" "$WD/my run/"
  run_py next "$WD/my run/$(basename "$LOG")"
  assert_status 2
  assert_contains "$stderr" 'run folder'
  assert_contains "$stderr" 'Move the run'
  assert_eq '' "$stdout"
}

# The start commit and the Commit cells reach RANGE and review prompts, so they must be hex hashes.
test_non_hash_start_in_the_run_log_is_refused_by_later_commands() {
  new_run
  rewrite "$LOG" sed 's|, from `\([^`]*\)` at `[0-9a-f]*`$|, from `\1` at `abc --spec /o/s.md`|'
  run_py next "$LOG"
  assert_status 2
  assert_contains "$stderr" 'Branch line'
  assert_eq '' "$stdout"
}

test_non_hash_commit_cell_in_the_run_log_is_refused_by_later_commands() {
  new_run
  rewrite "$LOG" sed '/Commit | Detail/{n;a\
| probe | 1 | done | $(id) | x |
}'
  run_py next "$LOG"
  assert_status 2
  assert_contains "$stderr" 'Commit cell'
  assert_eq '' "$stdout"
}

test_init_refuses_an_existing_branch() {
  new_repo
  git branch feature/wordstats
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_contains "$stdout" feature/wordstats
  assert_eq "$START" "$(git rev-parse feature/wordstats)"
  assert_missing "$WT"
  assert_missing "$LOG"
}

test_init_refuses_a_missing_start_branch() {
  new_repo
  rewrite "$WD/plan-2026-12-09.md" sed 's/^\*\*Start branch.\*\* .*/**Start branch.** `nope`/'
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_contains "$stdout" nope
  assert_no_branch feature/wordstats
  assert_missing "$WT"
  assert_missing "$LOG"
}

test_init_refuses_an_existing_worktree_folder() {
  new_repo
  mkdir "$WD/worktree"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_contains "$stdout" worktree
  assert_no_branch feature/wordstats
  assert_missing "$LOG"
}

test_init_refuses_an_existing_run() {
  new_run
  save_log
  run_py init scratch/wordstats/plan-2026-12-09.md other
  assert_status 1
  assert_log_unchanged
  assert_no_branch other
}

test_init_does_not_write_through_a_symlink_at_the_temporary_name() {
  new_repo
  printf 'outside\n' > "$SANDBOX/outside"
  ln -s "$SANDBOX/outside" "$WD/.run-2026-12-09.md.tmp"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
  assert_eq outside "$(cat "$SANDBOX/outside")"
  [ -f "$LOG" ] && [ ! -L "$LOG" ] || fail "the run log is not a regular file"
}

test_init_refuses_a_symlink_at_the_logs_folder() {
  new_repo
  mkdir "$SANDBOX/outside"
  ln -s "$SANDBOX/outside" "$WD/logs"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_contains "$stdout" "$WD/logs is a symlink"
  assert_no_branch feature/wordstats
  assert_missing "$LOG"
}

test_init_refuses_a_symlink_in_the_logs_folder() {
  new_repo
  mkdir "$WD/logs"
  ln -s "$SANDBOX/outside" "$WD/logs/probe.jsonl"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 1
  assert_contains "$stdout" "$WD/logs/probe.jsonl is a symlink"
  assert_no_branch feature/wordstats
  assert_missing "$LOG"
}

test_init_accepts_an_ordinary_logs_folder() {
  new_repo
  mkdir -p "$WD/logs/older"
  printf 'old\n' > "$WD/logs/probe.jsonl"
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
}

test_first_next_gives_the_probe() {
  new_run
  run_py next "$LOG"
  assert_status 0
  assert_eq "$(printf '%s\n' STEP=probe KIND=probe ATTEMPT=1 "WORK_DIR=$WD" "WORKTREE=$WD/worktree" \
    "SPEC=$WD/spec-2026-12-08.md" SUBSET= "LOG=$WD/logs/probe.jsonl")" "$stdout"
}

test_start_steps_come_in_order() {
  new_run
  next_step
  assert_eq probe "$STEP"
  advance
  next_step
  assert_eq test-commands "$STEP"
  assert_eq find-tests "$(key KIND)"
  advance
  next_step
  assert_eq baseline "$STEP"
  assert_eq run-tests "$(key KIND)"
  assert_eq 'python3 -m unittest' "$(key TESTS)"
  assert_eq 'python3 -m unittest <module>' "$(key SUBSET)"
  advance
  next_step
  assert_eq t1-U1 "$STEP"
  assert_eq unit "$(key KIND)"
  assert_eq 1 "$(key TIER)"
  assert_eq U1 "$(key UNIT)"
  assert_eq "$WD/plan-2026-12-09.md" "$(key PLAN_FILE)"
  if grep -q '^TESTS=' <<< "$OUT"; then
    fail "t1-U1 prints TESTS: $OUT"
  fi
  skills=$(grep '^- \*\*Skills:\*\*' "$LOG")
  for skill in deep-review validate-review fix-review; do
    assert_contains "$skills" "code-skillset:$skill"
  done
  tests=$(grep '^- \*\*Tests:\*\*' "$LOG")
  assert_contains "$tests" 'python3 -m unittest'
  assert_contains "$tests" 'python3 -m unittest <module>'
}

# Fails the probe, and checks the stop that follows.
fail_probe() {
  new_run
  next_step
  rec failed 'REASON: the child lacks fix-review'
  assert_status 0
  run_py next "$LOG"
  assert_status 0
  OUT=$stdout
  assert_eq 4 "$(grep -c '' <<< "$OUT")"
  assert_eq STEP=stopped "$(sed -n 1p <<< "$OUT")"
}

test_failed_probe_stops_the_run() {
  fail_probe
  first=$stdout
  assert_contains "$(key REASON)" probe
  assert_contains "$(key REASON)" fix-review
  assert_eq "$WD/logs/probe.jsonl" "$(key DETAIL)"
  case $(key NEXT) in
    *"Then run /implement-flow $WD/plan-2026-12-09.md.") ;;
    *) fail "NEXT does not end with the plan: $(key NEXT)" ;;
  esac
  assert_eq '- **Status:** stopped at `probe`' "$(grep '^- \*\*Status:\*\*' "$LOG")"
  save_log
  run_py next "$LOG"
  assert_status 0
  assert_eq "$first" "$stdout"
  assert_log_unchanged
}

# Fails test-commands, and checks the stop that follows.
fail_test_commands() {
  new_run
  next_step
  advance
  next_step
  rec failed 'REASON: no test command found'
  assert_status 0
  next_step
  assert_eq stopped "$STEP"
}

test_failed_test_commands_stops_the_run() {
  fail_test_commands
  assert_contains "$(key REASON)" test-commands
  assert_contains "$(key NEXT)" 'project guidance'
}

# Records a red baseline, and checks the stop that follows.
red_baseline() {
  new_run
  next_step
  advance
  next_step
  advance
  next_step
  rec red 'FAILED: tests.test_x'
  assert_status 0
  next_step
  assert_eq stopped "$STEP"
  assert_eq "$(printf '%s\n' 'probe ok' 'test-commands ok' 'baseline red' 'baseline stop')" \
    "$(rows)"
}

test_red_baseline_stops_the_run() {
  red_baseline
  assert_contains "$(key REASON)" baseline
  assert_contains "$(key REASON)" tests.test_x
  assert_contains "$(key NEXT)" "$WD/worktree"
}

test_record_refuses_another_step() {
  new_run
  save_log
  printf '%s\n' 'SUITE: python3 -m unittest' 'SUBSET: python3 -m unittest <module>' > "$SANDBOX/in"
  run_py record "$LOG" test-commands ok < "$SANDBOX/in"
  assert_status 1
  assert_contains "$stdout" probe
  assert_log_unchanged
}

test_record_refuses_a_result_outside_the_kind() {
  new_run
  next_step
  save_log
  rec done
  assert_status 1
  assert_log_unchanged
}

test_record_refuses_a_missing_required_line() {
  new_run
  next_step
  save_log
  rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review'
  assert_status 1
  assert_contains "$stdout" fix-review
  assert_log_unchanged
}

test_record_refuses_while_stopped() {
  new_run
  next_step
  rec failed 'REASON: the child lacks fix-review'
  next_step
  assert_eq stopped "$STEP"
  save_log
  STEP=probe
  rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review' \
    'SKILL: code-skillset:fix-review'
  assert_status 1
  assert_log_unchanged
}

test_detail_round_trips() {
  new_run
  next_step
  advance
  next_step
  suite='bash t.sh | tee "$HOME/x" — a `b` \n c\d'
  rec ok "SUITE: $suite" 'SUBSET: bash t.sh <file>'
  assert_status 0
  next_step
  assert_eq baseline "$STEP"
  assert_eq "$suite" "$(key TESTS)"
  assert_eq 'bash t.sh <file>' "$(key SUBSET)"
}

test_usage_exits_2() {
  run_py
  assert_status 2
  assert_contains "$stderr" 'record <run-log> <step> <result>'
  assert_eq '' "$stdout"
  run_py next
  assert_status 2
  assert_contains "$stderr" 'record <run-log> <step> <result>'
  assert_eq '' "$stdout"
}

test_missing_run_log_exits_2() {
  run_py next nope/run-2026-12-09.md
  assert_status 2
  assert_contains "$stderr" nope/run-2026-12-09.md
  case $stderr in *Traceback*) fail "stderr holds a traceback: $stderr" ;; esac
  assert_eq '' "$stdout"
}

test_old_python_exits_2() {
  new_run
  old_python
  PYTHONPATH="$SANDBOX/py310" run_py next "$LOG"
  assert_status 2
  assert_contains "$stderr" 3.11
  assert_contains "$stderr" 3.10.0
  assert_eq '' "$stdout"
}

# Prints a checksum of every file under $WD outside worktree/, the refs, and the worktree HEAD.
snapshot() {
  (cd "$WD" && find . -path ./worktree -prune -o -type f -print) | LC_ALL=C sort |
    while IFS= read -r file; do
      printf '%s %s\n' "$(cksum < "$WD/$file")" "$file"
    done
  git -C "$PROJ" for-each-ref
  git -C "$WT" rev-parse HEAD
}

# Runs triage.py summary on the review variant $1.
variant_summary() {
  run python3 "$REPO/skills/validate-review/scripts/triage.py" summary \
    "$REPO/tests/fixtures/flow/reviews/$1"
  assert_status 0
}

# Runs triage.py summary on a copy of the review variant $1 whose fixes.md is the variant's
# polish-fixes.md.
polish_summary() {
  local variant=$REPO/tests/fixtures/flow/reviews/$1 dir=$SANDBOX/polish-$1
  mkdir "$dir"
  cp "$variant/report.md" "$variant/validation.md" "$dir/"
  cp "$variant/polish-fixes.md" "$dir/fixes.md"
  run python3 "$REPO/skills/validate-review/scripts/triage.py" summary "$dir"
  assert_status 0
}

# Prints "<ID> | <Severity> | <status>" for each line under "Needs you:" in stdout.
needs_you() {
  printf '%s\n' "$stdout" | awk -F ' [|] ' 'on { print $1 " | " $2 " | " $3 } $0 == "Needs you:" { on = 1 }'
}

test_full_run_follows_the_step_order() {
  new_run
  ON_STEP=collect_steps
  drive_to done
  assert_eq "$(cat "$REPO/tests/fixtures/implement-flow/steps.txt")" "$(cat "$SANDBOX/steps")"
  assert_eq "$(printf '%s-gate ok\n' t1-tier t2-tier final-r1)" "$(rows | grep -e '-gate ')"
  assert_eq '- **Status:** complete' "$(grep '^- \*\*Status:\*\*' "$LOG")"
}

test_step_keys_match_their_kind() {
  new_run
  drive_to t1-U1
  assert_eq 'TIER UNIT PLAN_FILE' "$(kind_keys)"
  drive_to t1-implementation-commit
  assert_eq MESSAGE "$(kind_keys)"
  assert_eq 't1-implementation: Words are split, counted, and ranked' "$(key MESSAGE)"
  drive_to t1-fixtures
  assert_eq 'TIER PLAN_FILE' "$(kind_keys)"
  assert_eq 1 "$(key TIER)"
  assert_eq "$WD/plan-2026-12-09.md" "$(key PLAN_FILE)"
  drive_to t1-interface
  assert_eq 'TIER RANGE OUTPUT' "$(kind_keys)"
  assert_eq "$START..$(git rev-parse feature/wordstats)" "$(key RANGE)"
  assert_eq "$WD/interfaces/t1.md" "$(key OUTPUT)"
  drive_to t1-T3
  assert_eq 'TEST PLAN_FILE INTERFACES OUTPUT' "$(kind_keys)"
  assert_eq T3 "$(key TEST)"
  assert_eq "$WD/interfaces/t1.md" "$(key INTERFACES)"
  assert_eq "$WD/agent-tests/T3.md" "$(key OUTPUT)"
  drive_to t1-tier-fix
  assert_eq 'PROMPT LOG' "$(kind_keys)"
  assert_eq "$WD/logs/t1-tier-fix.json" "$(key LOG)"
  drive_to t1-tier-tests
  assert_eq TESTS "$(kind_keys)"
  drive_to t2-tests
  assert_eq 'TIER PLAN_FILE INTERFACES FIXTURES' "$(kind_keys)"
  assert_eq "$WD/interfaces/t1.md, $WD/interfaces/t2.md" "$(key INTERFACES)"
  assert_eq fixtures/t1-fixtures.txt "$(key FIXTURES)"
}

test_commit_messages_name_the_stream_and_the_step_title() {
  new_run
  drive_to done
  t1='Words are split, counted, and ranked'
  t2='wordstats prints a report, and the README documents it'
  assert_eq "$(printf '%s\n' "t1-implementation: $t1" "t1-fixtures: $t1" "t1-tests: $t1" \
    't1-tier: review fixes' "t2-implementation: $t2" "t2-tests: $t2" 't2-tier: review fixes' \
    'final-r1: review fixes')" \
    "$(git log --reverse --format=%s "$START..feature/wordstats")"
  assert_eq "$(printf '%s\n' 'suite-commit empty' 'final-suite-commit empty')" \
    "$(rows | grep -e '^suite-commit ' -e '^final-suite-commit ')"
}

test_commit_rows_store_full_shas() {
  new_run
  drive_to done
  assert_eq "$(git -C "$WT" rev-parse feature/wordstats)" "$(commit_of final-r1-fixes-commit)"
}

test_empty_stream_commit_goes_on_to_the_next_stream() {
  new_run
  drive_to t1-U1
  rec ok 'TESTS: none'
  assert_status 0
  next_step
  assert_eq t1-U2 "$STEP"
  rec ok 'TESTS: none'
  assert_status 0
  next_step
  assert_eq t1-implementation-commit "$STEP"
  run_py commit "$LOG" "$STEP"
  assert_status 0
  assert_eq RESULT=empty "$stdout"
  assert_eq 't1-implementation-commit empty' "$(rows | grep '^t1-implementation-commit ')"
  next_step
  assert_eq t1-fixtures "$STEP"
}

test_tier_without_a_commit_skips_its_checkpoint() {
  new_run
  drive_to t1-U1
  until [ "$STEP" = t2-U3 ]; do
    case $STEP in
      t1-tier-* | stopped | done) fail "the run reached $STEP: $(rows)" ;;
    esac
    case $(key KIND) in
      unit | tests) rec ok 'TESTS: none' ;;
      fixtures) rec ok 'FILES: none' 'TESTS: none' ;;
      *) advance ;;
    esac
    assert_status 0
    next_step
  done
  assert_eq "$(printf 't1-%s-commit empty\n' implementation fixtures tests)" \
    "$(rows | grep '^t1-.*-commit ')"
}

test_commit_records_a_newer_head() {
  new_run
  drive_to t1-implementation-commit
  git -C "$WT" add -A
  git -C "$WT" commit -q -m manual
  count=$(git rev-list --count feature/wordstats)
  run_py commit "$LOG" t1-implementation-commit
  assert_status 0
  OUT=$stdout
  assert_eq 'RESULT COMMIT' "$(printf '%s\n' "$OUT" | sed 's/=.*//' | paste -s -d ' ' -)"
  assert_eq ok "$(key RESULT)"
  assert_same_commit feature/wordstats "$(key COMMIT)"
  assert_eq manual "$(git log -1 --format=%s feature/wordstats)"
  assert_eq "$count" "$(git rev-list --count feature/wordstats)"
}

test_commit_prints_no_result_when_the_log_cannot_be_written() {
  new_run
  drive_to t1-implementation-commit
  # A folder in the place of the temporary file makes the write fail, also for root.
  mkdir "$(dirname "$LOG")/.$(basename "$LOG").tmp"
  run_py commit "$LOG" t1-implementation-commit
  [ "$status" -ne 0 ] || fail 'commit exits 0 without a saved row'
  assert_eq '' "$stdout"
}

test_review_prompts_name_labels_and_bases() {
  new_run
  ON_STEP=collect_prompts
  drive_to done
  labels=(t1-tier t2-tier final-r1)
  bases=("$START" "$(commit_of t1-tier-fixes-commit)" "$START")
  assert_eq "$(printf '%s-review\n' "${labels[@]}" final-check)" \
    "$(awk '$1 ~ /-review$/ { print $1 }' "$SANDBOX/prompts")"
  for i in 0 1 2; do
    label=${labels[$i]}
    prompt=$(prompt_of "$label-review")
    base=$(printf '%s\n' "$prompt" | awk '{ print $3 }')
    focus=' --focus LOG+SEC+COM+DES'
    [ "$label" != final-r1 ] || focus=
    assert_eq "/code-skillset:deep-review feature/wordstats $base --work-dir $WD --spec $WD/spec-2026-12-08.md --plan $WD/plan-2026-12-09.md --label $label$focus --no-fetch" \
      "$prompt"
    assert_same_commit "${bases[$i]}" "$base"
    dir=$WD/reviews/0$((i + 1))-$label
    assert_eq "/code-skillset:validate-review $dir" "$(prompt_of "$label-validate")"
    floor=
    [ "$label" != final-r1 ] || floor=' --min-sev Major'
    assert_eq "/code-skillset:fix-review --auto$floor $dir" "$(prompt_of "$label-fix")"
  done
}

test_review_base_skips_an_empty_fixes_commit() {
  new_run
  FIX_CHANGE_t1_tier=0
  drive_to t2-tier-review
  assert_eq 't1-tier-fixes-commit empty' "$(rows | grep '^t1-tier-fixes-commit ')"
  assert_same_commit "$(commit_of t1-tests-commit)" \
    "$(printf '%s\n' "$(key PROMPT)" | awk '{ print $3 }')"
}

test_spec_none_passes_spec_none() {
  nospec_run
  drive_to t1-tier-review
  assert_eq none "$(key SPEC)"
  assert_contains "$(key PROMPT)" "--spec none --plan"
  assert_contains "$(key PROMPT)" "--plan $WD/plan-2026-12-09.md"
}

test_fixture_entry_under_tests_adds_the_fixtures_step() {
  new_repo
  rewrite "$WD/plan-2026-12-09.md" awk '
    /^#### T4\./ {
      print "#### F2. A word file\n"
      print "- **Sets up.** A text file that holds `a b b c c c`"
      print "- **Inputs.** A folder to write the file in."
      print "- **Returns.** The path of the file.\n"
    }
    /^- \*\*Setup\.\*\* A file that holds `a b b c c c`/ { sub(/A file/, "F2, a file") }
    1
  '
  run_py init scratch/wordstats/plan-2026-12-09.md feature/wordstats
  assert_status 0
  drive_to t2-fixtures
  assert_eq fixtures "$(key KIND)"
  assert_eq 2 "$(key TIER)"
}

test_review_tests_list_each_command_once() {
  new_run
  REVIEW_t1_tier=tests-lines
  drive_to t1-tier-tests
  assert_eq "$(printf '%s\n' 'python3 -m unittest tests.a' 'python3 -m unittest tests.b' \
    "grep -c 'a\\|b' log.txt")" \
    "$(keys TESTS)"
}

test_review_tests_without_commands_are_skipped() {
  new_run
  REVIEW_t1_tier=no-tests
  drive_to t1-tier-fix
  advance
  next_step
  assert_eq t1-tier-fixes-commit "$STEP"
  grep -q -x -F '| t1-tier-tests | 1 | ok | | TESTS: none |' "$LOG" ||
    fail "the log lacks the t1-tier-tests row: $(rows)"
}

test_review_dir_is_the_highest_new_one() {
  new_run
  drive_to t1-tier-review
  mkdir -p "$WD/reviews/01-t1-tier" "$WD/reviews/02-t1-tier"
  cp "$REPO/tests/fixtures/flow/reviews/clean/report.md" "$WD/reviews/02-t1-tier/"
  rec done
  assert_status 0
  assert_eq RESULT=ok "$stdout"
  next_step
  assert_contains "$(grep '^| t1-tier-review |' "$LOG")" \
    'REVIEW: reviews/02-t1-tier'
  assert_eq "/code-skillset:validate-review $WD/reviews/02-t1-tier" "$(key PROMPT)"
}

test_review_dir_in_a_work_dir_named_reviews() {
  new_run scratch/reviews
  drive_to t1-tier-review
  mkdir "$WD/01-t1-tier"
  cp "$REPO/tests/fixtures/flow/reviews/clean/report.md" "$WD/01-t1-tier/"
  rec done
  assert_status 0
  assert_eq RESULT=ok "$stdout"
  next_step
  assert_contains "$(grep '^| t1-tier-review |' "$LOG")" 'REVIEW: 01-t1-tier'
  assert_eq "/code-skillset:validate-review $WD/01-t1-tier" "$(key PROMPT)"
}

test_split_plan_names_its_tier_files() {
  split_run
  drive_to t1-U1
  assert_eq "$WD/plan-2026-12-09-t1.md" "$(key PLAN_FILE)"
  drive_to t2-U3
  assert_eq "$WD/plan-2026-12-09-t2.md" "$(key PLAN_FILE)"
}

test_done_writes_the_batch_once() {
  new_run
  drive_to done
  snapshot > "$SANDBOX/before"
  for n in 1 2; do
    run_py next "$LOG"
    assert_status 0
    assert_eq STEP=done "$stdout"
  done
  snapshot > "$SANDBOX/after"
  cmp -s "$SANDBOX/before" "$SANDBOX/after" || fail "$(diff "$SANDBOX/before" "$SANDBOX/after")"
  batch=$(awk 'on { print } $0 == "## Final Batch" { on = 1 }' "$LOG")
  [ -n "$(printf '%s' "$batch" | tr -d '[:space:]')" ] || fail "the Final Batch section is empty"
}

test_batch_prints_the_final_batch() {
  new_run
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq '## Final Batch' "$(sed -n 1p <<< "$stdout")"
  assert_contains "$stdout" feature/wordstats
  assert_contains "$stdout" "$WD/worktree"
  assert_eq 8 "$(git rev-list --count "$START..feature/wordstats")"
  for sha in $(git rev-list "$START..feature/wordstats"); do
    assert_word "$stdout" "$(git rev-parse --short "$sha")"
  done
  assert_word "$stdout" T5
  assert_contains "$stdout" 'final-suite: ok'
  assert_contains "$stdout" '### Child Session Costs'
  assert_contains "$stdout" 'Nothing was pushed or merged.'
  # plan-2026-12-29.md T22: the run-review-flow runs are in tests/test-run-review-flow.sh.
  assert_eq None. "$(section 'Declined Issues' | sed '/^$/d')"
}

test_batch_refuses_an_unfinished_run() {
  new_run
  run_py batch "$LOG"
  assert_status 1
}

test_review_variants_match_their_summaries() {
  variant_summary clean
  assert_contains "$stdout" 'Verdicts: 0 open,'
  assert_contains "$(grep '^Statuses:' <<< "$stdout")" '1 fixed'
  assert_contains "$stdout" 'Needs you: none'
  variant_summary major-blocked
  assert_eq 'LOG-3 | Major | blocked' "$(needs_you)"
  variant_summary major-fixed
  assert_contains "$stdout" 'Needs you: none'
  variant_summary below-major
  assert_eq "$(printf '%s\n' 'DES-1 | Suggestion | awaiting-decision' 'STY-1 | Style | blocked')" \
    "$(needs_you)"
  variant_summary below-major-unsettled
  assert_eq "$(printf '%s\n' 'LOG-1 | Suggestion | blocked' 'LOG-2 | Suggestion | unclear')" \
    "$(needs_you)"
  variant_summary queued
  assert_contains "$(grep '^Statuses:' <<< "$stdout")" '1 queued'
  variant_summary in-progress
  assert_contains "$(grep '^Statuses:' <<< "$stdout")" '1 in-progress'
  variant_summary open
  assert_contains "$stdout" 'Verdicts: 1 open,'
  variant_summary tests-lines
  assert_contains "$stdout" 'Needs you: none'
  variant_summary no-tests
  assert_contains "$stdout" 'Needs you: none'
  variant_summary round-major
  assert_eq 'Statuses: 1 validated, 1 fixed' "$(grep '^Statuses:' <<< "$stdout")"
  assert_contains "$stdout" 'Needs you: none'
  polish_summary round-major
  assert_eq 'Statuses: 2 fixed' "$(grep '^Statuses:' <<< "$stdout")"
  assert_contains "$stdout" 'Needs you: none'
  variant_summary round-suggestion
  assert_eq 'Statuses: 1 validated' "$(grep '^Statuses:' <<< "$stdout")"
  assert_contains "$stdout" 'Needs you: none'
  polish_summary round-suggestion
  assert_eq 'Statuses: 1 fixed' "$(grep '^Statuses:' <<< "$stdout")"
  assert_contains "$stdout" 'Needs you: none'
  variant_summary check-major
  assert_contains "$stdout" 'Verdicts: 0 open, 1 confirmed,'
  assert_contains "$stdout" 'Needs you: none'
  grep -q -x -F -e '- **Floor:** Major' \
    "$REPO/tests/fixtures/flow/reviews/check-major/report.md" ||
    fail 'the check-major report has no Floor line'
}

# Records t1-U1 red twice, and checks the retry and the stop that follows.
unit_red_twice() {
  new_run
  drive_to t1-U1
  rec red 'TESTS: python3 -m unittest tests.u1'
  assert_status 0
  next_step
  assert_eq t1-U1 "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  assert_eq 'python3 -m unittest tests.u1' "$(keys TESTS)"
  rec red 'TESTS: python3 -m unittest tests.u1'
  assert_status 0
  next_step
  assert_stopped
}

test_unit_red_retries_then_stops() {
  unit_red_twice
  assert_word "$(key REASON)" t1-U1
  assert_contains "$(key DETAIL)" 'python3 -m unittest tests.u1'
  assert_contains "$(key NEXT)" "$WD/worktree"
}

test_fixtures_red_retries_then_stops() {
  new_run
  drive_to t1-fixtures
  rec red 'TESTS: python3 -m unittest tests.f1'
  assert_status 0
  next_step
  assert_eq t1-fixtures "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  assert_eq 'python3 -m unittest tests.f1' "$(keys TESTS)"
  rec red 'TESTS: python3 -m unittest tests.f1'
  assert_status 0
  next_step
  assert_stopped
  assert_word "$(key REASON)" t1-fixtures
}

# Records t1-tests red, then triage red twice, and checks the path and the stop that follows.
tests_red_triage_twice() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  assert_status 0
  next_step
  assert_eq t1-tests-triage "$STEP"
  assert_eq triage "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
  assert_eq 'FOR PLAN_FILE TESTS' "$(kind_keys)"
  assert_eq t1-tests "$(key FOR)"
  assert_eq "$WD/plan-2026-12-09.md" "$(key PLAN_FILE)"
  assert_eq 'python3 -m unittest tests.t1' "$(keys TESTS)"
  rec red
  assert_status 0
  next_step
  assert_eq t1-tests-triage "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec red
  assert_status 0
  next_step
  assert_stopped
}

test_tests_red_goes_to_triage_then_stops() {
  tests_red_triage_twice
  assert_word "$(key REASON)" t1-tests
}

test_triage_ok_passes_the_step() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  next_step
  assert_eq t1-tests-triage "$STEP"
  rec ok
  assert_status 0
  next_step
  assert_eq t1-T3 "$STEP"
}

test_agent_test_mismatch_goes_to_triage_then_the_test_again() {
  new_run
  drive_to t1-T3
  rec mismatch
  assert_status 0
  next_step
  assert_eq t1-T3-triage "$STEP"
  assert_eq 'FOR PLAN_FILE RECORD' "$(kind_keys)"
  assert_eq t1-T3 "$(key FOR)"
  assert_eq "$WD/agent-tests/T3.md" "$(key RECORD)"
  rec ok
  assert_status 0
  next_step
  assert_eq t1-T3 "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec mismatch
  assert_status 0
  next_step
  assert_stopped
  assert_eq "$WD/agent-tests/T3.md" "$(key DETAIL)"
}

test_review_tests_red_go_to_triage_then_stop() {
  new_run
  drive_to t1-tier-tests
  rec red
  assert_status 0
  next_step
  assert_eq t1-tier-tests-triage "$STEP"
  assert_eq t1-tier-tests "$(key FOR)"
  assert_eq 'python3 -m unittest tests.test_sty' "$(keys TESTS)"
  rec red
  assert_status 0
  next_step
  assert_eq t1-tier-tests-triage "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec red
  assert_status 0
  next_step
  assert_stopped
}

test_suite_triage_fixes_are_committed() {
  new_run
  drive_to suite
  rec red
  assert_status 0
  next_step
  assert_eq suite-triage "$STEP"
  assert_eq "$WD/plan-2026-12-09.md" "$(key PLAN_FILE)"
  printf 'fix\n' > "$WT/suite-fix.txt"
  rec ok
  assert_status 0
  next_step
  assert_eq suite-commit "$STEP"
  assert_eq 'suite: test fixes' "$(key MESSAGE)"
  advance
  assert_eq 'suite: test fixes' "$(git -C "$WT" log -1 --format=%s)"
}

test_final_suite_red_twice_stops() {
  new_run
  drive_to final-suite
  rec red
  assert_status 0
  next_step
  assert_eq final-suite-triage "$STEP"
  rec red
  assert_status 0
  next_step
  assert_eq final-suite-triage "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec red
  assert_status 0
  next_step
  assert_stopped
}

test_triaged_suite_is_ok_in_the_batch() {
  new_run
  drive_to final-suite
  rec red
  next_step
  assert_eq final-suite-triage "$STEP"
  rec ok
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" 'final-suite: ok'
}

test_baseline_red_has_no_triage() {
  new_run
  drive_to baseline
  rec red
  assert_status 0
  next_step
  assert_stopped
  if rows | grep -q '^baseline-triage '; then
    fail "a row names baseline-triage: $(rows)"
  fi
}

test_tests_none_passes() {
  new_run
  drive_to t1-U1
  rec ok 'TESTS: none'
  assert_status 0
  next_step
  assert_eq t1-U2 "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
}

test_fixture_paths_of_a_red_attempt_reach_the_tests_step() {
  new_run
  drive_to t1-fixtures
  mkdir -p "$WT/fixtures"
  printf 'a\n' > "$WT/fixtures/a.txt"
  printf 'b\n' > "$WT/fixtures/b.txt"
  rec red 'FILES: fixtures/a.txt, fixtures/b.txt, fixtures/gone.txt' 'TESTS: none'
  next_step
  assert_eq 2 "$(key ATTEMPT)"
  rec ok 'FILES: fixtures/b.txt' 'TESTS: none'
  drive_to t1-tests
  assert_eq 'fixtures/a.txt, fixtures/b.txt' "$(key FIXTURES)"
}

# Records needs-fixture twice for t1-tests, and checks the one extension and the stop that follows.
needs_fixture_twice() {
  new_run
  drive_to t1-tests
  rec needs-fixture 'REASON: a file with no words'
  assert_status 0
  next_step
  assert_eq t1-fixtures-extend "$STEP"
  assert_eq fixtures "$(key KIND)"
  assert_eq 'TIER PLAN_FILE REQUEST' "$(kind_keys)"
  assert_eq 'a file with no words' "$(key REQUEST)"
  printf '\n' > "$WT/fixtures/empty.txt"
  rec ok 'FILES: fixtures/empty.txt' 'TESTS: none'
  assert_status 0
  next_step
  assert_eq t1-tests "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  assert_eq 'fixtures/t1-fixtures.txt, fixtures/empty.txt' "$(key FIXTURES)"
  rec needs-fixture 'REASON: a file with no words'
  assert_status 0
  next_step
  assert_stopped
}

test_needs_fixture_extends_once_then_stops() {
  needs_fixture_twice
  assert_contains "$(key REASON)" 'a file with no words'
}

# Records a Major deviation for t1-tests, and checks the stop that follows.
major_deviation() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  next_step
  rec deviation 'DEVIATION: Major — test_empty — returns 3'
  assert_status 0
  next_step
  assert_stopped
}

test_deviation_at_major_stops() {
  major_deviation
  assert_contains "$(key REASON)" Major
  assert_contains "$(key REASON)" test_empty
}

test_removed_case_reaches_the_batch() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  next_step
  rec ok 'REMOVED: test_extra — checks empty input — raises KeyError'
  assert_status 0
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" 'test_extra — checks empty input — raises KeyError'
}

test_removed_case_of_a_red_triage_reaches_the_batch() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  next_step
  rec red 'REMOVED: test_a — checks a — raises KeyError'
  assert_status 0
  next_step
  assert_eq t1-tests-triage "$STEP"
  rec ok 'REMOVED: test_b — checks b — returns 0'
  assert_status 0
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" 'test_a — checks a — raises KeyError'
  assert_contains "$stdout" 'test_b — checks b — returns 0'
}

# Ends the review child twice without a report, and checks the retry and the stop that follows.
review_child_without_report() {
  new_run
  drive_to t1-tier-review
  prompt=$(key PROMPT)
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
  next_step
  assert_eq t1-tier-review "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  assert_eq "$prompt" "$(key PROMPT)"
  rec done
  assert_status 0
  next_step
  assert_stopped
}

test_review_child_without_report_retries_then_stops() {
  review_child_without_report
  assert_eq "$WD/logs/t1-tier-review.json" "$(key DETAIL)"
}

test_validate_with_an_open_verdict_fails() {
  new_run
  REVIEW=open
  drive_to t1-tier-validate
  advance
  assert_eq RESULT=failed "$stdout"
  next_step
  assert_eq t1-tier-validate "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
}

test_fix_with_an_in_progress_row_fails() {
  new_run
  REVIEW=in-progress
  drive_to t1-tier-fix
  advance
  assert_eq RESULT=failed "$stdout"
}

test_validate_with_a_failing_summary_fails() {
  new_run
  drive_to t1-tier-validate
  run python3 "$REPO/skills/validate-review/scripts/triage.py" summary \
    "$WD/reviews/01-t1-tier"
  assert_status 1
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
}

test_interface_without_its_file_retries_then_stops() {
  new_run
  drive_to t1-interface
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
  next_step
  assert_eq t1-interface "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec done
  assert_status 0
  next_step
  assert_stopped
  assert_eq "$WD/interfaces/t1.md" "$(key DETAIL)"
}

# Reaches the gate of t1-tier with a Major row, and checks the stop that follows.
major_gate() {
  new_run
  REVIEW_t1_tier=major-blocked
  drive_to t1-tier-fixes-commit
  advance
  next_step
  assert_stopped
}

test_gate_stops_on_a_major_row() {
  major_gate
  assert_contains "$(key REASON)" 't1-tier gate'
  assert_word "$(key REASON)" LOG-3
  assert_contains "$(key REASON)" Major
  assert_contains "$(key REASON)" blocked
  assert_eq "$WD/reviews/01-t1-tier" "$(key DETAIL)"
  assert_contains "$(key NEXT)" "In $WD/worktree"
  assert_contains "$(key NEXT)" "/code-skillset:fix-review $WD/reviews/01-t1-tier"
  assert_eq 't1-tier-gate stop' "$(rows | grep '^t1-tier-gate ')"
}

test_gate_stops_on_an_unknown_severity() {
  new_run
  REVIEW_t1_tier=unknown-severity
  drive_to t1-tier-fixes-commit
  advance
  next_step
  assert_stopped
  assert_contains "$(key REASON)" 't1-tier gate'
  assert_word "$(key REASON)" LOG-3
  assert_contains "$(key REASON)" Critical
}

test_gate_stops_on_a_queued_row() {
  new_run
  drive_to t1-tier-fixes-commit
  cp "$REPO/tests/fixtures/flow/reviews/queued/validation.md" \
    "$REPO/tests/fixtures/flow/reviews/queued/fixes.md" "$WD/reviews/01-t1-tier/"
  advance
  next_step
  assert_stopped
  assert_contains "$(key REASON)" queued
}

test_earlier_tier_gate_passes_blocked_and_unclear_below_major() {
  new_run
  REVIEW_t1_tier=below-major-unsettled
  drive_to t2-U3
  assert_row 't1-tier-gate ok'
}

test_last_tier_gate_passes_below_major() {
  new_run
  REVIEW_t2_tier=below-major
  drive_to suite
  assert_eq 't2-tier-gate ok' "$(rows | grep '^t2-tier-gate ')"
}

# Records blocked for t1-U2, and checks the stop that follows.
block_t1_u2() {
  new_run
  drive_to t1-U2
  rec blocked 'REASON: the plan leaves the tie order open'
  assert_status 0
  next_step
  assert_stopped
}

test_blocked_stops_the_run() {
  block_t1_u2
  assert_word "$(key REASON)" t1-U2
  assert_contains "$(key REASON)" 'the tie order open'
  assert_eq "$WD/plan-2026-12-09.md" "$(key DETAIL)"
  stop=$(grep '^| t1-U2 | [0-9]* | stop |' "$LOG")
  for name in CAUSE REASON DETAIL NEXT; do
    assert_contains "$stop" "$name: "
  done
}

test_stopped_run_prints_the_same_stop() {
  block_t1_u2
  sum=$(cksum < "$LOG")
  run_py next "$LOG"
  assert_status 0
  first=$stdout
  run_py next "$LOG"
  assert_status 0
  assert_eq "$first" "$stdout"
  assert_eq "$sum" "$(cksum < "$LOG")"
}

# Runs resume, which MUST print exactly RESULT=ok, then passes the probe that next gives at
# attempt 1.
resume_run() {
  run_py resume "$LOG"
  assert_status 0
  assert_eq RESULT=ok "$stdout"
  next_step
  assert_eq probe "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
  advance
}

# Runs resume, which MUST exit 1 with the 4 stop lines, and sets OUT to them.
resume_stops() {
  run_py resume "$LOG"
  assert_status 1
  OUT=$stdout
  STEP=$(key STEP)
  assert_stopped
}

# Prints the hash of entry $1, such as F1, of the plan: the first 12 hex digits of the SHA-256 of
# its heading and body lines, without trailing blank lines.
entry_hash() {
  printf '%s' "$(awk -v id="#### $1." 'index($0, id) == 1 { on = 1; print; next } on && /^#/ { exit } on' \
    "$WD/plan-2026-12-09.md")" |
    python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest()[:12])'
}

# Prints the hash of key $1 in the log's Hashes table.
hash_of() {
  awk -v key="$1" '/^## / { on = ($0 == "## Hashes"); next } on && $2 == key { gsub(/`/, "", $4); print $4 }' \
    "$LOG"
}

# Prints the files that commit $1 changes, one per line.
commit_files() {
  git -C "$WT" diff-tree --no-commit-id --name-only -r "$1"
}

test_crash_resumes_at_the_unfinished_step() {
  new_run
  drive_to t1-U2
  resume_run
  next_step
  assert_eq t1-U2 "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
  assert_eq 1 "$(rows | grep -c -x 't1-U1 ok')"
}

test_crash_keeps_the_attempt_count() {
  new_run
  drive_to t1-U1
  rec red 'TESTS: python3 -m unittest tests.u1'
  assert_status 0
  resume_run
  next_step
  assert_eq t1-U1 "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
}

# Resumes the run before each step but the first probe, and checks that next then prints the same
# step. Collects each step.
resume_and_collect() {
  local before=$OUT
  case $STEP in
    probe | done) ;;
    *)
      resume_run
      next_step
      assert_eq "$before" "$OUT" ;;
  esac
  collect_steps
}

# plan-2026-12-15.md T30
test_kill_between_any_two_commands() {
  new_run
  ON_STEP=resume_and_collect
  drive_to done
  steps=$REPO/tests/fixtures/implement-flow/steps.txt
  assert_eq "$(cat "$steps")" "$(cat "$SANDBOX/steps")"
  assert_eq "$(printf '%s\n' final-r1-review final-r1-validate final-r1-fix final-r1-tests \
    final-r1-fixes-commit final-suite final-suite-commit final-check-review final-check-validate \
    done)" "$(steps_after suite-commit "$steps")"
}

test_resume_refuses_a_missing_worktree() {
  new_run
  drive_to t1-U2
  mv "$WD/worktree" "$SANDBOX/away"
  resume_stops
  first=$stdout
  assert_contains "$(key REASON)" worktree
  run_py next "$LOG"
  assert_status 0
  assert_eq "$first" "$stdout"
  mv "$SANDBOX/away" "$WD/worktree"
  run_py resume "$LOG"
  assert_status 0
  next_step
  assert_eq probe "$STEP"
}

test_resume_check_stop_keeps_the_attempt_count() {
  new_run
  drive_to t1-U1
  rec red 'TESTS: python3 -m unittest tests.u1'
  mv "$WD/worktree" "$SANDBOX/away"
  resume_stops
  mv "$SANDBOX/away" "$WD/worktree"
  resume_run
  next_step
  assert_eq t1-U1 "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
}

test_resume_refuses_another_branch() {
  new_run
  drive_to t1-U2
  git -C "$WD/worktree" checkout -qb other
  resume_stops
  case $(key REASON) in
    *other* | *feature/wordstats*) ;;
    *) fail "REASON names neither branch: $(key REASON)" ;;
  esac
}

test_resume_refuses_a_head_that_does_not_descend() {
  new_run
  drive_to t1-fixtures
  git -C "$WD/worktree" reset -q --hard "$START"
  resume_stops
  assert_contains "$(key REASON)" HEAD
}

test_failed_probe_resumes_at_the_probe() {
  fail_probe
  run_py resume "$LOG"
  assert_status 0
  next_step
  assert_eq probe "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
}

test_failed_test_commands_resumes_there() {
  fail_test_commands
  resume_run
  next_step
  assert_eq test-commands "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
}

test_red_baseline_resumes_there() {
  red_baseline
  resume_run
  next_step
  assert_eq baseline "$STEP"
  assert_eq run-tests "$(key KIND)"
  assert_eq 'python3 -m unittest' "$(keys TESTS)"
}

test_blocked_resumes_at_attempt_1() {
  block_t1_u2
  resume_run
  next_step
  assert_eq t1-U2 "$STEP"
  assert_eq unit "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
}

test_blocked_triage_resumes_at_the_triage() {
  new_run
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  next_step
  assert_eq t1-tests-triage "$STEP"
  rec blocked 'REASON: the plan contradicts the spec'
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key DETAIL)" 'plan-2026-12-09.md'
  resume_run
  next_step
  assert_eq t1-tests-triage "$STEP"
  assert_eq triage "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
  assert_eq 'python3 -m unittest tests.t1' "$(keys TESTS)"
  rec ok
  assert_status 0
  next_step
  assert_eq t1-T3 "$STEP"
}

test_red_stop_resumes_with_the_recorded_tests() {
  unit_red_twice
  printf 'fix\n' > "$WT/user-fix.txt"
  resume_run
  next_step
  assert_eq t1-U1 "$STEP"
  assert_eq run-tests "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
  assert_eq 'python3 -m unittest tests.u1' "$(keys TESTS)"
  rec ok
  assert_status 0
  drive_to t1-implementation-commit
  advance
  assert_contains "$(commit_files "$(commit_of t1-implementation-commit)")" user-fix.txt
}

test_red_stop_red_again_stops() {
  unit_red_twice
  resume_run
  next_step
  assert_eq run-tests "$(key KIND)"
  rec red
  assert_status 0
  next_step
  assert_stopped
  assert_word "$(key REASON)" t1-U1
}

test_triage_red_stop_resumes_the_failed_step() {
  tests_red_triage_twice
  resume_run
  next_step
  assert_eq t1-tests "$STEP"
  assert_eq run-tests "$(key KIND)"
  assert_eq 'python3 -m unittest tests.t1' "$(keys TESTS)"
}

test_deviation_resumes_like_red_tests() {
  major_deviation
  resume_run
  next_step
  assert_eq t1-tests "$STEP"
  assert_eq run-tests "$(key KIND)"
  assert_eq 'python3 -m unittest tests.t1' "$(keys TESTS)"
}

test_needs_fixture_stop_resumes_at_attempt_1() {
  needs_fixture_twice
  resume_run
  next_step
  assert_eq t1-tests "$STEP"
  assert_eq tests "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
  rec needs-fixture 'REASON: another file'
  assert_status 0
  next_step
  assert_eq t1-fixtures-extend "$STEP"
  assert_eq 'another file' "$(key REQUEST)"
}

test_child_stop_resumes_the_child() {
  review_child_without_report
  resume_run
  next_step
  assert_eq t1-tier-review "$STEP"
  assert_eq child "$(key KIND)"
  assert_eq 1 "$(key ATTEMPT)"
}

test_gate_stop_resumes_at_the_gate() {
  major_gate
  resume_run
  next_step
  assert_stopped
  assert_eq 2 "$(rows | grep -c -x 't1-tier-gate stop')"
}

test_passing_gate_commits_the_user_fixes() {
  major_gate
  printf 'accepted\n' > "$SANDBOX/reason"
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set \
    "$WD/reviews/01-t1-tier" LOG-3 status=skipped reason=- < "$SANDBOX/reason"
  assert_status 0
  printf 'fix\n' > "$WT/user-fix.txt"
  resume_run
  next_step
  assert_eq t1-tier-user-commit "$STEP"
  assert_eq commit "$(key KIND)"
  assert_eq 't1-tier: fixes from the user' "$(key MESSAGE)"
  advance
  user=$(commit_of t1-tier-user-commit)
  assert_contains "$(commit_files "$user")" user-fix.txt
  drive_to t2-tier-review
  assert_same_commit "$user" "$(printf '%s\n' "$(key PROMPT)" | awk '{ print $3 }')"
}

test_changed_unit_in_a_started_stream_stops() {
  new_run
  drive_to t1-fixtures
  rewrite "$WD/plan-2026-12-09.md" sed \
    '/^- \*\*What to build\.\*\* `wordstats\/words\.py`/s/$/ It also strips digits./'
  grep -q 'It also strips digits\.$' "$WD/plan-2026-12-09.md" || fail "the edit missed U1"
  resume_stops
  assert_word "$(key REASON)" t1-U1
  assert_contains "$(key NEXT)" revert
  assert_contains "$(key NEXT)" feature/wordstats
}

# Changes the plan header of a started run, and checks the stop that resume gives.
change_header() {
  new_run
  drive_to t1-fixtures
  rewrite "$WD/plan-2026-12-09.md" sed '/^\*\*Goal\.\*\*/s/$/ Fast./'
  resume_stops
}

test_changed_header_stops() {
  change_header
  assert_contains "$(key REASON)" header
}

test_bare_spec_path_stops_as_a_header_change() {
  new_run
  drive_to t1-fixtures
  rewrite "$WD/plan-2026-12-09.md" sed '/^\*\*Spec\.\*\*/s/.*/**Spec.** spec-2026-12-08.md/'
  resume_stops
  assert_contains "$(key REASON)" header
}

test_changes_ahead_of_the_run_are_accepted() {
  new_run
  drive_to t1-fixtures
  old=$(hash_of t1-F1)
  assert_eq "$(entry_hash F1)" "$old"
  rewrite "$WD/plan-2026-12-09.md" sed '/^- \*\*Sets up\.\*\*/s/$/ It ends with a newline./'
  cat > "$SANDBOX/u4.md" <<'U4'
#### U4. A usage line

- **Depends on.** U1
- **What to build.** `python3 -m wordstats` with no argument prints `usage: python3 -m wordstats <file>` to stderr and exits 2.
- **Interfaces.** None.
U4
  rewrite "$WD/plan-2026-12-09.md" awk '
    FNR == NR { block = block $0 "\n"; next }
    seen && /^### Fixtures/ && !done { printf "%s\n", block; done = 1 }
    /^#### U3\./ { seen = 1 }
    1
  ' "$SANDBOX/u4.md"
  rewrite "$WD/plan-2026-12-09.md" sed 's/^| 2 | U3 |$/| 2 | U3, U4 |/'
  grep -q -x -F '| 2 | U3, U4 |' "$WD/plan-2026-12-09.md" || fail "the edit missed the table row"
  printf 'A late note.\n' >> "$WD/spec-2026-12-08.md"
  resume_run
  [ "$(hash_of t1-F1)" != "$old" ] || fail "the hash of t1-F1 did not change"
  assert_eq "$(entry_hash F1)" "$(hash_of t1-F1)"
  assert_eq "$(entry_hash U4)" "$(hash_of t2-U4)"
  drive_to t2-U4
  assert_eq 't2-U3 ok' "$(rows | tail -n 1)"
}

test_new_tier_after_the_suite_stops() {
  new_run
  drive_to suite
  advance
  rewrite "$WD/plan-2026-12-09.md" sed 's/^| 2 | U3 |$/| 2 | U3 |\n| 3 | U4 |/'
  cat >> "$WD/plan-2026-12-09.md" <<'TIER3'

## Tier 3: A usage line

### Units

#### U4. A usage line

- **Depends on.** U1
- **What to build.** `python3 -m wordstats` with no argument prints a usage line to stderr and exits 2.
- **Interfaces.** None.

### Fixtures

None.

### Tests

#### T6. The usage line

- **Cites.** AC-4, U4
- **Kind.** automated
- **Setup.** None.
- **Action.** Run `python3 -m wordstats` with no argument.
- **Expected.** The run exits 2 and prints a usage line to stderr.
TIER3
  resume_stops
  assert_word "$(key REASON)" t3-U4
  assert_word "$(key REASON)" t3-table
  assert_contains "$(key NEXT)" revert
}

test_fixtures_added_after_the_suite_stop() {
  new_run
  drive_to suite
  advance
  rewrite "$WD/plan-2026-12-09.md" awk '
    /^#### U3\./ { seen = 1 }
    seen && /^None\.$/ && !done {
      print "#### F2. A report file\n\n- **Sets up.** A file that holds `a b b c c c`.\n"
      print "- **Inputs.** A folder to write the file in.\n- **Returns.** The path of the file."
      done = 1
      next
    }
    1
  '
  grep -q '^#### F2\.' "$WD/plan-2026-12-09.md" || fail "the edit missed Tier 2's Fixtures"
  resume_stops
  assert_word "$(key REASON)" t2-F2
}

test_plan_change_that_fails_check_plan_stops() {
  new_run
  drive_to t1-fixtures
  rewrite "$WD/plan-2026-12-09.md" sed '/^- \*\*Returns\.\*\* The path of the file\.$/d'
  run_py resume "$LOG"
  assert_status 1
  assert_word "$stdout" F1
  assert_contains "$stdout" Returns
}

test_reverted_plan_change_resumes() {
  change_header
  cp "$REPO/tests/fixtures/implement-flow/plan-2026-12-09.md" "$WD/"
  run_py resume "$LOG"
  assert_status 0
  assert_eq RESULT=ok "$stdout"
  next_step
  assert_eq probe "$STEP"
}

test_resume_on_a_complete_run_changes_nothing() {
  new_run
  drive_to done
  snapshot > "$SANDBOX/before"
  run_py resume "$LOG"
  assert_status 0
  run_py next "$LOG"
  assert_status 0
  assert_eq STEP=done "$stdout"
  snapshot > "$SANDBOX/after"
  cmp -s "$SANDBOX/before" "$SANDBOX/after" || fail "$(diff "$SANDBOX/before" "$SANDBOX/after")"
}

# Fails when a step that collect_steps saved holds -polish.
assert_no_polish() {
  if awk '{ print $1 }' "$SANDBOX/steps" | grep -q -F -e -polish; then
    fail "$(printf 'the run gave a polish step:\n%s' "$(cat "$SANDBOX/steps")")"
  fi
}

# Prints the newest commit that a row before the first row of step $1 records.
commit_before() {
  awk -F ' *[|] *' -v step="$1" '/^## / || $2 == step { exit } $5 ~ /^[0-9a-f]+$/ { commit = $5 }
    END { print commit }' "$LOG"
}

# Prints each line of stdout that says that no review covered a commit.
uncovered_lines() {
  grep -i 'no review covered' <<< "$stdout" || true
}

test_round_2_base_is_round_1_head() {
  new_run
  REVIEW_final_r1=major-fixed
  drive_to final-r2-review
  prompt=$(key PROMPT)
  base=$(printf '%s\n' "$prompt" | awk '{ print $3 }')
  assert_eq "/code-skillset:deep-review feature/wordstats $base --work-dir $WD --spec $WD/spec-2026-12-08.md --plan $WD/plan-2026-12-09.md --label final-r2 --focus LOG+SEC+COM+DES --no-fetch" \
    "$prompt"
  assert_eq 'suite-commit empty' "$(rows | grep '^suite-commit ')"
  assert_same_commit "$(commit_of t2-tier-fixes-commit)" "$base"
}

# plan-2026-12-15.md T22
test_loop_ends_without_a_commit() {
  new_run
  REVIEW_final_r1=major-fixed
  FIX_CHANGE_final_r1=0
  ON_STEP=collect_steps
  drive_to done
  assert_no_step final-r2-review
  assert_no_step final-suite
  assert_no_step final-check-review
  assert_no_polish
  assert_eq done "$(step_after final-r1-fixes-commit)"
  assert_eq 'final-r1-fixes-commit empty' "$(rows | grep '^final-r1-fixes-commit ')"
}

# plan-2026-12-15.md T23
test_loop_ends_without_a_fixed_major_row() {
  new_run
  ON_STEP=collect_steps_and_prompts
  drive_to done
  assert_no_step final-r2-review
  assert_no_polish
  assert_eq 'final-r1-fixes-commit ok' "$(rows | grep '^final-r1-fixes-commit ')"
  assert_eq "$(printf '%s\n' final-suite final-suite-commit final-check-review final-check-validate \
    done)" "$(steps_after final-r1-fixes-commit)"
  before=$(commit_before final-r1-review)
  [ -n "$before" ] || fail "no row before final-r1-review records a commit: $(rows)"
  assert_same_commit "$before" "$(base_of final-check-review)"
  run_py batch "$LOG"
  assert_status 0
  assert_eq '' "$(uncovered_lines)"
  assert_eq None. "$(section 'Final Check Issues' | grep -v '^$')"
}

test_loop_end_ignores_later_fixes_md_changes() {
  new_run
  drive_to final-suite
  cp "$REPO/tests/fixtures/flow/reviews/major-fixed/fixes.md" \
    "$WD"/reviews/*-final-r1/fixes.md
  next_step
  assert_eq final-suite "$STEP"
}

# Runs the whole plan with a fixed Major row in each final round, collecting each step and PROMPT.
three_rounds() {
  new_run
  REVIEW_final_r1=major-fixed
  REVIEW_final_r2=major-fixed
  REVIEW_final_r3=major-fixed
  ON_STEP=collect_steps_and_prompts
  drive_to done
}

# plan-2026-12-15.md T21
test_loop_ends_after_round_3() {
  local label
  three_rounds
  assert_eq "$(printf 'final-%s-review\n' r1 r2 r3 check)" \
    "$(awk '$1 ~ /^final-.*-review$/ { print $1 }' "$SANDBOX/steps")"
  assert_eq "$(printf 'final-r%s-gate ok\n' 1 2 3)" "$(rows | grep '^final-.*-gate ')"
  assert_same_commit "$START" "$(base_of final-r1-review)"
  assert_same_commit "$(commit_of t2-tier-fixes-commit)" "$(base_of final-r2-review)"
  assert_same_commit "$(commit_of final-r1-fixes-commit)" "$(base_of final-r3-review)"
  assert_same_commit "$(commit_of final-r2-fixes-commit)" "$(base_of final-check-review)"
  assert_contains "$(prompt_of final-r3-review)" '--label final-r3 '
  assert_no_polish
  assert_eq "$(printf '%s\n' final-suite final-suite-commit final-check-review final-check-validate \
    done)" "$(steps_after final-r3-fixes-commit)"
  # plan-2026-12-29.md T17: the run-review-flow runs are in tests/test-run-review-flow.sh.
  for label in t1-tier t2-tier final-r2 final-r3 final-check; do
    assert_focus "$label-review"
  done
  assert_no_focus final-r1-review
}

test_round_3_commits_reach_the_final_check() {
  three_rounds
  assert_eq final-check-review "$(step_after final-suite-commit)"
  assert_same_commit "$(commit_of final-r2-fixes-commit)" "$(base_of final-check-review)"
  run_py batch "$LOG"
  assert_status 0
  assert_eq '' "$(uncovered_lines)"
  assert_eq None. "$(section 'Final Check Issues' | grep -v '^$')"
}

test_final_suite_commit_reaches_the_final_check() {
  new_run
  ON_STEP=collect_steps_and_prompts
  drive_to final-suite
  rec red
  assert_status 0
  next_step
  assert_eq final-suite-triage "$STEP"
  printf 'fix\n' > "$WT/late-fix.txt"
  rec ok
  assert_status 0
  drive_to done
  assert_eq 'final-suite-commit ok' "$(rows | grep '^final-suite-commit ')"
  assert_eq final-check-review "$(step_after final-suite-commit)"
  assert_same_commit "$(commit_of t2-tier-fixes-commit)" "$(base_of final-check-review)"
  run_py batch "$LOG"
  assert_status 0
  assert_eq '' "$(uncovered_lines)"
}

test_batch_holds_every_item() {
  new_run
  REVIEW_t2_tier=below-major
  drive_to t1-tests
  rec red 'TESTS: python3 -m unittest tests.t1'
  assert_status 0
  next_step
  assert_eq t1-tests-triage "$STEP"
  rec ok 'REMOVED: test_extra — checks empty input — raises KeyError'
  assert_status 0
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" feature/wordstats
  assert_contains "$stdout" "$WD/worktree"
  for sha in $(git rev-list "$START..feature/wordstats"); do
    assert_word "$stdout" "$(git rev-parse --short "$sha")"
  done
  status_md=reviews/02-t2-tier/status.md
  assert_contains "$stdout" "$status_md"
  under=$(awk -v link="$status_md" 'index($0, link) { on = 1; next } on && /^(#|\[)/ { exit } on' \
    <<< "$stdout")
  assert_contains "$under" 'DES-1 | Suggestion |'
  assert_contains "$under" 'STY-1 | Style |'
  if grep -q -F '| Major |' <<< "$stdout"; then
    fail "the batch holds a Major row: $stdout"
  fi
  assert_contains "$stdout" 'test_extra — checks empty input — raises KeyError'
  assert_word "$stdout" T5
  t5=$(awk '/T5\./ { on = 1 } on && /^### / { exit } on' <<< "$stdout")
  assert_contains "$t5" 'Setup.** None.'
  assert_contains "$t5" \
    'A person reads the `wordstats` section of `README.md` and runs the command it shows.'
  assert_contains "$t5" 'The output matches the output that the section shows.'
  agents=$(grep -F 'agent-tests/T3.md' <<< "$stdout") || fail "no line links agent-tests/T3.md"
  assert_word "$agents" 1
  assert_eq None. "$(section 'Final Check Issues' | grep -v '^$')"
  assert_contains "$stdout" 'final-suite: ok'
  assert_contains "$stdout" 'Nothing was pushed or merged.'
}

# Prints one "KEY: x" line per key of the Return Format block of the brief $1.
brief_lines() {
  awk '/^## Return Format/ { on = 1 } on && /^```text/ { block = 1; next } block && /^```/ { exit }
    block' "$REPO/skills/implement-flow/$1.md" | sed -n 's/^\([A-Z][A-Z_]*\):.*/\1: x/p'
}

# Records each result after $1 for the current step, with the lines of the brief $1, and restores
# the log after each. Fails unless record takes the lines.
record_brief() {
  local brief=$1 result
  shift
  brief_lines "$brief" > "$SANDBOX/.brief"
  [ -s "$SANDBOX/.brief" ] || fail "$brief.md has no keys in its Return Format block"
  save_log
  for result in "$@"; do
    run_py record "$LOG" "$STEP" "$result" < "$SANDBOX/.brief"
    assert_status 0
    case $stdout in
      *'the details lack'*) fail "record refuses $brief.md's lines for $result: $stdout" ;;
    esac
    cp "$SANDBOX/saved-log" "$LOG"
  done
}

# plan-2026-12-15.md T14: each brief returns every key that record requires of the kind it serves.
test_brief_return_formats_hold_the_keys_of_results() {
  new_run
  drive_to t1-U1
  record_brief IMPLEMENTER ok red blocked
  drive_to t1-fixtures
  record_brief FIXTURES ok red blocked
  drive_to t1-interface
  record_brief INTERFACE done
  drive_to t1-tests
  record_brief TESTER ok red needs-fixture blocked
  cp "$LOG" "$SANDBOX/before-red"
  rec red 'TESTS: python3 -m unittest tests.t1'
  assert_status 0
  next_step
  assert_eq t1-tests-triage "$STEP"
  record_brief TRIAGE ok red deviation blocked
  cp "$SANDBOX/before-red" "$LOG"
  drive_to t1-T3
  record_brief AGENT-TEST ok mismatch
}

# plan-2026-12-15.md T13
test_probe_runs_through_the_links_and_leaves_no_bytecode() {
  new_run
  mkdir -p "$SANDBOX/bin"
  ln -s "$REPO/tests/fixtures/flow/fake-claude" "$SANDBOX/bin/claude"
  PATH=$SANDBOX/bin:$PATH
  local skills
  skills=$(printf 'SKILL: code-skillset:%s\n' deep-review validate-review fix-review)
  run bash "$REPO/skills/implement-flow/scripts/probe.sh" "$WT" "$WD" "$WD/logs/probe.jsonl"
  assert_status 0
  assert_eq "$skills" "$stdout"
  cp -RL "$REPO/skills/implement-flow/scripts" "$SANDBOX/copy"
  rm -rf "$SANDBOX/copy/__pycache__"
  run env -u PYTHONDONTWRITEBYTECODE bash "$SANDBOX/copy/probe.sh" "$WT" "$WD" \
    "$WD/logs/probe.jsonl"
  assert_status 0
  assert_eq "$skills" "$stdout"
  assert_missing "$SANDBOX/copy/__pycache__"
}

# ast.parse cannot enforce Python 3.11 f-string rules on a newer host Python. Python 3.12 allows a
# replacement field of a single-quoted f-string to reuse the quote, hold a comment, or hold a
# backslash. Python 3.11 rejects all three. Python before 3.12 has no f-string tokens and passes.
FSTRING_SCAN='
import sys, tokenize
if not hasattr(tokenize, "FSTRING_START"):
    sys.exit(0)
bad = []
stack = []
with open(sys.argv[1], "rb") as f:
    for tok in tokenize.tokenize(f.readline):
        inside = bool(stack) and stack[-1][1] > 0
        if tok.type == tokenize.FSTRING_START:
            quote = tok.string.lstrip("fFrRbBuU")
            if inside and stack[-1][0] == quote:
                bad.append((tok.start[0], "reused quote"))
            stack.append([quote if len(quote) == 1 else None, 0])
        elif tok.type == tokenize.FSTRING_END:
            stack.pop()
        elif tok.type == tokenize.OP and stack and tok.string == "{":
            stack[-1][1] += 1
        elif tok.type == tokenize.OP and stack and tok.string == "}" and stack[-1][1] > 0:
            stack[-1][1] -= 1
        elif inside and tok.type == tokenize.COMMENT:
            bad.append((tok.start[0], "comment"))
        elif inside and tok.type == tokenize.STRING:
            if "\\" in tok.string:
                bad.append((tok.start[0], "backslash"))
            if tok.string.lstrip("rRbBuU")[0] == stack[-1][0]:
                bad.append((tok.start[0], "reused quote"))
for line, why in bad:
    print("%s:%d: f-string field with %s" % (sys.argv[1], line, why))
sys.exit(1 if bad else 0)
'

# plan-2026-12-15.md T16
test_run_script_and_shared_module_parse_as_python_3_8_and_refuse_3_10() {
  new_run
  local file
  run python3 -c '
import ast, sys
for name in sys.argv[1:]:
    ast.parse(open(name).read(), feature_version=(3, 8))
' "$RUN_PY" "$REPO/shared-scripts/flow.py"
  assert_status 0
  for file in "$RUN_PY" "$REPO/shared-scripts/flow.py"; do
    run python3 -c "$FSTRING_SCAN" "$file"
    assert_status 0
  done
  old_python
  PYTHONPATH="$SANDBOX/py310" run_py next "$LOG"
  assert_status 2
  assert_contains "$stderr" 3.11
}

# plan-2026-12-15.md T17
test_stop_names_implement_flow() {
  new_run
  drive_to probe
  rec failed 'REASON: no skill'
  assert_status 0
  next_step
  assert_eq stopped "$STEP"
  case $(key NEXT) in
    *"Then run /implement-flow $WD/plan-2026-12-09.md.") ;;
    *) fail "NEXT does not end with the /implement-flow command: $(key NEXT)" ;;
  esac
}

# The run has two tier checkpoints, so the first final round's review directory is the third.
R1_DIR=reviews/03-final-r1

# Sets the variants of a run whose round 1 fixes a Major and leaves a confirmed Suggestion without a
# row, and whose round 2 fixes nothing and leaves the same.
polish_variants() {
  REVIEW_final_r1=round-major
  REVIEW_final_r2=round-suggestion
}

# Prints the steps after suite-commit of a run with the variants of polish_variants.
polish_steps() {
  printf '%s\n' final-r1-review final-r1-validate final-r1-fix final-r1-tests \
    final-r1-fixes-commit final-r2-review final-r2-validate final-r2-fix final-r2-fixes-commit \
    final-r1-polish final-r1-polish-tests final-r1-polish-commit final-r2-polish \
    final-r2-polish-tests final-r2-polish-commit final-suite final-suite-commit final-check-review \
    final-check-validate done
}

# Fails unless rows holds the line $1.
assert_row() {
  rows | grep -q -x -F -e "$1" || fail "$(printf 'the rows lack %s:\n%s' "$1" "$(rows)")"
}

# plan-2026-12-15.md T18
test_final_loop_follows_the_step_order() {
  new_run
  polish_variants
  ON_STEP=collect_steps
  drive_to done
  assert_eq "$(polish_steps)" "$(steps_after suite-commit)"
  for gate in final-r1-gate final-r2-gate final-r1-polish-gate final-r2-polish-gate; do
    assert_row "$gate ok"
  done
  assert_eq "$(printf '%s\n' 'final-r1: review fixes' 'final-r2: review fixes' \
    'final-r1: polish fixes' 'final-r2: polish fixes')" \
    "$(git log -4 --reverse --format=%s feature/wordstats)"
}

# plan-2026-12-15.md T19
test_loop_prompts_carry_the_floors() {
  new_run
  polish_variants
  ON_STEP=collect_prompts
  drive_to done
  assert_probe_covers_prompts "$(cut -d ' ' -f 2- "$SANDBOX/prompts")"
  r1=$WD/$R1_DIR
  assert_eq "/code-skillset:fix-review --auto --min-sev Major $r1" "$(prompt_of final-r1-fix)"
  assert_eq "/code-skillset:fix-review --auto --leave-choices $r1" "$(prompt_of final-r1-polish)"
  for label in final-r1 final-r2; do
    prompt=$(prompt_of "$label-review")
    assert_contains "$prompt" "--label $label "
    case $prompt in
      *--min-sev*) fail "the $label-review prompt holds --min-sev: $prompt" ;;
    esac
  done
  h=$(base_of final-check-review)
  assert_eq "/code-skillset:deep-review feature/wordstats $h --work-dir $WD --spec $WD/spec-2026-12-08.md --plan $WD/plan-2026-12-09.md --label final-check --min-sev Major --focus LOG+SEC+COM+DES --no-fetch" \
    "$(prompt_of final-check-review)"
  assert_same_commit "$(commit_of final-r1-fixes-commit)" "$h"
  # added: extends plan-2026-12-15.md T19, with round 2's fix and polish prompts.
  r2=$WD/reviews/04-final-r2
  assert_eq "/code-skillset:fix-review --auto --min-sev Major $r2" "$(prompt_of final-r2-fix)"
  assert_eq "/code-skillset:fix-review --auto --leave-choices $r2" "$(prompt_of final-r2-polish)"
}

# plan-2026-12-15.md T20
test_each_tier_has_one_checkpoint_that_keeps_its_prompts() {
  new_run
  ON_STEP=collect_steps_and_prompts
  drive_to done
  assert_eq "$(printf '%s\n' t1-tier-review t2-tier-review)" \
    "$(awk '$1 == "suite" { exit } $1 ~ /-review$/ { print $1 }' "$SANDBOX/steps")"
  assert_same_commit "$START" "$(base_of t1-tier-review)"
  assert_same_commit "$(commit_of t1-tier-fixes-commit)" "$(base_of t2-tier-review)"
  assert_eq "/code-skillset:fix-review --auto $WD/reviews/01-t1-tier" "$(prompt_of t1-tier-fix)"
  assert_eq "/code-skillset:fix-review --auto $WD/reviews/02-t2-tier" "$(prompt_of t2-tier-fix)"
  assert_eq '' "$(awk '$1 ~ /^t/ && $1 ~ /-polish|-check/ { print $1 }' "$SANDBOX/steps")"
}

# plan-2026-12-15.md T24
test_polish_commit_alone_starts_the_final_suite_and_the_check() {
  new_run
  REVIEW_final_r1=round-suggestion
  FIX_CHANGE_final_r1=0
  ON_STEP=collect_steps_and_prompts
  drive_to done
  assert_row 'final-r1-fixes-commit empty'
  assert_row 'final-r1-polish-commit ok'
  assert_eq "$(printf '%s\n' final-r1-polish final-r1-polish-tests final-r1-polish-commit \
    final-suite final-suite-commit final-check-review final-check-validate done)" \
    "$(steps_after final-r1-fixes-commit)"
  before=$(commit_before final-r1-review)
  [ -n "$before" ] || fail "no row before final-r1-review records a commit: $(rows)"
  assert_same_commit "$before" "$(base_of final-check-review)"
}

test_choice_left_by_the_polish_pass_reaches_the_batch() {
  new_run
  REVIEW_final_r1=round-choice
  drive_to done
  assert_row 'final-r1-polish-gate ok'
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" "[$R1_DIR/status.md]($R1_DIR/status.md)

- DES-2 | Suggestion | awaiting-decision | Counts kept in a list"
}

# Drives a run whose round 1 leaves a confirmed Suggestion without a row to final-r1-polish-commit.
# Queues that row, commits the step, and runs next.
queued_polish_gate() {
  new_run
  REVIEW_final_r1=round-suggestion
  drive_to final-r1-polish-commit
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$WD/$R1_DIR" DES-1 \
    status=queued
  assert_status 0
  advance
  next_step
}

# plan-2026-12-15.md T25
test_polish_gate_stops_on_a_queued_row() {
  queued_polish_gate
  assert_stopped
  case $(key REASON) in
    'final-r1-polish gate:'*) ;;
    *) fail "REASON does not start with 'final-r1-polish gate:': $(key REASON)" ;;
  esac
  assert_contains "$(key REASON)" queued
  assert_row 'final-r1-polish-gate stop'
}

# plan-2026-12-15.md T26
test_polish_gate_stop_resumes_with_the_user_fixes() {
  queued_polish_gate
  assert_stopped
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$WD/$R1_DIR" DES-1 \
    status=skipped 'reason=the user accepts the helpers'
  assert_status 0
  printf 'fix\n' > "$WT/user-fix.txt"
  resume_run
  next_step
  assert_eq final-r1-polish-user-commit "$STEP"
  assert_eq commit "$(key KIND)"
  assert_eq 'final-r1: fixes from the user' "$(key MESSAGE)"
  advance
  assert_contains "$(commit_files "$(commit_of final-r1-polish-user-commit)")" user-fix.txt
  next_step
  assert_eq final-suite "$STEP"
}

# Fails unless OUT is the stop of the final-r1 gate on the Major row LOG-3.
assert_final_r1_gate_stop() {
  assert_stopped
  assert_contains "$(key REASON)" 'final-r1 gate'
  assert_word "$(key REASON)" LOG-3
  assert_contains "$(key REASON)" Major
  assert_eq "$WD/$R1_DIR" "$(key DETAIL)"
  assert_contains "$(key NEXT)" "In $WT, run /code-skillset:fix-review $WD/$R1_DIR"
}

# plan-2026-12-15.md T27
test_final_round_gate_stops_on_a_major_row_and_again_on_a_resume() {
  new_run
  REVIEW_final_r1=major-blocked
  drive_to final-r1-fixes-commit
  advance
  next_step
  assert_final_r1_gate_stop
  resume_run
  next_step
  assert_final_r1_gate_stop
  assert_eq 2 "$(rows | grep -c -x 'final-r1-gate stop')"
}

# plan-2026-12-15.md T28
test_red_polish_tests_go_to_two_triages_then_stop() {
  new_run
  REVIEW_final_r1=round-suggestion
  drive_to final-r1-polish-tests
  rec red
  assert_status 0
  for attempt in 1 2; do
    next_step
    assert_eq final-r1-polish-tests-triage "$STEP"
    assert_eq "$attempt" "$(key ATTEMPT)"
    assert_eq final-r1-polish-tests "$(key FOR)"
    assert_eq 'python3 -m unittest tests.test_des' "$(keys TESTS)"
    rec red
    assert_status 0
  done
  next_step
  assert_stopped
  assert_contains "$(key REASON)" final-r1-polish-tests
  assert_contains "$(key REASON)" 'red after 2 triages'
  assert_eq 'python3 -m unittest tests.test_des' "$(key DETAIL)"
}

# plan-2026-12-15.md T29
test_final_check_major_issue_reaches_the_batch_and_stops_nothing() {
  new_run
  REVIEW_final_check=check-major
  drive_to done
  assert_eq '' "$(rows | awk '$2 == "stop"')"
  run_py batch "$LOG"
  assert_status 0
  issues=$(section 'Final Check Issues')
  assert_contains "$issues" reviews/04-final-check/status.md
  awk 'index($0, "- SEC-1 | Major | confirmed |") == 1 { found = 1 } END { exit !found }' <<< "$issues" ||
    fail "$(printf 'no line starts with - SEC-1 | Major | confirmed |:\n%s' "$issues")"
  assert_contains "$issues" '- SEC-1 | Major | confirmed | grep pattern `a\\|b` is GNU-only'
  assert_contains "$issues" "Run /code-skillset:fix-review $WD/reviews/04-final-check in $WT."
  assert_eq '' "$(uncovered_lines)"
}

# FOCUS in shared-scripts/flow.py keeps style out of the final check, so the test adds the unchecked
# issue to validation.md by hand.
test_final_check_unclear_and_unchecked_major_issues_reach_the_batch() {
  new_run
  REVIEW_final_check=check-unclear
  drive_to final-check-validate
  advance
  rewrite "$WD/reviews/04-final-check/validation.md" awk '
    { print }
    /^[|] SEC-1 / { print "| STY-1 | Misleading name | Major | unchecked | — | — | — | — |" }
  '
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$(section 'Final Check Issues')" '- SEC-1 | Major | unclear | grep pattern `a\\|b` is GNU-only'
  assert_contains "$(section 'Final Check Issues')" '- STY-1 | Major | unchecked | Misleading name'
}

# plan-2026-12-15.md T31
test_rerun_inside_the_polish_pass_repeats_and_skips_no_step() {
  new_run
  polish_variants
  ON_STEP=resume_and_collect
  drive_to done
  assert_eq "$(polish_steps)" "$(steps_after suite-commit)"
}

# plan-2026-12-15.md T58: the run-review-flow half is in tests/test-run-review-flow.sh.
test_shared_step_kinds_print_the_keys_of_the_fixture() {
  new_run
  ON_STEP=collect_kind_keys
  drive_to t1-tier-tests
  rec red
  assert_status 0
  next_step
  assert_eq t1-tier-tests-triage "$STEP"
  collect_kind_keys
  assert_kind_keys
}

# Drives a run whose t1-tier review is the undecided variant to its stop at the gate of t1-tier.
undecided_tier_stop() {
  REVIEW_t1_tier=undecided
  drive_to t1-tier-fixes-commit
  advance
  next_step
  assert_stopped
}

# Skips DES-1 of the t1-tier review, as a user who decides it does.
decide_tier_1() {
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$WD/reviews/01-t1-tier" DES-1 \
    status=skipped 'reason=the user accepts the helpers'
  assert_status 0
}

# plan-2026-12-29.md T18
test_undecided_issue_stops_every_tier_but_the_last() {
  local below
  new_run
  REVIEW_t2_tier=undecided
  undecided_tier_stop
  assert_contains "$(key REASON)" 't1-tier gate'
  assert_contains "$(key REASON)" 'DES-1 (Suggestion, awaiting-decision)'
  resume_run
  next_step
  assert_stopped
  assert_contains "$(key REASON)" 'DES-1 (Suggestion, awaiting-decision)'
  assert_eq 2 "$(rows | grep -c -x 't1-tier-gate stop')"
  decide_tier_1
  resume_run
  drive_to t2-U3
  assert_row 't1-tier-gate ok'
  drive_to done
  assert_eq 't2-tier-gate ok' "$(rows | grep '^t2-tier-gate ')"
  run_py batch "$LOG"
  assert_status 0
  below=$(section 'Review Rows Below Major')
  assert_contains "$below" reviews/02-t2-tier/status.md
  assert_contains "$below" '- DES-1 | Suggestion | awaiting-decision | Two ranking helpers'
  assert_eq DES-1 "$(issue_ids <<< "$below")"
}

# plan-2026-12-29.md T19: the run-review-flow half is in tests/test-run-review-flow.sh.
test_undecided_issue_below_major_does_not_stop_the_loop() {
  new_run
  REVIEW_final_r1=undecided
  drive_to done
  assert_eq '' "$(rows | awk '$2 == "stop"')"
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$(section 'Review Rows Below Major')" \
    '- DES-1 | Suggestion | awaiting-decision | Two ranking helpers'
}

# Removes the repository of new_run, then calls new_run.
fresh_run() {
  cd "$SANDBOX"
  rm -rf "$SANDBOX/proj"
  new_run
}

# plan-2026-12-29.md T20: the run-review-flow half is in tests/test-run-review-flow.sh.
test_unchecked_issue_alone_starts_a_polish_step() {
  new_run
  REVIEW_final_r1=unchecked
  drive_to final-r1-polish
  assert_contains "$(gate_row final-r1)" 'READY: 1'
  advance
  assert_eq 'final-r1-polish ok' "$(rows | grep '^final-r1-polish ')"

  fresh_run
  REVIEW_final_r1=unchecked-left
  drive_to final-r1-polish
  assert_contains "$(gate_row final-r1)" 'READY: 1'
  assert_child_fails_twice
}

# plan-2026-12-29.md T21: the run-review-flow half is in tests/test-run-review-flow.sh.
test_declined_major_issue_stops_nothing_and_reaches_the_batch() {
  new_run
  REVIEW_final_r1=declined-major
  drive_to done
  assert_eq '' "$(rows | awk '$2 == "stop"')"
  run_py batch "$LOG"
  assert_status 0
  assert_declined "$R1_DIR/status.md"
}

# plan-2026-12-29.md T24: the run-review-flow runs are in tests/test-run-review-flow.sh.
test_design_issues_come_first_below_major() {
  new_run
  REVIEW_t2_tier=below-major-order
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq 'DES-1 LOG-1' "$(section 'Review Rows Below Major' | issue_ids)"
}

# plan-2026-12-29.md T25: the run-review-flow half is in tests/test-run-review-flow.sh.
test_kill_between_any_two_commands_with_a_tier_stop_and_an_unchecked_issue() {
  new_run
  REVIEW_final_r1=unchecked
  ON_STEP=collect_steps
  undecided_tier_stop
  decide_tier_1
  resume_run
  drive_to done
  mv "$SANDBOX/steps" "$SANDBOX/plain-steps"
  grep -q '^final-r1-polish ' "$SANDBOX/plain-steps" || fail "the run has no polish step: $(rows)"

  fresh_run
  ON_STEP=resume_and_collect
  undecided_tier_stop
  decide_tier_1
  resume_run
  drive_to done
  assert_eq "$(cat "$SANDBOX/plain-steps")" "$(cat "$SANDBOX/steps")"
  assert_no_repeated_step
}

test_init_from_a_deleted_folder_names_that_cause() {
  new_repo
  mkdir "$SANDBOX/removed"
  cd "$SANDBOX/removed"
  rmdir "$SANDBOX/removed"
  run_py init plan-2026-12-09.md feature/wordstats
  cd "$PROJ"
  [ "$status" -ne 0 ] || fail "init passed: $stdout"
  assert_contains "$stderr" 'No such file or directory'
  assert_lacks "$stdout$stderr" '/plan-2026-12-09.md'
}

test_init_leaves_an_unreadable_exclude_file_unchanged() {
  new_repo docs/plans
  printf '*.tmp' > .git/info/exclude
  chmod a-r .git/info/exclude
  run_py init docs/plans/plan-2026-12-09.md feature/wordstats
  chmod u+r .git/info/exclude
  [ "$status" -ne 0 ] || fail "init passed: $stdout"
  assert_file_is .git/info/exclude '*.tmp'
}
