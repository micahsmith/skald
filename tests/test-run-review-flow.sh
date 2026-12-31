# Tests for run.py of the run-review-flow skill.

. "$REPO/tests/plan-helpers.sh"
. "$REPO/tests/flow-helpers.sh"

# The only place that names the script, so that a port of the script changes only this variable.
RUN_PY=$REPO/skills/run-review-flow/scripts/run.py

run_py() {
  run python3 "$RUN_PY" "$@"
}

# Builds $SANDBOX/proj, a repository on main with one commit, and changes into it. Its .gitignore
# lists scratch/, and the folder scratch/feature-x exists. Branch feature/x adds x1.txt and x2.txt
# in two commits. The bare repository $SANDBOX/remote.git is origin, holds both branches, and is
# fetched. Sets PROJ, W (the path of scratch/feature-x), MAIN, and TARGET (the full hash of
# feature/x).
new_repo() {
  PROJ=$SANDBOX/proj
  W=$PROJ/scratch/feature-x
  mkdir -p "$W"
  cd "$PROJ"
  git init -q
  printf '# proj\n' > README.md
  printf 'scratch/\n' > .gitignore
  git add README.md .gitignore
  git commit -q -m 'Add the README'
  git checkout -q -b feature/x
  local name
  for name in x1 x2; do
    printf '%s\n' "$name" > "$name.txt"
    git add "$name.txt"
    git commit -q -m "Add $name.txt"
  done
  git checkout -q main
  git init -q --bare "$SANDBOX/remote.git"
  git remote add origin "$SANDBOX/remote.git"
  git push -q origin main feature/x
  git fetch -q origin
  MAIN=$(git rev-parse main)
  TARGET=$(git rev-parse feature/x)
}

# Runs start with the arguments in PROJ, whatever its exit code, and sets OUT to its output.
try_start() {
  local here=$PWD
  cd "$PROJ"
  run_py start "$@"
  cd "$here"
  OUT=$stdout
}

# Runs start with the arguments in PROJ, and fails unless it exits 0. Sets OUT to its output, LOG,
# MODE, TREE, and RESUMED to the values of its keys, RUN to the folder of LOG, and REVIEWS to the
# folder of RUN.
start_run() {
  try_start "$@"
  assert_status 0
  LOG=$(key RUN_LOG)
  MODE=$(key MODE)
  TREE=$(key TREE)
  RESUMED=$(key RESUMED)
  RUN=$(dirname "$LOG")
  REVIEWS=$(dirname "$RUN")
}

# Prints the header line of the run log whose label is $1.
header() {
  grep "^- \*\*$1:\*\*" "$LOG"
}

worktree_count() {
  git -C "$PROJ" worktree list | grep -c ''
}

# Pushes a new commit on branch $1 of origin from a second clone, and sets R to its hash.
push_from_clone() {
  local clone=$SANDBOX/other
  git clone -q "$SANDBOX/remote.git" "$clone"
  git -C "$clone" checkout -q "$1"
  printf 'r\n' > "$clone/r.txt"
  git -C "$clone" add r.txt
  git -C "$clone" commit -q -m 'Add r.txt'
  git -C "$clone" push -q origin "$1"
  R=$(git -C "$clone" rev-parse HEAD)
}

assert_ends_with() {
  case $1 in
    *"$2") ;;
    *) fail "$(printf 'expected text ending with: %s\nactual:\n%s' "$2" "$1")" ;;
  esac
}

# Fails unless a line of the text $1 starts with $2.
assert_line_starts() {
  printf '%s\n' "$1" | awk -v start="$2" 'index($0, start) == 1 { found = 1 } END { exit !found }' ||
    fail "$(printf 'expected a line starting with: %s\nactual:\n%s' "$2" "$1")"
}

assert_one_error() {
  assert_eq 1 "$(grep -c '^ERROR:' <<< "$stderr")"
}

# Prints the refs, the worktrees, and a listing of REVIEWS.
state() {
  git -C "$PROJ" for-each-ref
  git -C "$PROJ" worktree list --porcelain
  (cd "$REVIEWS" && find . | LC_ALL=C sort)
}

# plan-2026-12-15.md T33
test_new_run_with_a_work_dir() {
  new_repo
  start_run feature/x --work-dir "$W"
  assert_eq "$W/reviews/run-01-feature-x/run.md" "$LOG"
  assert_eq review "$MODE"
  assert_eq "$W/reviews/run-01-feature-x/worktree" "$TREE"
  assert_eq no "$RESUMED"
  assert_eq '# Review Run: feature/x' "$(sed -n 1p "$LOG")"
  assert_contains "$(header Target)" "\`feature/x\` at \`$TARGET\`"
  assert_contains "$(header Base)" "\`main\`, merge-base \`$MAIN\`"
  assert_contains "$(header Mode)" 'Mode:** review'
  assert_contains "$(header Tree)" "\`worktree/\`, detached at \`$TARGET\`"
  assert_contains "$(header Folder)" "\`--work-dir $W\`"
  assert_contains "$(header Status)" 'Status:** running'
}

# plan-2026-12-15.md T34
test_new_run_with_folder() {
  new_repo
  start_run feature/x --folder "$PROJ/scratch"
  assert_eq "$PROJ/scratch/reviews/run-01-feature-x" "$RUN"
  assert_contains "$(header Folder)" "\`--base $PROJ/scratch\`"
  mkdir -p "$SANDBOX/out/reviews"
  start_run feature/x --folder "$SANDBOX/out/reviews"
  assert_eq "$SANDBOX/out/reviews/run-01-feature-x" "$RUN"
  assert_contains "$(header Folder)" "\`--base $SANDBOX/out/reviews\`"
}

# plan-2026-12-15.md T35
test_target_labels_and_the_number_after_a_complete_run() {
  new_repo
  git branch Feature/X_2 "$TARGET"
  start_run Feature/X_2 --work-dir "$PROJ/scratch/a"
  assert_eq "$PROJ/scratch/a/reviews/run-01-feature-x-2" "$RUN"
  start_run "$TARGET" --work-dir "$PROJ/scratch/b"
  assert_eq "$PROJ/scratch/b/reviews/run-01-sha-$(git -C "$PROJ" rev-parse --short "$TARGET")" "$RUN"
  start_run feature/x --work-dir "$W"
  drive_to done
  start_run feature/x --work-dir "$W"
  assert_eq no "$RESUMED"
  start_run Feature/X_2 --work-dir "$W"
  assert_eq "$(printf '%s\n' run-01-feature-x run-02-feature-x run-03-feature-x-2)" \
    "$(ls "$W/reviews" | grep '^run-')"
}

test_the_number_ignores_files_named_like_run_folders() {
  new_repo
  mkdir -p "$W/reviews"
  : > "$W/reviews/run-2026-12-09.md"
  start_run feature/x --work-dir "$W"
  assert_eq "$W/reviews/run-01-feature-x" "$RUN"
}

test_a_branch_that_shares_its_name_with_a_tag_keeps_its_name() {
  new_repo
  git branch v1 "$TARGET"
  git tag v1 "$TARGET"
  git checkout -q v1
  start_run --work-dir "$W"
  assert_eq "$W/reviews/run-01-v1" "$RUN"
}

# plan-2026-12-15.md T36
test_review_only_mode_uses_a_detached_worktree_and_three_steps() {
  new_repo
  git checkout -q feature/x
  start_run feature/x --work-dir "$W"
  assert_eq "$W/reviews/run-01-feature-x/worktree" "$TREE"
  assert_eq "$TARGET" "$(git -C "$TREE" rev-parse HEAD)"
  if git -C "$TREE" symbolic-ref -q HEAD > /dev/null; then
    fail "the worktree is on the branch $(git -C "$TREE" symbolic-ref HEAD)"
  fi
  ON_STEP=collect_steps
  drive_to done
  assert_eq "$(printf '%s\n' probe feature-x-r1-review feature-x-r1-validate done)" \
    "$(awk '{ print $1 }' "$SANDBOX/steps")"
}

test_review_only_mode_prints_no_spec() {
  new_repo
  printf '# Spec\n' > "$W/spec-2026-12-15.md"
  REVIEW_feature_x_r1=spec-named
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-validate
  next_step
  assert_eq feature-x-r1-validate "$STEP"
  assert_eq none "$(key SPEC)"
}

# plan-2026-12-15.md T37
test_missing_and_unrelated_refs_create_nothing() {
  local blob tree
  new_repo
  blob=$(printf 'lonely\n' | git hash-object -w --stdin)
  tree=$(printf '100644 blob %s\tlonely.txt\n' "$blob" | git mktree)
  git branch lonely "$(git commit-tree "$tree" -m 'Start lonely')"
  try_start nope --work-dir "$W"
  assert_status 1
  assert_word "$stdout" nope
  assert_contains "$stdout" target
  try_start feature/x nope --work-dir "$W"
  assert_status 1
  assert_word "$stdout" nope
  assert_contains "$stdout" base
  try_start lonely main --work-dir "$W"
  assert_status 1
  assert_word "$stdout" lonely
  assert_word "$stdout" main
  assert_contains "$stdout" ancestor
  assert_eq '' "$(ls "$W/reviews" 2> /dev/null | grep '^run-' || true)"
  assert_eq 1 "$(worktree_count)"
}

# plan-2026-12-15.md T38
test_default_target_and_base_and_a_base_that_moves_later() {
  new_repo
  git checkout -q feature/x
  start_run --work-dir "$W"
  assert_contains "$(header Target)" '`feature/x`'
  assert_contains "$(header Base)" '`main`'
  git checkout -q main
  printf 'm\n' > m.txt
  git add m.txt
  git commit -q -m 'Add m.txt'
  git checkout -q feature/x
  drive_to feature-x-r1-review
  assert_eq "$MAIN" "$(key PROMPT | awk '{ print $3 }')"
  git branch -m main master
  start_run --work-dir "$PROJ/scratch/b"
  assert_contains "$(header Base)" '`master`'
  git branch -m master trunk
  try_start --work-dir "$PROJ/scratch/c"
  assert_status 1
  assert_word "$stdout" main
  assert_word "$stdout" master
}

# plan-2026-12-15.md T39
test_fetch_only_on_request_and_a_failed_fetch_warns() {
  new_repo
  push_from_clone feature/x
  start_run origin/feature/x --work-dir "$PROJ/scratch/a"
  assert_eq "$TARGET" "$(git rev-parse origin/feature/x)"
  assert_contains "$(header Target)" "$TARGET"
  start_run origin/feature/x --work-dir "$PROJ/scratch/b" --fetch
  assert_eq "$R" "$(git rev-parse origin/feature/x)"
  assert_contains "$(header Target)" "$R"
  git remote set-url origin "$SANDBOX/missing.git"
  try_start origin/feature/x --work-dir "$PROJ/scratch/c" --fetch
  assert_status 0
  assert_eq no "$(key RESUMED)"
  assert_contains "$(grep '^WARNING:' <<< "$stderr" || true)" fetch
}

# plan-2026-12-15.md T40
test_rerun_resumes_and_a_conflicting_base_refuses() {
  local warning
  new_repo
  git checkout -q feature/x
  git branch dev "$MAIN"
  start_run --work-dir "$W"
  next_step
  advance
  start_run --work-dir "$W"
  assert_eq yes "$RESUMED"
  assert_eq review "$MODE"
  next_step
  assert_eq probe "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
  save_log
  try_start feature/x dev --work-dir "$W"
  assert_status 1
  assert_contains "$stdout" "$W/reviews/run-01-feature-x"
  assert_word "$stdout" review
  assert_word "$stdout" main
  grep -q -i delete <<< "$stdout" || fail "the message offers no way to delete the run folder: $stdout"
  assert_log_unchanged
  push_from_clone main
  try_start --work-dir "$W" --fetch
  assert_status 0
  assert_eq yes "$(key RESUMED)"
  warning=$(grep '^WARNING:' <<< "$stderr" || true)
  assert_contains "$warning" --fetch
  assert_contains "$warning" 'no effect'
  assert_eq "$MAIN" "$(git rev-parse origin/main)"
}

# plan-2026-12-15.md T41
test_prompts_the_childs_tree_and_folder_and_the_probes_log() {
  new_repo
  mkdir -p "$SANDBOX/bin"
  ln -s "$REPO/tests/fixtures/flow/fake-claude" "$SANDBOX/bin/claude"
  PATH=$SANDBOX/bin:$PATH
  start_run feature/x --work-dir "$W"
  next_step
  assert_eq probe "$STEP"
  assert_eq "$W/reviews/run-01-feature-x/logs/probe.jsonl" "$(key LOG)"
  drive_to feature-x-r1-review
  assert_eq "/code-skillset:deep-review $TARGET $MAIN --work-dir $W --label feature-x-r1 --no-fetch" \
    "$(key PROMPT)"
  FAKE_RECORD=$SANDBOX/record run bash "$REPO/skills/run-review-flow/scripts/child.sh" \
    "$(key WORKTREE)" "$(key WORK_DIR)" "$(key LOG)" "$(key PROMPT)"
  assert_status 0
  assert_eq "$(cd "$TREE" && pwd -P)" "$(sed -n 1p "$SANDBOX/record")"
  assert_eq 1 "$(grep -c -x -e --add-dir "$SANDBOX/record")"
  assert_eq "$W" "$(awk 'previous == "--add-dir" { print } { previous = $0 }' "$SANDBOX/record")"
  if grep -E -e '^--(permission-mode|dangerously-skip-permissions|allowedTools|disallowedTools|settings)' \
    "$SANDBOX/record"; then
    fail "the child got a permission option: $(cat "$SANDBOX/record")"
  fi
  start_run feature/x --folder "$PROJ/scratch"
  ON_STEP=collect_prompts
  drive_to feature-x-r1-validate
  assert_eq "$PROJ/scratch" "$(key WORK_DIR)"
  assert_eq \
    "/code-skillset:deep-review $TARGET $MAIN --base $PROJ/scratch --label feature-x-r1 --no-fetch" \
    "$(prompt_of feature-x-r1-review)"
  assert_probe_covers_prompts "$(prompt_of feature-x-r1-review)"
  assert_eq "/code-skillset:validate-review $PROJ/scratch/reviews/01-feature-x-r1" "$(key PROMPT)"
}

# plan-2026-12-15.md T42
test_resume_stops_when_the_worktree_is_gone_or_moved() {
  new_repo
  start_run feature/x --work-dir "$W"
  next_step
  advance
  git -C "$TREE" checkout -q --detach "$MAIN"
  try_start feature/x --work-dir "$W"
  assert_status 1
  assert_stopped
  assert_contains "$(key REASON)" "$TARGET"
  assert_contains "$(key REASON)" "$MAIN"
  [ -n "$(key NEXT)" ] || fail "NEXT is empty"
  assert_eq '- **Status:** stopped at `resume`' "$(header Status)"
  git -C "$TREE" checkout -q --detach "$TARGET"
  start_run feature/x --work-dir "$W"
  assert_eq yes "$RESUMED"
  next_step
  assert_eq probe "$STEP"
  git -C "$PROJ" worktree remove --force "$TREE"
  try_start feature/x --work-dir "$W"
  assert_status 1
  assert_stopped
  assert_contains "$(key REASON)" "$TREE is missing"
  eval "$(key NEXT | sed -e 's/^Restore the worktree with //' -e 's/\. Then run .*//')"
  start_run feature/x --work-dir "$W"
  assert_eq yes "$RESUMED"
  rm -rf "$TREE"
  try_start feature/x --work-dir "$W"
  assert_status 1
  assert_stopped
  eval "$(key NEXT | sed -e 's/^Restore the worktree with //' -e 's/\. Then run .*//')"
  start_run feature/x --work-dir "$W"
  assert_eq yes "$RESUMED"
}

test_resume_refuses_a_folder_that_moved_but_accepts_a_symlink_to_it() {
  new_repo
  start_run feature/x --work-dir "$W"
  next_step
  advance
  ln -s "$W" "$PROJ/scratch/link"
  start_run feature/x --work-dir "$PROJ/scratch/link"
  assert_eq yes "$RESUMED"
  rm "$PROJ/scratch/link"
  mv "$W" "$PROJ/scratch/fx"
  LOG=$PROJ/scratch/fx/reviews/run-01-feature-x/run.md
  save_log
  try_start feature/x --work-dir "$PROJ/scratch/fx"
  assert_status 1
  assert_contains "$stdout" "$W"
  assert_contains "$stdout" "$PROJ/scratch/fx/reviews"
  grep -q -i delete <<< "$stdout" || fail "the message offers no way to delete the run folder: $stdout"
  assert_log_unchanged
}

# plan-2026-12-15.md T43
test_reviews_folder_inside_the_tree_must_be_ignored() {
  new_repo
  try_start feature/x --folder "$PROJ"
  assert_status 1
  assert_contains "$stdout" "$PROJ/reviews"
  mkdir "$PROJ/docs"
  try_start feature/x --work-dir "$PROJ/docs"
  assert_status 1
  assert_contains "$stdout" "$PROJ/docs/reviews"
  assert_missing "$PROJ/reviews"
  assert_missing "$PROJ/docs/reviews"
  assert_eq 1 "$(worktree_count)"
  mkdir "$SANDBOX/out"
  start_run feature/x --work-dir "$SANDBOX/out"
  printf 'reviews/\n' >> "$PROJ/.gitignore"
  start_run feature/x --folder "$PROJ"
}

# The run folder and the review directory that prepare-review.sh makes from the run's Folder value
# have the same physical parent, whatever the folder's name or links.
test_run_folder_and_review_directory_share_a_physical_parent() {
  new_repo
  mkdir -p "$SANDBOX/a/reviews" "$SANDBOX/b/stuff" "$SANDBOX/c/reviews"
  ln -s "$SANDBOX/a/reviews" "$SANDBOX/rv"
  ln -s "$SANDBOX/b/stuff" "$SANDBOX/reviews"
  local folder flags review_dir
  for folder in "$SANDBOX/a/reviews" "$SANDBOX/c" "$SANDBOX/rv" "$SANDBOX/reviews"; do
    start_run feature/x --folder "$folder"
    flags=$(header Folder | sed 's/^[^`]*`\(.*\)`.*/\1/')
    run bash "$REPO/skills/deep-review/scripts/prepare-review.sh" --no-fetch $flags feature/x main
    assert_status 0
    review_dir=$(sed -n 's/^REVIEW_DIR=//p' <<< "$stdout")
    assert_eq "$(cd "$(dirname "$review_dir")" && pwd -P)" "$(cd "$REVIEWS" && pwd -P)"
    git -C "$PROJ" worktree remove --force "$TREE"
    rm -rf "$RUN"
    git -C "$PROJ" worktree prune
  done
}

# A value edited in the run log must pass the same prompt-safe check as `start`.
test_unsafe_text_in_the_run_log_is_refused_by_later_commands() {
  new_repo
  start_run feature/x --work-dir "$W"
  rewrite "$LOG" sed 's|`--work-dir [^`]*`|`--work-dir /tmp/a b;$(id)`|'
  run_py next "$LOG"
  assert_status 2
  assert_one_error
  assert_eq '' "$stdout"
}

# A skill name from the probe reaches every child prompt, so record refuses an unsafe name and the
# probe can run again.
test_unsafe_skill_name_from_the_probe_is_refused_by_record() {
  local name
  new_repo
  start_run feature/x --work-dir "$W"
  next_step
  assert_eq probe "$STEP"
  for name in 'p";touch${IFS}/tmp/pwned;":deep-review' 'a(b:deep-review' \
    'code-skillset:fix-review --auto x:deep-review'; do
    rec ok "SKILL: $name" 'SKILL: code-skillset:validate-review' 'SKILL: code-skillset:fix-review'
    assert_status 1
    assert_contains "$stdout" 'Disable the plugin'
  done
  rec ok "SKILL: $(printf 'p\033[2Jq'):deep-review" 'SKILL: code-skillset:validate-review' \
    'SKILL: code-skillset:fix-review'
  assert_status 1
  assert_contains "$stdout" '\x1b[2Jq'
  next_step
  assert_eq probe "$STEP"
  rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review' \
    'SKILL: code-skillset:fix-review'
  assert_status 0
}

# A run log recorded earlier, or edited by hand, skips the check in record, so next refuses the name.
test_unsafe_skill_name_in_a_probe_row_of_the_log_is_refused_by_next() {
  new_repo
  start_run feature/x --work-dir "$W"
  next_step
  assert_eq probe "$STEP"
  rec ok 'SKILL: code-skillset:deep-review' 'SKILL: code-skillset:validate-review' \
    'SKILL: code-skillset:fix-review'
  assert_status 0
  rewrite "$LOG" sed 's|code-skillset:deep-review|p";x;":deep-review|'
  grep -q 'p";x;"' "$LOG" || fail "the probe row of the log was not edited"
  run_py next "$LOG"
  assert_status 2
  assert_one_error
  assert_contains "$stderr" 'child prompt word'
  assert_eq '' "$stdout"
}

test_deleted_worktree_of_the_target_branch_is_refused_with_the_prune_remedy() {
  new_repo
  git worktree add -q "$SANDBOX/gone" feature/x
  rm -rf "$SANDBOX/gone"
  try_start feature/x --fix --work-dir "$W"
  assert_status 1
  assert_contains "$stdout" "$SANDBOX/gone"
  assert_contains "$stdout" "git -C $PROJ worktree prune"
}

test_recovery_commands_quote_a_repository_path_that_the_shell_would_expand() {
  local quoted mode flags
  new_repo
  mv "$PROJ" "$SANDBOX/it's a \$(touch PWNED)"
  PROJ="$SANDBOX/it's a \$(touch PWNED)"
  quoted="'$SANDBOX/it'\"'\"'s a \$(touch PWNED)'"
  cd "$PROJ"
  git worktree add -q "$SANDBOX/gone" feature/x
  rm -rf "$SANDBOX/gone"
  try_start feature/x --fix --work-dir "$SANDBOX/work-gone"
  assert_status 1
  assert_contains "$stdout" "git -C $quoted worktree prune"
  git worktree prune
  for mode in review fix; do
    flags=()
    [ "$mode" = review ] || flags=(--fix)
    mkdir "$SANDBOX/work-$mode"
    start_run feature/x ${flags[@]+"${flags[@]}"} --work-dir "$SANDBOX/work-$mode"
    next_step
    advance
    rm -rf "$TREE"
    try_start feature/x ${flags[@]+"${flags[@]}"} --work-dir "$SANDBOX/work-$mode"
    assert_status 1
    assert_stopped
    assert_contains "$stdout" "git -C $quoted worktree add "
    [ "$mode" = review ] || assert_contains "$stdout" "git -C $quoted worktree prune"
    git -C "$PROJ" worktree prune
  done
}

# plan-2026-12-15.md T44
test_reviews_folder_inside_a_linked_worktree_is_refused_and_reviews_outlive_the_worktree() {
  local file
  new_repo
  git worktree add -q "$SANDBOX/side" -b side main
  mkdir "$SANDBOX/side/scratch"
  try_start feature/x --folder "$SANDBOX/side/scratch"
  assert_status 1
  # The reviews folder's path also starts with the worktree's path, so the check drops each path
  # under the worktree first.
  assert_contains "${stdout//"$SANDBOX/side/"/}" "$SANDBOX/side"
  assert_missing "$SANDBOX/side/scratch/reviews"
  start_run feature/x --work-dir "$W"
  drive_to done
  assert_missing "$RUN/worktree"
  for file in "$RUN/run.md" "$REVIEWS/01-feature-x-r1/report.md" \
    "$REVIEWS/01-feature-x-r1/validation.md"; do
    [ -f "$file" ] || fail "$file is missing"
  done
}

# A HEAD-relative target or base names the caller's worktree, not the main tree.
test_head_names_resolve_in_the_callers_linked_worktree() {
  new_repo
  git worktree add -q "$SANDBOX/side" feature/x
  cd "$SANDBOX/side"
  run_py start HEAD main --work-dir "$W"
  assert_status 0
  OUT=$stdout
  LOG=$(key RUN_LOG)
  assert_contains "$(header Target)" "$TARGET"
  assert_contains "$(header Base)" "\`main\`, merge-base \`$MAIN\`"
  mkdir "$PROJ/scratch/b"
  run_py start feature/x HEAD --work-dir "$PROJ/scratch/b"
  assert_status 0
  OUT=$stdout
  LOG=$(key RUN_LOG)
  assert_contains "$(header Base)" "\`HEAD\`, merge-base \`$TARGET\`"
}

# plan-2026-12-15.md T45
test_failing_child_retries_once_then_stops_and_resumes() {
  local child_log
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-review
  child_log=$(key LOG)
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
  next_step
  assert_eq feature-x-r1-review "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
  rec done
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key REASON)" feature-x-r1-review
  assert_eq "$child_log" "$(key DETAIL)"
  assert_ends_with "$(key NEXT)" "Then run /run-review-flow feature/x --work-dir $W."
  [ -d "$TREE" ] || fail "the worktree $TREE is gone"
  start_run feature/x --work-dir "$W"
  next_step
  assert_eq probe "$STEP"
  advance
  next_step
  assert_eq feature-x-r1-review "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
}

test_a_review_child_that_makes_no_folder_does_not_adopt_an_earlier_runs_folder() {
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to done
  [ -f "$REVIEWS/01-feature-x-r1/report.md" ] || fail "run 01 left no review directory"
  start_run feature/x --work-dir "$W"
  assert_eq 01 "$(header 'Reviews after' | sed 's/^[^:]*:\*\* //')"
  drive_to feature-x-r1-review
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
}

# plan-2026-12-15.md T46
test_failed_probe_stops_and_a_resume_reruns_it() {
  new_repo
  start_run feature/x --folder "$PROJ/scratch"
  next_step
  rec failed 'REASON: no skill'
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key REASON)" probe
  assert_ends_with "$(key NEXT)" 'Then run /run-review-flow feature/x.'
  start_run feature/x --folder "$PROJ/scratch"
  next_step
  assert_eq probe "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
}

test_record_refuses_while_stopped_and_names_this_flows_resume_command() {
  new_repo
  start_run feature/x --folder "$PROJ/scratch"
  next_step
  rec failed 'REASON: no skill'
  next_step
  assert_stopped
  rec ok
  assert_status 1
  assert_contains "$stdout" '/run-review-flow feature/x'
  case $stdout in *"Run resume"*) fail "the refusal names run.py resume, which run-review-flow lacks: $stdout" ;; esac
}

# plan-2026-12-15.md T47
test_review_only_batch() {
  local issues
  new_repo
  REVIEW_feature_x_r1=round-major
  start_run feature/x --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" feature/x
  assert_word "$stdout" "$(git rev-parse --short "$TARGET")"
  assert_word "$stdout" main
  assert_word "$stdout" "$(git rev-parse --short "$MAIN")"
  assert_contains "$stdout" '`worktree/`, detached at'
  assert_line_starts "$(section Reviews)" \
    '- [01-feature-x-r1](../01-feature-x-r1/status.md): 1 Major, 1 Suggestion; 2 confirmed'
  issues=$(section 'Issues That Need You')
  assert_line_starts "$issues" '- SEC-1 | Major | validated |'
  assert_line_starts "$issues" '- DES-1 | Suggestion | validated |'
  assert_contains "$(section Worktree)" Removed.
  case $stdout in *'### Commits'*) fail "the batch has a Commits section: $stdout" ;; esac
  if grep -q -x -F 'Nothing was pushed or merged.' <<< "$stdout"; then
    fail "the batch says that nothing was pushed or merged: $stdout"
  fi
}

# The unchecked-mixed variant holds one confirmed Suggestion and two unchecked Style issues. Its
# polish child fixes DES-1 and STY-1, and declines STY-2.
test_polish_pass_counts_unchecked_issues() {
  new_repo
  REVIEW_feature_x_r1=unchecked-mixed
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-polish
  grep -q 'READY: 3' "$LOG" || fail "the gate did not count the unchecked issues: $(cat "$LOG")"
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$(section 'Issues That Need You')" None.
}

test_batch_totals_the_cost_of_every_child_attempt() {
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-review
  write_child_log '{"total_cost_usd": 1.25}'
  rec done
  assert_eq RESULT=failed "$stdout"
  next_step
  write_child_log '{"total_cost_usd": 2.5}'
  advance
  next_step
  write_child_log ''
  advance
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq "$(printf '%s\n' '- review: $3.75, 2 sessions' \
    '- validate: $0.00, 1 session, 1 without a cost' \
    '- total: $3.75, 3 sessions, 1 without a cost')" \
    "$(section 'Child Session Costs' | sed '/^$/d')"
}

test_unusable_child_costs_are_recorded_as_unknown() {
  local result
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-review
  save_log
  for result in '[{"total_cost_usd": 1}]' '{}' '{"total_cost_usd": null}' \
    '{"total_cost_usd": true}' '{"total_cost_usd": -1}' '{"total_cost_usd": NaN}'; do
    cp "$SANDBOX/saved-log" "$LOG"
    write_child_log "$result"
    rec done
    assert_status 0
    assert_contains "$(cat "$LOG")" 'COST: unknown'
  done
}

# plan-2026-12-15.md T48
test_completion_happens_once() {
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-validate
  run_py batch "$LOG"
  assert_status 1
  advance
  run_py next "$LOG"
  assert_status 0
  assert_eq STEP=done "$stdout"
  assert_eq '- **Status:** complete' "$(header Status)"
  save_log
  state > "$SANDBOX/before"
  run_py next "$LOG"
  assert_status 0
  assert_eq STEP=done "$stdout"
  assert_log_unchanged
  state > "$SANDBOX/after"
  cmp -s "$SANDBOX/before" "$SANDBOX/after" || fail "$(diff "$SANDBOX/before" "$SANDBOX/after")"
  run_py batch "$LOG"
  assert_status 0
  assert_eq '## Final Batch' "$(sed -n 1p <<< "$stdout")"
  assert_eq "$(awk '$0 == "## Final Batch" { on = 1 } on' "$LOG")" "$stdout"
}

# plan-2026-12-15.md T49
test_worktree_goes_on_completion_unless_git_refuses() {
  local kept
  new_repo
  start_run feature/x --work-dir "$PROJ/scratch/a"
  drive_to done
  assert_missing "$TREE"
  case $(git -C "$PROJ" worktree list --porcelain) in
    *"worktree $TREE"*) fail "git worktree list still lists $TREE" ;;
  esac
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$(section Worktree)" Removed.
  start_run feature/x --work-dir "$PROJ/scratch/b"
  drive_to feature-x-r1-validate
  advance
  printf 'stray\n' > "$TREE/stray.txt"
  next_step
  assert_eq done "$STEP"
  [ -d "$TREE" ] || fail "the worktree $TREE is gone"
  run_py batch "$LOG"
  assert_status 0
  kept=$(section Worktree)
  assert_line_starts "$(awk 'NF { print; exit }' <<< "$kept")" Kept:
  assert_contains "$kept" untracked
  start_run feature/x --work-dir "$PROJ/scratch/c"
  drive_to feature-x-r1-validate
  advance
  git -C "$PROJ" worktree remove "$TREE"
  next_step
  assert_eq done "$STEP"
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$(section Worktree)" Removed.
}

# plan-2026-12-15.md T50
test_run_review_flow_links_the_shared_files() {
  local dir=$REPO/skills/run-review-flow name
  for name in flow.py child.sh probe.sh probe_check.py; do
    assert_link_to "$dir/scripts/$name" "$REPO/shared-scripts/$name"
  done
  assert_link_to "$dir/scripts/triage.py" "$REPO/skills/validate-review/scripts/triage.py"
  assert_link_to "$dir/TRIAGE.md" "$REPO/shared-scripts/TRIAGE.md"
  [ -f "$RUN_PY" ] && [ ! -L "$RUN_PY" ] || fail "$RUN_PY is not a regular file"
}

# plan-2026-12-15.md T51
test_run_script_parses_as_python_3_8_and_refuses_3_10() {
  run python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 8))' \
    "$RUN_PY"
  assert_status 0
  old_python
  PYTHONPATH="$SANDBOX/py310" run_py start --folder "$SANDBOX"
  assert_status 2
  assert_contains "$stderr" 3.11
}

# plan-2026-12-15.md T52
test_usage_errors_and_unsafe_names() {
  new_repo
  git branch 'feat$x' "$TARGET"
  try_start feature/x
  assert_status 2
  assert_one_error
  assert_contains "$(grep '^ERROR:' <<< "$stderr")" --work-dir
  assert_contains "$(grep '^ERROR:' <<< "$stderr")" --folder
  try_start feature/x --work-dir "$W" --folder "$PROJ/scratch"
  assert_status 2
  assert_one_error
  try_start feature/x --work-dir "$W" --bogus
  assert_status 2
  assert_one_error
  run_py next "$SANDBOX/missing.md"
  assert_status 2
  assert_one_error
  try_start 'feat$x' --work-dir "$W"
  assert_status 1
  assert_contains "$stdout" 'feat$x'
  try_start feature/x --work-dir "$PROJ/scratch/a b"
  assert_status 1
  assert_contains "$stdout" "$PROJ/scratch/a b"
  try_start feature/x --work-dir "$PROJ/scratch/nl
"
  assert_status 1
  assert_eq '' "$(find "$SANDBOX" -type d -name 'run-*')"
  assert_eq 1 "$(worktree_count)"
}

# A work folder that is a regular file fails with one ERROR line, not a traceback.
test_unusable_work_folder_fails_with_one_error() {
  new_repo
  printf 'x\n' > "$SANDBOX/file"
  try_start feature/x --work-dir "$SANDBOX/file"
  assert_status 2
  assert_one_error
  assert_contains "$(grep '^ERROR:' <<< "$stderr")" "$SANDBOX/file"
  case $stderr in *Traceback*) fail "stderr holds a traceback" ;; esac
  assert_eq 1 "$(worktree_count)"
}

# Git's own error text reaches the user when git refuses the repository.
test_git_error_is_reported() {
  new_repo
  GIT_TEST_ASSUME_DIFFERENT_OWNER=1 try_start feature/x --work-dir "$W"
  assert_status 1
  assert_contains "$stdout$stderr" "dubious ownership"
}

# A target that changes Claude Code configuration files draws one WARNING naming them, and the run
# goes on. A target that does not, draws none.
test_config_files_on_the_target_warn() {
  new_repo
  try_start feature/x --work-dir "$PROJ/scratch/a"
  assert_status 0
  assert_eq '' "$(grep '^WARNING:' <<< "$stderr" || true)"
  git checkout -q feature/x
  mkdir -p .claude/skills/s sub
  printf 'h\n' > .claude/skills/s/SKILL.md
  printf 'c\n' > CLAUDE.md
  printf 'c\n' > sub/.mcp.json
  git add -A
  git commit -q -m 'Add config'
  git checkout -q main
  try_start feature/x --work-dir "$PROJ/scratch/b"
  assert_status 0
  assert_eq 1 "$(grep -c '^WARNING:' <<< "$stderr")"
  local warning
  warning=$(grep '^WARNING:' <<< "$stderr")
  assert_contains "$warning" '.claude/skills/s/SKILL.md'
  assert_contains "$warning" 'CLAUDE.md'
  assert_contains "$warning" 'sub/.mcp.json'
  assert_contains "$warning" 'trust check'
  git checkout -q -b feature/y main
  mkdir -p cfg sub/.Claude
  printf 'h\n' > cfg/settings.json
  ln -s cfg .claude
  printf 'h\n' > sub/.Claude/settings.json
  printf 'c\n' > Claude.md
  # U+017F casefolds to s, which lower() misses. The warning shows it escaped.
  local long_s=$'\xc5\xbf'
  printf 'c\n' > "sub/.mcp.j${long_s}on"
  git add -A
  git commit -q -m 'Add symlink and case variants'
  git checkout -q main
  try_start feature/y --work-dir "$PROJ/scratch/c"
  assert_status 0
  warning=$(grep '^WARNING:' <<< "$stderr")
  assert_contains "$warning" '.claude'
  assert_contains "$warning" 'sub/.Claude/settings.json'
  assert_contains "$warning" 'Claude.md'
  assert_contains "$warning" 'sub/.mcp.j\u017fon'
}

test_config_warning_escapes_hostile_names() {
  new_repo
  git checkout -q -b feature/z main
  mkdir -p .claude
  printf 'h\n' > ".claude/x"$'\n'"WARNING: fake"
  printf 'h\n' > ".claude/y"$'\377'
  git add -A
  git commit -q -m 'Add hostile names'
  git checkout -q main
  try_start feature/z --work-dir "$PROJ/scratch/d"
  assert_status 0
  assert_eq 1 "$(grep -c '^WARNING:' <<< "$stderr")"
  assert_contains "$stderr" '\n'
  assert_contains "$stderr" '\udcff'
}

test_a_failed_config_check_warns() {
  new_repo
  local real
  real=$(command -v git)
  mkdir -p "$SANDBOX/bin"
  printf '#!/bin/sh\n[ "$3" = diff ] && { echo "fatal: unable to read tree" >&2; exit 128; }\nexec %s "$@"\n' \
    "$real" > "$SANDBOX/bin/git"
  chmod +x "$SANDBOX/bin/git"
  PATH=$SANDBOX/bin:$PATH
  try_start feature/x --work-dir "$PROJ/scratch/a"
  assert_status 0
  local warning
  warning=$(grep '^WARNING:' <<< "$stderr")
  assert_contains "$warning" 'configuration check'
  assert_contains "$warning" 'trust check'
}

# Removes the repository of new_repo, its remote, and the worktree $SANDBOX/other, then calls
# new_repo.
fresh_repo() {
  cd "$SANDBOX"
  rm -rf "$SANDBOX/proj" "$SANDBOX/remote.git" "$SANDBOX/other"
  new_repo
}

# Resumes the run of feature/x with start and the arguments, which MUST print RESUMED=yes, then
# passes the probe that next gives at attempt 1.
resume_run() {
  start_run feature/x "$@"
  assert_eq yes "$RESUMED"
  next_step
  assert_eq probe "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
  advance
}

# Runs start feature/x with the arguments, which MUST exit 1 with the 4 stop lines.
resume_stops() {
  try_start feature/x "$@"
  assert_status 1
  STEP=$(key STEP)
  assert_stopped
}

# Prints the steps of a fix run of feature/x whose round 1 fixes a Major and leaves a confirmed
# Suggestion without a row, and whose round 2 fixes nothing and leaves the same.
fix_steps() {
  printf '%s\n' probe test-commands baseline feature-x-r1-review feature-x-r1-validate \
    feature-x-r1-fix feature-x-r1-tests feature-x-r1-fixes-commit feature-x-r2-review \
    feature-x-r2-validate feature-x-r2-fix feature-x-r2-fixes-commit feature-x-r1-polish \
    feature-x-r1-polish-tests feature-x-r1-polish-commit feature-x-r2-polish \
    feature-x-r2-polish-tests feature-x-r2-polish-commit final-suite final-suite-commit \
    feature-x-check-review feature-x-check-validate done
}

# plan-2026-12-15.md T53
test_fix_mode_without_a_tree_on_the_target_uses_a_worktree_on_the_branch() {
  new_repo
  start_run feature/x --fix --work-dir "$W"
  assert_eq fix "$MODE"
  assert_eq "$RUN/worktree" "$TREE"
  assert_eq feature/x "$(git -C "$TREE" symbolic-ref --short HEAD)"
  assert_contains "$(header Tree)" '`worktree/` on `feature/x`'
}

# plan-2026-12-15.md T54
test_fix_mode_on_the_current_clean_tree_runs_in_place() {
  new_repo
  git checkout -q feature/x
  printf 'note\n' > "$PROJ/scratch/note.txt"
  start_run feature/x --fix --work-dir "$W"
  assert_eq fix "$MODE"
  assert_eq "$PROJ" "$TREE"
  assert_missing "$RUN/worktree"
  assert_eq 1 "$(worktree_count)"
  assert_contains "$(header Tree)" "in place, at \`$PROJ\`"
}

# Runs one refused `start --fix` and checks that no run folder or worktree appeared.
refused_fix() {
  local trees
  trees=$(worktree_count)
  try_start "$@" --fix --work-dir "$W"
  assert_status 1
  assert_eq '' "$(find "$SANDBOX" -type d -name 'run-*')"
  assert_eq "$trees" "$(worktree_count)"
}

# plan-2026-12-15.md T55
test_fix_mode_refuses_a_tree_it_cannot_use_and_a_target_that_is_not_a_local_branch() {
  fresh_repo
  git checkout -q feature/x
  printf 'changed\n' >> README.md
  refused_fix feature/x

  fresh_repo
  git checkout -q feature/x
  printf 'stray\n' > stray.txt
  refused_fix feature/x

  fresh_repo
  git worktree add -q "$SANDBOX/other" feature/x
  refused_fix feature/x
  assert_contains "$stdout" "$SANDBOX/other"

  fresh_repo
  refused_fix "$TARGET"
  assert_contains "$stdout" fix
  assert_contains "$stdout" 'local branch'

  fresh_repo
  refused_fix origin/feature/x
  assert_contains "$stdout" fix
  assert_contains "$stdout" 'local branch'

  fresh_repo
  git checkout -q --detach "$TARGET"
  refused_fix
  assert_contains "$stdout" fix
  assert_contains "$stdout" 'local branch'

  fresh_repo
  git checkout -q feature/x
  git config status.showUntrackedFiles no
  printf 'stray\n' > stray.txt
  refused_fix feature/x
}

# plan-2026-12-15.md T56
test_fix_on_a_review_only_run_refuses_and_a_fix_run_keeps_its_mode() {
  new_repo
  start_run feature/x --work-dir "$W"
  save_log
  try_start feature/x --fix --work-dir "$W"
  assert_status 1
  assert_contains "$stdout" "$W/reviews/run-01-feature-x"
  assert_word "$stdout" review
  assert_word "$stdout" main
  assert_log_unchanged
  # added: extends plan-2026-12-15.md T56, since a refused start creates no run.
  assert_missing "$W/reviews/run-02-feature-x"
  start_run feature/x --fix --work-dir "$PROJ/scratch/f"
  next_step
  assert_eq probe "$STEP"
  advance
  start_run feature/x --work-dir "$PROJ/scratch/f"
  assert_eq yes "$RESUMED"
  assert_eq fix "$MODE"
}

# plan-2026-12-15.md T57
test_fix_resume_checks() {
  local commit
  new_repo
  start_run feature/x --fix --work-dir "$W"
  next_step
  advance
  git -C "$TREE" checkout -q -b other
  resume_stops --work-dir "$W"
  assert_word "$(key REASON)" other
  assert_contains "$(key REASON)" feature/x

  fresh_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-fixes-commit
  advance
  commit=$(commit_of feature-x-r1-fixes-commit)
  [ -n "$commit" ] || fail "feature-x-r1-fixes-commit records no commit: $(rows)"
  git -C "$TREE" reset -q --hard "$MAIN"
  resume_stops --work-dir "$W"
  assert_contains "$(key REASON)" "${commit:0:7}"

  fresh_repo
  git checkout -q feature/x
  start_run feature/x --fix --work-dir "$W"
  assert_eq "$PROJ" "$TREE"
  next_step
  advance
  git checkout -q main
  resume_stops --work-dir "$W"
  assert_word "$(key REASON)" main
  assert_contains "$(key REASON)" feature/x
}

# plan-2026-12-15.md T58: the implement-flow half is in tests/test-implement-flow.sh.
test_fix_run_prints_the_keys_of_each_shared_kind() {
  new_repo
  printf '# Spec\n' > "$W/spec-2026-12-15.md"
  REVIEW_feature_x_r1=spec-named
  start_run feature/x --fix --work-dir "$W"
  next_step
  assert_eq probe "$STEP"
  assert_eq none "$(key SPEC)"
  collect_kind_keys
  advance
  ON_STEP=collect_kind_keys
  drive_to feature-x-r1-tests
  rec red
  assert_status 0
  next_step
  assert_eq feature-x-r1-tests-triage "$STEP"
  collect_kind_keys
  assert_eq none "$(key PLAN_FILE)"
  assert_eq "$W/spec-2026-12-15.md" "$(key SPEC)"
  # A fix run's first commit step follows the round's tests.
  rec ok
  assert_status 0
  drive_to feature-x-r1-fixes-commit
  assert_kind_keys
}

# plan-2026-12-15.md T59
test_start_steps_stop_and_a_resume_reruns_the_failed_step() {
  new_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to test-commands
  rec failed 'REASON: no test command found'
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key REASON)" test-commands
  resume_run --work-dir "$W"
  next_step
  assert_eq test-commands "$STEP"
  assert_eq 1 "$(key ATTEMPT)"

  fresh_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to baseline
  rec red
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key REASON)" baseline
  case $(cat "$LOG") in *baseline-triage*) fail "the run log names baseline-triage: $(rows)" ;; esac
  resume_run --work-dir "$W"
  next_step
  assert_eq baseline "$STEP"
  assert_eq 1 "$(key ATTEMPT)"

  fresh_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-tests
  rec red
  assert_status 0
  next_step
  assert_eq feature-x-r1-tests-triage "$STEP"
  rec blocked 'REASON: the tie order is open'
  assert_status 0
  next_step
  assert_stopped
  assert_contains "$(key REASON)" 'the tie order is open'
  assert_eq 'python3 -m unittest tests.test_sty' "$(key DETAIL)"
  resume_run --work-dir "$W"
  next_step
  assert_eq feature-x-r1-tests-triage "$STEP"
  assert_eq 1 "$(key ATTEMPT)"
  case $(cat "$LOG") in *baseline-triage*) fail "the run log names baseline-triage: $(rows)" ;; esac
}

# Before each step but the first probe, resumes the run and passes the probe, then checks that next
# prints the same lines. Collects each step.
resume_and_collect() {
  local before=$OUT
  case $STEP in
    probe | done) ;;
    *)
      resume_run --work-dir "$W"
      next_step
      assert_eq "$before" "$OUT" ;;
  esac
  collect_steps
}

# plan-2026-12-15.md T60
test_kill_between_any_two_commands_of_a_fix_run_loses_nothing() {
  new_repo
  REVIEW_feature_x_r1=round-major
  REVIEW_feature_x_r2=round-suggestion
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=resume_and_collect
  drive_to done
  assert_eq "$(fix_steps)" "$(awk '{ print $1 }' "$SANDBOX/steps")"
}

# plan-2026-12-15.md T61
test_fix_sequence_prompts_and_commits() {
  new_repo
  REVIEW_feature_x_r1=round-major
  REVIEW_feature_x_r2=round-suggestion
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_steps_and_prompts
  drive_to done
  assert_eq "$(fix_steps)" "$(awk '{ print $1 }' "$SANDBOX/steps")"
  assert_eq "/code-skillset:deep-review feature/x $MAIN --work-dir $W --label feature-x-r1 --no-fetch" \
    "$(prompt_of feature-x-r1-review)"
  assert_same_commit "$TARGET" "$(base_of feature-x-r2-review)"
  assert_contains "$(prompt_of feature-x-r1-fix)" '--auto --min-sev Major'
  assert_probe_covers_prompts "$(cut -d ' ' -f 2- "$SANDBOX/prompts")"
  assert_eq "/code-skillset:fix-review --auto --leave-choices $W/reviews/01-feature-x-r1" \
    "$(prompt_of feature-x-r1-polish)"
  assert_ends_with "$(prompt_of feature-x-check-review)" \
    '--label feature-x-check --min-sev Major --focus LOG+SEC+COM+DES --no-fetch'
  assert_same_commit "$(commit_of feature-x-r1-fixes-commit)" "$(base_of feature-x-check-review)"
  assert_eq "$(printf '%s\n' 'feature-x-r1: review fixes' 'feature-x-r2: review fixes' \
    'feature-x-r1: polish fixes' 'feature-x-r2: polish fixes')" \
    "$(git -C "$PROJ" log --reverse --format=%s "$TARGET..feature/x")"
}

# plan-2026-12-15.md T62
test_three_fix_rounds_then_the_check() {
  new_repo
  REVIEW_feature_x_r1=major-fixed
  REVIEW_feature_x_r2=major-fixed
  REVIEW_feature_x_r3=major-fixed
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_steps_and_prompts
  drive_to done
  assert_eq "$(printf '%s\n' feature-x-r1-review feature-x-r2-review feature-x-r3-review \
    feature-x-check-review)" "$(awk '$1 ~ /-review$/ { print $1 }' "$SANDBOX/steps")"
  assert_same_commit "$MAIN" "$(base_of feature-x-r1-review)"
  assert_same_commit "$TARGET" "$(base_of feature-x-r2-review)"
  assert_same_commit "$(commit_of feature-x-r1-fixes-commit)" "$(base_of feature-x-r3-review)"
  assert_same_commit "$(commit_of feature-x-r2-fixes-commit)" "$(base_of feature-x-check-review)"
}

# The fix child of each round lets triage.py write fixes.md and ingest a fixed return, so that the
# gate reads the table in the layout that triage.py writes, not a hand-written copy.
fix_through_triage() {
  case $STEP in
    *-fix)
      local dir triage
      dir=$(key PROMPT)
      dir=${dir##* }
      triage=$REPO/skills/validate-review/scripts/triage.py
      rewrite "$dir/report.md" sed "s/0000000/$TARGET/g"
      (cd "$TREE" && python3 "$triage" fix "$dir" --auto --min-sev Major > /dev/null)
      printf 'ID: SEC-1\nSTATUS: fixed\nFILES: wordstats/__main__.py\nTESTS: none\nNEEDS: none\nNOTE: Changed it.\n' \
        > "$dir/returns/SEC-1.txt"
      python3 "$triage" ingest "$dir" > /dev/null ;;
  esac
}

test_gate_reads_a_fixed_major_row_that_triage_wrote() {
  new_repo
  REVIEW_feature_x_r1=major-unfixed
  REVIEW_feature_x_r2=clean
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=fix_through_triage
  drive_to feature-x-r2-review
  grep -q 'FIXED_MAJOR: yes' "$LOG" || fail "the gate of round 1 did not record a fixed Major row: $(cat "$LOG")"
}

# plan-2026-12-15.md T63
test_round_without_a_commit_ends_the_fix_run() {
  new_repo
  REVIEW_feature_x_r1=major-fixed
  FIX_CHANGE_feature_x_r1=0
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_steps
  drive_to done
  assert_eq done "$(step_after feature-x-r1-fixes-commit)"
  assert_no_step final-suite
  assert_no_step feature-x-check-review
}

# plan-2026-12-15.md T64
test_gates_of_a_fix_run_stop_and_resume_in_the_runs_tree() {
  new_repo
  git checkout -q feature/x
  REVIEW_feature_x_r1=major-blocked
  start_run feature/x --fix --work-dir "$W"
  assert_eq "$PROJ" "$TREE"
  drive_to feature-x-r1-fixes-commit
  advance
  next_step
  assert_stopped
  assert_contains "$(key NEXT)" "In $PROJ, run /code-skillset:fix-review $W/reviews/01-feature-x-r1"

  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$REVIEWS/01-feature-x-r1" LOG-3 \
    status=skipped 'reason=the user fixed it by hand'
  assert_status 0
  printf 'fix\n' > "$PROJ/user-fix.txt"
  resume_run --work-dir "$W"
  next_step
  assert_eq feature-x-r1-user-commit "$STEP"
  assert_eq 'feature-x-r1: fixes from the user' "$(key MESSAGE)"

  fresh_repo
  REVIEW_feature_x_r1=round-suggestion
  start_run feature/x --fix --work-dir "$W"
  assert_eq "$RUN/worktree" "$TREE"
  drive_to feature-x-r1-polish-commit
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$REVIEWS/01-feature-x-r1" DES-1 \
    status=queued
  assert_status 0
  advance
  next_step
  assert_stopped
  assert_line_starts "$(key REASON)" 'feature-x-r1-polish gate:'
  assert_contains "$(key REASON)" queued
  assert_contains "$(key NEXT)" "$TREE"
}

test_polish_child_that_never_ran_fails_and_retries() {
  new_repo
  REVIEW_feature_x_r1=round-suggestion
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-polish
  rec done
  assert_status 0
  assert_eq RESULT=failed "$stdout"
  next_step
  assert_eq feature-x-r1-polish "$STEP"
  assert_eq 2 "$(key ATTEMPT)"
}

# plan-2026-12-15.md T65
test_red_round_tests_go_to_two_triages_then_stop() {
  local attempt
  new_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-tests
  rec red
  assert_status 0
  for attempt in 1 2; do
    next_step
    assert_eq feature-x-r1-tests-triage "$STEP"
    assert_eq "$attempt" "$(key ATTEMPT)"
    assert_eq 'python3 -m unittest tests.test_sty' "$(keys TESTS)"
    assert_eq none "$(key PLAN_FILE)"
    rec red
    assert_status 0
  done
  next_step
  assert_stopped
  assert_eq 'python3 -m unittest tests.test_sty' "$(key DETAIL)"
}

# plan-2026-12-15.md T66
test_major_issue_in_the_final_check_stops_nothing() {
  new_repo
  REVIEW_feature_x_check=check-major
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_steps
  drive_to done
  assert_eq "$(printf '%s\n' final-suite final-suite-commit feature-x-check-review \
    feature-x-check-validate done)" "$(steps_after feature-x-r1-fixes-commit)"
  assert_eq '' "$(rows | awk '$2 == "stop"')"
}

# plan-2026-12-15.md T67
test_fix_batch() {
  local commits commit issues
  new_repo
  REVIEW_feature_x_r1=below-major
  REVIEW_feature_x_check=check-major
  start_run feature/x --fix --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" feature/x
  assert_word "$stdout" main
  assert_word "$stdout" "$(git -C "$PROJ" rev-parse --short "$MAIN")"
  assert_contains "$stdout" '`worktree/` on `feature/x`'
  assert_line_starts "$(section Reviews)" \
    '- [01-feature-x-r1](../01-feature-x-r1/status.md): 1 Suggestion, 1 Style; 2 confirmed'
  assert_line_starts "$(section Reviews)" \
    '- [02-feature-x-check](../02-feature-x-check/status.md): 1 Major; 1 confirmed'
  commits=$(git -C "$PROJ" rev-list "$TARGET..feature/x")
  [ -n "$commits" ] || fail "the run made no commit on feature/x"
  for commit in $commits; do
    assert_word "$(section Commits)" "$(git -C "$PROJ" rev-parse --short "$commit")"
  done
  issues=$(section 'Issues That Need You')
  assert_contains "$issues" 'DES-1 | Suggestion | awaiting-decision'
  assert_contains "$issues" 'STY-1 | Style | blocked'
  case $issues in *SEC-1*) fail "Issues That Need You names SEC-1: $issues" ;; esac
  assert_line_starts "$(section 'Final Check Issues')" '- SEC-1 | Major |'
  assert_contains "$(section 'Final Check Issues')" \
    "Run /code-skillset:fix-review $W/reviews/02-feature-x-check on \`feature/x\`."
  assert_contains "$(section 'Last Whole-Suite Run')" 'final-suite: ok'
  assert_contains "$(section Worktree)" Removed.
  assert_eq 'Nothing was pushed or merged.' "$(printf '%s\n' "$stdout" | tail -n 1)"
}

# plan-2026-12-15.md T68
test_completed_fix_run_frees_the_branch_and_a_run_in_place_removes_nothing() {
  local recorded listed commit file
  new_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to done
  run git -C "$PROJ" checkout -q feature/x
  assert_status 0
  recorded=$(awk -F ' *[|] *' '/^## / { exit } $5 ~ /^[0-9a-f]+$/ { print $5 }' "$LOG" | sort -u)
  [ -n "$recorded" ] || fail "the run log records no commit: $(rows)"
  listed=$(git -C "$PROJ" log --format=%H "$TARGET..feature/x")
  for commit in $recorded; do
    grep -q -x -F -e "$commit" <<< "$listed" ||
      fail "$(printf 'git log %s..feature/x lacks %s:\n%s' "$TARGET" "$commit" "$listed")"
  done
  for file in "$RUN/run.md" "$REVIEWS/01-feature-x-r1/report.md" \
    "$REVIEWS/02-feature-x-check/report.md"; do
    [ -f "$file" ] || fail "$file is missing"
  done

  fresh_repo
  git checkout -q feature/x
  start_run feature/x --fix --work-dir "$W"
  assert_eq "$PROJ" "$TREE"
  drive_to done
  assert_eq 1 "$(worktree_count)"
  assert_eq feature/x "$(git -C "$PROJ" symbolic-ref --short HEAD)"
  assert_eq '' "$(git -C "$PROJ" status --porcelain)"
  assert_eq "$(commit_of feature-x-r1-fixes-commit)" "$(git -C "$PROJ" rev-parse HEAD)"
  run_py batch "$LOG"
  assert_status 0
  assert_line_starts "$(section Worktree | awk 'NF { print; exit }')" None:
}

# plan-2026-12-15.md T69
test_triage_brief_covers_a_run_without_a_plan() {
  local brief=$REPO/shared-scripts/TRIAGE.md input
  input=$(blocks "$brief" | grep -E -e '^([-*+] )?`?PLAN_FILE`?') ||
    fail "TRIAGE.md has no PLAN_FILE input line"
  assert_contains "$input" none
  sentences "$brief" | grep -E -e 'PLAN_FILE`? is `?none' | grep -q -i 'existing test' ||
    fail "no sentence of TRIAGE.md says that every failing test is an existing test when PLAN_FILE is none"
}

# plan-2026-12-15.md T70
test_skill_states_its_contract() {
  local skill_md=$REPO/skills/run-review-flow/SKILL.md front hint text word kind
  front=$(awk 'NR == 1 && $0 == "---" { on = 1; next } on && $0 == "---" { exit } on' "$skill_md")
  grep -q -x -F 'disable-model-invocation: true' <<< "$front" ||
    fail "the frontmatter lacks disable-model-invocation: true"
  hint=$(grep '^argument-hint:' <<< "$front") || fail "the frontmatter has no argument-hint line"
  for word in '[target]' '[base]' --fix --work-dir --fetch; do
    assert_contains "$hint" "$word"
  done
  text=$(sentences "$skill_md")
  printf '%s\n' "$text" | grep -F 'MUST NOT' | grep -q -i order ||
    fail "no MUST NOT sentence of SKILL.md rules out choosing the order of steps"
  printf '%s\n' "$text" | grep -F 'MUST NOT' | grep -q -i 'source code' ||
    fail "no MUST NOT sentence of SKILL.md rules out reading source code"
  for kind in probe find-tests run-tests triage child commit; do
    grep -q -E -e "^[|][[:space:]]*\`?$kind\`?[[:space:]]*[|]" "$skill_md" ||
      fail "the KIND table of SKILL.md has no row for $kind"
  done
  assert_contains "$text" --folder
  assert_contains "$text" scratch
  grep -q -i root <<< "$text" || fail "SKILL.md does not name the repository root in the reviews folder order"
  printf '%s\n' "$text" | grep -F 'MUST NOT' | grep -i -E 'in[ -]place' | grep -q -i tree ||
    fail "no MUST NOT sentence of SKILL.md keeps the user from changing the tree of a run in place"
  printf '%s\n' "$text" | grep -i child | grep -i stop | grep -q -i -E 'rerun|re-run' ||
    fail "no sentence of SKILL.md tells the user to stop a running child before a rerun"
}

# From the file $2, prints the bullet that starts with $1 and its continuation lines.
rules_bullet() {
  awk -v p="$1" 'index($0, "- " p) == 1 { on = 1; print; next } on && /^  / { print; next } { on = 0 }' "$2"
}

# The two SKILL.md files copy these texts, and flow.RESULTS owns the results they name.
test_skill_files_agree_on_shared_step_kinds() {
  local run_md=$REPO/skills/run-review-flow/SKILL.md impl_md=$REPO/skills/implement-flow/SKILL.md
  local kind pattern a b
  for kind in run-tests child; do
    a=$(grep -F -e "| \`$kind\` |" "$run_md")
    b=$(grep -F -e "| \`$kind\` |" "$impl_md")
    [ -n "$a" ] || fail "the KIND table of run-review-flow lacks a $kind row"
    assert_eq "$a" "$b"
  done
  for kind in probe find-tests; do
    a=$(grep -F -e "| \`$kind\` |" "$run_md" | awk -F' [|] ' '{ print $NF }')
    b=$(grep -F -e "| \`$kind\` |" "$impl_md" | awk -F' [|] ' '{ print $NF }')
    [ -n "$a" ] || fail "the KIND table of run-review-flow lacks a $kind row"
    assert_eq "$a" "$b"
  done
  for pattern in 'You MUST take every step' 'Details reach `record`' 'When `run.py` exits 1 or 2'; do
    a=$(rules_bullet "$pattern" "$run_md")
    b=$(rules_bullet "$pattern" "$impl_md")
    [ -n "$a" ] || fail "the Rules of run-review-flow lack the bullet that starts: $pattern"
    assert_eq "$a" "$b"
  done
}

# plan-2026-12-15.md T71: the search patterns are built from two pieces, so that this test does not
# match itself.
test_docs_name_both_flows_and_no_old_name_remains() {
  local readme=$REPO/README.md slash='/imp' tick='`imp'
  awk 'index($0, "| `run-review-flow` |") == 1 { a = 1 } index($0, "| `implement-flow` |") == 1 { b = 1 }
    END { exit !(a && b) }' "$readme" ||
    fail "the README skills table lacks a row that starts with the run-review-flow or the implement-flow cell"
  awk -v RS= '{
      text = ""
      n = split($0, lines, "\n")
      for (i = 1; i <= n; i++) if (lines[i] !~ /^[|]/) text = text " " lines[i]
      if (tolower(text) ~ /python/ && index(text, "implement-flow") && index(text, "run-review-flow")) found = 1
    }
    END { exit !found }' "$readme" ||
    fail "no Python note of the README names both implement-flow and run-review-flow"
  sentences "$REPO/CLAUDE.md" | grep -F -e '-flow' | grep -q -F MUST ||
    fail "no sentence of CLAUDE.md states the -flow rule with MUST"
  run git -C "$REPO" grep -n -F -e "${slash}lement " -e "${tick}lement\`" -- . ':(exclude)tests/fixtures/'
  assert_eq '' "$stdout"
  assert_status 1
}

# plan-2026-12-29.md T17: the implement-flow half is in tests/test-implement-flow.sh.
test_each_review_prompt_holds_its_focus() {
  new_repo
  REVIEW_feature_x_r1=major-fixed
  REVIEW_feature_x_r2=major-fixed
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_prompts
  drive_to done
  assert_no_focus feature-x-r1-review
  assert_focus feature-x-r2-review
  assert_focus feature-x-r3-review
  assert_focus feature-x-check-review

  fresh_repo
  rm "$SANDBOX/prompts"
  start_run feature/x --work-dir "$W"
  drive_to done
  assert_no_focus feature-x-r1-review
}

test_batch_leaves_out_an_issue_the_user_skipped() {
  new_repo
  REVIEW_feature_x_r1=below-major
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-check-review
  run python3 "$REPO/skills/validate-review/scripts/triage.py" set "$REVIEWS/01-feature-x-r1" STY-1 \
    status=skipped 'reason=the user will not change it'
  assert_status 0
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq DES-1 "$(section 'Issues That Need You' | issue_ids)"
}

# plan-2026-12-29.md T19: the implement-flow half is in tests/test-implement-flow.sh.
test_undecided_issue_below_major_does_not_stop_the_loop() {
  new_repo
  REVIEW_feature_x_r1=undecided
  start_run feature/x --fix --work-dir "$W"
  drive_to done
  assert_eq '' "$(rows | awk '$2 == "stop"')"
  run_py batch "$LOG"
  assert_status 0
  assert_line_starts "$(section 'Issues That Need You')" \
    '- DES-1 | Suggestion | awaiting-decision | Two ranking helpers'
}

# plan-2026-12-29.md T20: the implement-flow half is in tests/test-implement-flow.sh.
test_unchecked_issue_alone_starts_a_polish_step() {
  new_repo
  REVIEW_feature_x_r1=unchecked
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-polish
  assert_contains "$(gate_row feature-x-r1)" 'READY: 1'
  advance
  assert_eq 'feature-x-r1-polish ok' "$(rows | grep '^feature-x-r1-polish ')"

  fresh_repo
  REVIEW_feature_x_r1=unchecked-left
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-polish
  assert_contains "$(gate_row feature-x-r1)" 'READY: 1'
  assert_child_fails_twice
}

# plan-2026-12-29.md T21: the implement-flow half is in tests/test-implement-flow.sh.
test_declined_major_issue_stops_nothing_and_reaches_the_batch() {
  new_repo
  REVIEW_feature_x_r1=declined-major
  start_run feature/x --fix --work-dir "$W"
  drive_to feature-x-r1-fixes-commit

  # The fixture's Reason line is hand-written, so triage.py writes it again. This happens before the
  # run completes, because run.py builds the batch at completion and batch only reprints it.
  local dir=$REVIEWS/01-feature-x-r1
  rewrite "$dir/fixes.md" sed -e 's/| declined |/| queued |/' -e '/^- Reason: /d'
  mkdir -p "$dir/returns"
  printf 'ID: STY-1\nSTATUS: declined\nFILES: none\nTESTS: none\nNEEDS: none\nNOTE: %s\n' \
    'The project guide asks for this form.' > "$dir/returns/STY-1.txt"
  run python3 "$REPO/skills/validate-review/scripts/triage.py" ingest "$dir"
  assert_status 0

  drive_to done
  assert_eq '' "$(rows | awk '$2 == "stop"')"
  run_py batch "$LOG"
  assert_status 0
  assert_declined 01-feature-x-r1/status.md
}

# plan-2026-12-29.md T22: the implement-flow half is in tests/test-implement-flow.sh.
test_batch_without_declined_issues_says_so_only_in_fix_mode() {
  new_repo
  start_run feature/x --fix --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq None. "$(section 'Declined Issues' | sed '/^$/d')"

  fresh_repo
  start_run feature/x --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_contains "$stdout" '### Issues That Need You'
  assert_lacks "$stdout" 'Declined Issues'
}

# plan-2026-12-29.md T23
test_review_only_batch_marks_an_unchecked_issue() {
  new_repo
  REVIEW_feature_x_r1=unchecked
  start_run feature/x --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  grep -q -x -F -e '- STY-1 | Style | unchecked | Long function' \
    <<< "$(section 'Issues That Need You')" ||
    fail "Issues That Need You lacks the unchecked line of STY-1: $stdout"
  assert_contains "$(section Reviews)" '1 unchecked'
}

# plan-2026-12-29.md T24: the tier review of implement-flow is in tests/test-implement-flow.sh.
test_conflicts_come_first_in_the_batch_the_summary_and_the_status_file() {
  local dir
  new_repo
  REVIEW_feature_x_r1=conflict-order
  start_run feature/x --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq 'LOG-2 LOG-1' "$(section 'Issues That Need You' | issue_ids)"
  dir=$REVIEWS/01-feature-x-r1
  run python3 "$REPO/skills/validate-review/scripts/triage.py" summary "$dir"
  assert_status 0
  assert_eq 'LOG-2 LOG-1' \
    "$(awk 'on { print $1 } /^Needs you:/ { on = 1 }' <<< "$stdout" | paste -s -d ' ' -)"
  assert_eq 'LOG-2 LOG-1' \
    "$(sed -n 's/^### \[\([A-Z]*-[0-9]*\)\].*/\1/p' "$dir/status.md" | paste -s -d ' ' -)"

  fresh_repo
  REVIEW_feature_x_r1=clean
  REVIEW_feature_x_check=check-order
  start_run feature/x --fix --work-dir "$W"
  drive_to done
  run_py batch "$LOG"
  assert_status 0
  assert_eq 'LOG-2 LOG-1' "$(section 'Final Check Issues' | issue_ids)"
}

# plan-2026-12-29.md T25: the implement-flow half is in tests/test-implement-flow.sh.
test_kill_between_any_two_commands_keeps_the_polish_of_an_unchecked_issue() {
  new_repo
  REVIEW_feature_x_r1=unchecked
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=collect_steps
  drive_to done
  mv "$SANDBOX/steps" "$SANDBOX/plain-steps"
  grep -q '^feature-x-r1-polish ' "$SANDBOX/plain-steps" || fail "the run has no polish step: $(rows)"

  fresh_repo
  start_run feature/x --fix --work-dir "$W"
  ON_STEP=resume_and_collect
  drive_to done
  assert_eq "$(cat "$SANDBOX/plain-steps")" "$(cat "$SANDBOX/steps")"
  assert_no_repeated_step
}

# Prints the description in the front matter of the skill file $1 on one line.
description_of() {
  awk '
    NR == 1 && $0 == "---" { front = 1; next }
    !front || $0 == "---" { exit }
    /^[a-z-]+:/ { on = /^description:/ }
    on { gsub(/[ \t]+/, " "); text = text " " $0 }
    END { print text }
  ' "$1"
}

# plan-2026-12-29.md T27
test_no_description_promises_that_every_issue_or_focus_is_covered() {
  local skill_md text rows
  for skill_md in "$REPO"/skills/*/SKILL.md; do
    text=$(description_of "$skill_md")
    assert_contains "$text" description:
    assert_no_promise "$skill_md" "$text"
  done
  rows=$(grep '^| `' "$REPO/README.md") || fail "the README has no skills table"
  assert_contains "$rows" '`run-review-flow`'
  assert_no_promise README.md "$rows"
}

# Fails when the text $2 of the file $1 holds a phrase that the skills do not keep.
assert_no_promise() {
  local phrase
  for phrase in 'every issue' 'each issue' 'six focuses'; do
    if grep -q -i -F -e "$phrase" <<< "$2"; then
      fail "$(printf '%s says "%s":\n%s' "$1" "$phrase" "$2")"
    fi
  done
}

test_start_from_a_deleted_folder_names_that_cause() {
  new_repo
  mkdir "$SANDBOX/removed"
  cd "$SANDBOX/removed"
  rmdir "$SANDBOX/removed"
  run_py start feature/x --work-dir reviews
  cd "$PROJ"
  [ "$status" -ne 0 ] || fail "start passed: $stdout"
  assert_contains "$stderr" 'No such file or directory'
  assert_lacks "$stdout$stderr" 'worktrees of /'
}

test_record_stops_when_the_reviews_folder_cannot_be_listed() {
  new_repo
  start_run feature/x --work-dir "$W"
  drive_to feature-x-r1-review
  fake_review
  save_log
  chmod a-r "$REVIEWS"
  rec done
  chmod u+r "$REVIEWS"
  [ "$status" -ne 0 ] || fail "record passed: $stdout"
  assert_log_unchanged
}
