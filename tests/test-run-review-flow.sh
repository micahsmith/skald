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

# Prints the lines of stdout under the heading "### $1", up to the next heading.
section() {
  printf '%s\n' "$stdout" | awk -v heading="### $1" '/^#/ { on = ($0 == heading); next } on'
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

# T33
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

# T34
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

# T35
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

# T36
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

# T37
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

# T38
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

# T39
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

# T40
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

# T41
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
  assert_eq "/code-skillset:validate-review $PROJ/scratch/reviews/01-feature-x-r1" "$(key PROMPT)"
}

# T42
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

# T43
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

# A value edited in the run log must pass the same prompt-safe check as `start`.
test_unsafe_text_in_the_run_log_is_refused_by_later_commands() {
  new_repo
  start_run feature/x --work-dir "$W"
  sed -i 's|`--work-dir [^`]*`|`--work-dir /tmp/a b;$(id)`|' "$LOG"
  run_py next "$LOG"
  assert_status 2
  assert_one_error
  assert_eq '' "$stdout"
}

# T44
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

# T45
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

# T46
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

# T47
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

# T48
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

# T49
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

# T50
test_run_review_flow_links_the_shared_files() {
  local dir=$REPO/skills/run-review-flow name
  for name in flow.py child.sh probe.sh probe_check.py; do
    assert_link_to "$dir/scripts/$name" "$REPO/shared-scripts/$name"
  done
  assert_link_to "$dir/scripts/triage.py" "$REPO/skills/validate-review/scripts/triage.py"
  assert_link_to "$dir/TRIAGE.md" "$REPO/shared-scripts/TRIAGE.md"
  [ -f "$RUN_PY" ] && [ ! -L "$RUN_PY" ] || fail "$RUN_PY is not a regular file"
}

# T51
test_run_script_parses_as_python_3_8_and_refuses_3_10() {
  run python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 8))' \
    "$RUN_PY"
  assert_status 0
  old_python
  PYTHONPATH="$SANDBOX/py310" run_py start --folder "$SANDBOX"
  assert_status 2
  assert_contains "$stderr" 3.11
}

# T52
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
}
