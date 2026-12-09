# Tests for run.py of the implement skill.

# Keeps __pycache__ out of skills/, which the build copies to the dist branch.
export PYTHONDONTWRITEBYTECODE=1

# The only place that names the script, so that a port of the script changes only this helper.
run_py() {
  run python3 "$REPO/skills/implement/scripts/run.py" "$@"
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
  cp "$REPO/tests/fixtures/implement/plan-2026-12-09.md" \
    "$REPO/tests/fixtures/check-plan/spec-2026-12-08.md" "$dir/"
  WD=$PROJ/$dir
  WT=$WD/worktree
  LOG=$WD/run-2026-12-09.md
  START=$(git rev-parse main)
}

new_run() {
  new_repo "$@"
  run_py init "${1:-scratch/wordstats}/plan-2026-12-09.md" feature/wordstats
  assert_status 0
}

# Sets OUT to the output of next, and STEP to its step.
next_step() {
  run_py next "$LOG"
  assert_status 0
  OUT=$stdout
  STEP=$(key STEP)
}

# Prints the value of the first $1= line of OUT.
key() {
  printf '%s\n' "$OUT" |
    awk -v k="$1=" 'index($0, k) == 1 && !done { print substr($0, length(k) + 1); done = 1 }'
}

# Pipes each argument after the result, as one line, into record for the current step.
rec() {
  local result=$1
  shift
  printf '%s\n' "$@" > "$SANDBOX/.stdin"
  run_py record "$LOG" "$STEP" "$result" < "$SANDBOX/.stdin"
}

# Does what a passing coordinator does for the current step.
advance() {
  case $(key KIND) in
    probe)
      rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review' \
        'SKILL: code-skillset:fix-review' ;;
    find-tests) rec ok 'SUITE: python3 -m unittest' 'SUBSET: python3 -m unittest <module>' ;;
    run-tests) rec ok ;;
    *) fail "advance has no action for KIND=$(key KIND)" ;;
  esac
  assert_status 0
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

# Fails when $1 exists in the repository as a branch.
assert_no_branch() {
  if git -C "$PROJ" show-ref --verify --quiet "refs/heads/$1"; then
    fail "the branch $1 exists"
  fi
}

# A python3 run with PYTHONPATH="$SANDBOX/py310" then sees Python 3.10.0.
old_python() {
  mkdir -p "$SANDBOX/py310"
  printf 'import sys\nsys.version_info = (3, 10, 0)\n' > "$SANDBOX/py310/sitecustomize.py"
}

# Runs the command given after $1 with $1 as its last argument, and writes its output back to $1.
rewrite() {
  local file=$1
  shift
  "$@" "$file" > "$file.tmp" && mv "$file.tmp" "$file"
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
  listed=$(git status --porcelain --untracked-files=all)
  case $listed in *worktree*) fail "git status lists the worktree: $listed" ;; esac
  assert_eq '# Run: Word stats' "$(sed -n 1p "$LOG")"
  log=$(cat "$LOG")
  assert_contains "$log" '[plan-2026-12-09.md](plan-2026-12-09.md)'
  assert_contains "$log" '[spec-2026-12-08.md](spec-2026-12-08.md)'
  assert_contains "$log" \
    "- **Branch:** \`feature/wordstats\` in \`worktree/\`, from \`main\` at \`$(git rev-parse --short main)\`"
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
  rewrite "$WD/plan-2026-12-09.md" sed 's/^\*\*Start branch:\*\* .*/**Start branch:** `nope`/'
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

test_first_next_gives_the_probe() {
  new_run
  run_py next "$LOG"
  assert_status 0
  assert_eq "$(printf '%s\n' STEP=probe KIND=probe ATTEMPT=1 "WORK_DIR=$WD" "WORKTREE=$WD/worktree" \
    "SPEC=$WD/spec-2026-12-08.md" SUBSET=)" "$stdout"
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

test_failed_probe_stops_the_run() {
  new_run
  next_step
  rec failed 'REASON: the child lacks fix-review'
  assert_status 0
  run_py next "$LOG"
  assert_status 0
  first=$stdout
  OUT=$stdout
  assert_eq 4 "$(grep -c '' <<< "$OUT")"
  assert_eq STEP=stopped "$(sed -n 1p <<< "$OUT")"
  assert_contains "$(key REASON)" probe
  assert_contains "$(key REASON)" fix-review
  assert_eq "$WD/logs/probe.jsonl" "$(key DETAIL)"
  case $(key NEXT) in
    *"Then run /implement $WD/plan-2026-12-09.md.") ;;
    *) fail "NEXT does not end with the plan: $(key NEXT)" ;;
  esac
  assert_eq '- **Status:** stopped at `probe`' "$(grep '^- \*\*Status:\*\*' "$LOG")"
  save_log
  run_py next "$LOG"
  assert_status 0
  assert_eq "$first" "$stdout"
  assert_log_unchanged
}

test_failed_test_commands_stops_the_run() {
  new_run
  next_step
  advance
  next_step
  rec failed 'REASON: no test command found'
  assert_status 0
  next_step
  assert_eq stopped "$STEP"
  assert_contains "$(key REASON)" test-commands
  assert_contains "$(key NEXT)" 'project guidance'
}

test_red_baseline_stops_the_run() {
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
  assert_contains "$(key REASON)" baseline
  assert_contains "$(key REASON)" tests.test_x
  assert_contains "$(key NEXT)" "$WD/worktree"
  assert_eq "$(printf '%s\n' 'probe ok' 'test-commands ok' 'baseline red' 'baseline stop')" \
    "$(rows)"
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
  assert_contains "$stderr" run.py
  assert_eq '' "$stdout"
  run_py next
  assert_status 2
  assert_contains "$stderr" run.py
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
