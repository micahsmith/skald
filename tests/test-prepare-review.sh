# Tests for skills/deep-review/scripts/prepare-review.sh.

PREP="skills/deep-review/scripts/prepare-review.sh"

prep() {
  bash "$REPO/$PREP" --no-fetch "$@"
}

# Builds $SANDBOX/repo with one commit on main and one more on change/spec-flow, which is checked
# out. Sets W to the empty folder $SANDBOX/repo/work, and cds into the repository.
setup_repo() {
  # Keeps the temporary worktrees of the script inside the sandbox.
  export TMPDIR="$SANDBOX/tmp"
  mkdir "$TMPDIR"
  git init -q "$SANDBOX/repo"
  cd "$SANDBOX/repo"
  echo one > a.txt
  git add a.txt
  git commit -q -m one
  git checkout -q -b change/spec-flow
  echo two >> a.txt
  git commit -q -am two
  mkdir work
  W="$SANDBOX/repo/work"
}

# setup_repo, plus the branch feature, which starts at main and adds one commit that changes a.txt,
# and the branch next, which starts at feature and adds one commit that creates b.txt. A last commit
# on change/spec-flow adds feature/notes.txt, so the tree holds a folder named like the branch
# feature. change/spec-flow stays checked out.
setup_folder_branches() {
  setup_repo
  git checkout -q -b feature main
  echo three >> a.txt
  git commit -q -am three
  git checkout -q -b next
  echo b > b.txt
  git add b.txt
  git commit -q -m four
  git checkout -q change/spec-flow
  mkdir feature
  echo notes > feature/notes.txt
  git add feature/notes.txt
  git commit -q -m notes
}

# setup_repo, plus the review directories 01-a and 02-b, each with report.md, and the run folder
# run-07-b, which holds run.md and an empty logs folder. Sets REVIEWS to $W/reviews.
setup_run_folder() {
  setup_repo
  REVIEWS=$W/reviews
  mkdir -p "$REVIEWS/01-a" "$REVIEWS/02-b" "$REVIEWS/run-07-b/logs"
  echo a > "$REVIEWS/01-a/report.md"
  echo b > "$REVIEWS/02-b/report.md"
  echo '# Run: b' > "$REVIEWS/run-07-b/run.md"
}

# Prints the value of a KEY= line from the last run.
value() {
  printf '%s\n' "$stdout" | sed -n "s/^$1=//p"
}

# Prints the lines after the line "=== $1 ===" of the last run, up to the next line that starts with
# "===".
section() {
  printf '%s\n' "$stdout" | awk -v h="=== $1 ===" '$0 == h { on = 1; next } on && /^===/ { exit } on'
}

# Prints the report header section of the last run.
header() {
  section 'report header'
}

short() {
  git rev-parse --short=7 "$1"
}

assert_dir() {
  [ -d "$1" ] || fail "$1 is not a directory"
}

test_first_review_gets_01_and_branch_label() {
  setup_repo
  run prep --work-dir "$W"
  assert_status 0
  assert_dir "$W/reviews/01-change-spec-flow"
  assert_eq "$W/reviews/01-change-spec-flow" "$(value REVIEW_DIR)"
  assert_eq change-spec-flow "$(value LABEL)"
}

test_second_review_gets_02() {
  setup_repo
  run prep --work-dir "$W"
  assert_status 0
  run prep --work-dir "$W"
  assert_status 0
  case $(value REVIEW_DIR) in
    "$W/reviews/02-"*) ;;
    *) fail "expected a 02- directory, got $(value REVIEW_DIR)" ;;
  esac
}

test_claimed_number_is_skipped() {
  setup_repo
  mkdir -p "$W/reviews/01-a" "$W/reviews/02.claim"
  echo kept > "$W/reviews/01-a/report.md"
  run prep --work-dir "$W" --label b
  assert_status 0
  assert_dir "$W/reviews/03-b"
  assert_file_is "$W/reviews/01-a/report.md" "kept
"
  assert_eq "" "$(ls -A "$W/reviews/02.claim")"
}

test_numbers_08_and_09_give_10() {
  setup_repo
  mkdir -p "$W/reviews/08-a" "$W/reviews/09-b"
  run prep --work-dir "$W" --label c
  assert_status 0
  assert_dir "$W/reviews/10-c"
}

test_dated_document_does_not_shift_the_number() {
  setup_repo
  mkdir -p "$W/reviews"
  touch "$W/reviews/2025-03-01-design-review.md"
  run prep --work-dir "$W" --label d
  assert_status 0
  assert_dir "$W/reviews/01-d"
}

test_parallel_runs_get_distinct_numbers() {
  setup_repo
  pids=""
  for i in 1 2 3 4 5 6; do
    prep --work-dir "$W" --label "l$i" > "$SANDBOX/out$i" 2>&1 &
    pids="$pids $!"
  done
  for pid in $pids; do
    wait "$pid" || fail "a run exited non-zero: $(cat "$SANDBOX"/out*)"
  done
  names=$(ls "$W/reviews")
  assert_eq "01 02 03 04 05 06" "$(printf '%s\n' "$names" | cut -c1-2 | paste -s -d ' ' -)"
  case $names in
    *.claim*) fail "a claim was left behind: $names" ;;
  esac
}

test_base_scratch_uses_scratch_reviews() {
  setup_repo
  mkdir scratch
  echo scratch/ >> .git/info/exclude
  run prep --base "$SANDBOX/repo/scratch"
  assert_status 0
  assert_dir "$SANDBOX/repo/scratch/reviews/01-change-spec-flow"
  assert_eq none "$(value SPEC_PATH)"
  assert_contains "$(header)" '- **Spec:** none'
}

test_base_named_reviews_holds_dirs_directly() {
  setup_repo
  mkdir reviews
  run prep --base "$SANDBOX/repo/reviews"
  assert_status 0
  assert_dir "$SANDBOX/repo/reviews/01-change-spec-flow"
  assert_missing "$SANDBOX/repo/reviews/reviews"
}

test_caller_label_is_used() {
  setup_repo
  run prep --work-dir "$W" --label t1-implementation
  assert_status 0
  assert_dir "$W/reviews/01-t1-implementation"
  assert_eq '# Review: t1-implementation' "$(header | sed -n 1p)"
}

test_bare_commit_gets_sha_label() {
  setup_repo
  run prep --work-dir "$W" "$(git rev-parse HEAD)"
  assert_status 0
  assert_eq "sha-$(short HEAD)" "$(value LABEL)"
}

test_detached_head_gets_sha_label() {
  setup_repo
  git checkout -q --detach
  run prep --work-dir "$W"
  assert_status 0
  assert_eq "sha-$(short HEAD)" "$(value LABEL)"
  assert_contains "$(header)" "- **Target:** \`$(short HEAD)\` at \`$(short HEAD)\`"
}

test_branch_name_is_kebab_cased() {
  setup_repo
  git checkout -q -b Feature/Foo_Bar
  run prep --work-dir "$W"
  assert_status 0
  assert_eq feature-foo-bar "$(value LABEL)"
}

test_bad_label_creates_nothing() {
  setup_repo
  run prep --work-dir "$W" --label T1_impl
  assert_status 1
  assert_contains "$stderr" 'a-z, 0-9, and -'
  assert_missing "$W/reviews"
  assert_eq 1 "$(git worktree list | wc -l | tr -d ' ')"
}

test_header_has_the_fixed_shape() {
  setup_repo
  touch "$W/spec-2026-12-08.md"
  run prep --work-dir "$W"
  assert_status 0
  assert_eq "# Review: change-spec-flow

- **Date:** $(date +%F)
- **Target:** \`change/spec-flow\` at \`$(short HEAD)\`
- **Base:** \`main\` (merge-base \`$(short main)\`)
- **Spec:** \`../../spec-2026-12-08.md\`
- **Plan:** none" "$(header)"
}

test_header_is_read_by_triage() {
  setup_repo
  touch "$W/spec-2026-12-08.md" "$W/plan-2026-12-08.md"
  run prep --work-dir "$W"
  assert_status 0
  review_dir=$(value REVIEW_DIR)
  {
    header
    printf '\n## Summary\n\nText.\n\n## Issues\n\n### [DES-1] Title\n- **Severity:** Suggestion\n'
    printf -- '- **Confidence:** High\n- **Location:** `a.txt:1`\n\n**Issue Statement:** x\n\n**Proposed Solution:** y\n'
  } > "$review_dir/report.md"
  run python3 "$REPO/skills/validate-review/scripts/triage.py" validate "$review_dir"
  assert_status 0
  assert_contains "$stdout" "SPEC=$W/spec-2026-12-08.md"
  assert_contains "$stdout" "PLAN=$W/plan-2026-12-08.md"
}

# Checks that run.py's SPEC_LINE reads the Spec line of the real header and finds the path that
# SPEC_PATH names. The test parses run.py with ast because tests must not import the run scripts.
test_header_is_read_by_run_review_flow() {
  setup_repo
  touch "$W/spec-2026-12-08.md"
  run prep --work-dir "$W"
  assert_status 0
  review_dir=$(value REVIEW_DIR)
  pattern=$(python3 -I -B - "$REPO/skills/run-review-flow/scripts/run.py" <<'PY'
import ast, sys
for node in ast.parse(open(sys.argv[1]).read()).body:
    if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "SPEC_LINE":
        print(node.value.args[0].value)
PY
)
  [ -n "$pattern" ] || fail "run.py defines no SPEC_LINE"
  found=$(python3 -I -B - "$pattern" "$review_dir" "$(header)" <<'PY'
import os, re, sys
pattern, folder, header = sys.argv[1:4]
for line in header.splitlines():
    match = re.match(pattern, line)
    if match:
        print(os.path.normpath(os.path.join(os.path.realpath(folder), match.group(1))))
PY
)
  assert_eq "$(value SPEC_PATH)" "$found"
}

test_header_paths_resolve_from_a_worktree() {
  setup_repo
  touch "$W/spec-2026-12-08.md"
  run prep --work-dir "$W"
  assert_status 0
  review_dir=$(value REVIEW_DIR)
  spec=$(header | sed -n 's/^- \*\*Spec:\*\* `\(.*\)`$/\1/p')
  [ -n "$spec" ] || fail "the header names no spec path"
  git worktree add -q ../wt
  cd ../wt
  [ -f "$review_dir/$spec" ] || fail "$review_dir/$spec does not resolve from the worktree"
  case $(header) in
    *"$SANDBOX"*) fail "a header line holds the sandbox path" ;;
  esac
}

test_newest_dated_spec_wins() {
  setup_repo
  touch "$W/spec-2026-12-01.md" "$W/spec-2026-12-08.md" "$W/spec-2026-12-09-schemas.md"
  run prep --work-dir "$W"
  assert_status 0
  assert_contains "$(header)" '- **Spec:** `../../spec-2026-12-08.md`'
  assert_eq "$W/spec-2026-12-08.md" "$(value SPEC_PATH)"
}

test_passed_spec_wins() {
  setup_repo
  touch "$W/spec-2026-12-01.md" "$W/spec-2026-12-08.md" "$W/spec-2026-12-09-schemas.md"
  run prep --work-dir "$W" --spec "$W/spec-2026-12-01.md"
  assert_status 0
  assert_contains "$(header)" '- **Spec:** `../../spec-2026-12-01.md`'
}

test_no_spec_gives_none() {
  setup_repo
  run prep --work-dir "$W"
  assert_status 0
  assert_contains "$(header)" '- **Spec:** none'
  assert_contains "$(header)" '- **Plan:** none'
}

test_spec_none_skips_spec_discovery() {
  setup_repo
  touch "$W/spec-2026-12-08.md" "$W/plan-2026-12-08.md"
  run prep --work-dir "$W" --spec none
  assert_status 0
  assert_eq none "$(value SPEC_PATH)"
  assert_contains "$(header)" '- **Spec:** none'
  assert_contains "$(header)" '- **Plan:** `../../plan-2026-12-08.md`'
}

test_spec_alone_sets_the_work_dir() {
  setup_repo
  touch "$W/spec-2026-12-08.md" "$W/plan-2026-12-08.md"
  run prep --spec "$W/spec-2026-12-08.md"
  assert_status 0
  assert_dir "$W/reviews/01-change-spec-flow"
  assert_contains "$(header)" '- **Plan:** `../../plan-2026-12-08.md`'
}

test_spec_outside_the_work_dir_gets_a_relative_path() {
  setup_repo
  mkdir other
  touch other/spec-2026-12-08.md
  run prep --work-dir "$W" --spec other/spec-2026-12-08.md
  assert_status 0
  assert_contains "$(header)" '- **Spec:** `../../../other/spec-2026-12-08.md`'
}

test_missing_spec_file_fails() {
  setup_repo
  run prep --work-dir "$W" --spec "$W/nope.md"
  assert_status 1
  assert_contains "$stderr" "$W/nope.md"
  assert_missing "$W/reviews"
}

test_no_base_fails() {
  setup_repo
  run prep
  assert_status 1
  assert_contains "$stderr" --base
}

test_skill_names_the_keys_prep_prints() {
  setup_repo
  run prep --work-dir "$W"
  assert_status 0
  skill=$(cat "$REPO/skills/deep-review/SKILL.md")
  for key in LABEL REVIEW_DIR SPEC_PATH PLAN_PATH; do
    printf '%s\n' "$stdout" | grep -q "^$key=" || fail "prep printed no $key line"
    assert_contains "$skill" "$key"
  done
  assert_contains "$stdout" '=== report header ==='
  assert_contains "$skill" '=== report header ==='
}

# Fails unless the text $1 has a line equal to $2.
assert_line() {
  grep -q -x -F -e "$2" <<< "$1" || fail "$(printf 'expected the line %s in:\n%s' "$2" "$1")"
}

# plan-2026-12-15.md T6
test_floor_line_ends_the_header() {
  setup_repo
  run prep --work-dir "$W" --min-sev Major
  assert_status 0
  assert_eq '- **Floor:** Major' "$(header | tail -n 1)"
  run prep --work-dir "$W"
  assert_status 0
  if header | grep -q '^- \*\*Floor:\*\*'; then
    fail "$(printf 'the header without --min-sev has a Floor line:\n%s' "$(header)")"
  fi
}

# plan-2026-12-15.md T7
test_bad_floor_creates_no_review_dir() {
  setup_repo
  run prep --work-dir "$W" --min-sev major
  assert_status 1
  assert_contains "$stderr" ERROR:
  local severity
  for severity in Blocking Major Suggestion Style; do
    assert_contains "$stderr" "$severity"
  done
  assert_missing "$W/reviews"
}

# Compares flow.py's copies of the severities, the verdicts, and is_design_level with triage.py's.
# A ready verdict is one for which first_status returns a status other than the verdict. The test
# imports triage.py and parses flow.py with ast, because tests must not import flow.
test_rank_and_verdict_copies_agree() {
  local values names below floor
  values=$(python3 -I -B - "$REPO/skills/validate-review/scripts" "$REPO/shared-scripts/flow.py" <<'PY'
import ast, sys, types
sys.path.insert(0, sys.argv[1])
import triage
consts = {}
tree = ast.parse(open(sys.argv[2]).read())
for node in tree.body:
    if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") in ("SEVERITIES", "VERDICTS", "BELOW_MAJOR", "LOOP_FLOOR", "READY_VERDICTS", "READY_STATUSES", "SHOWN_AS_VERDICT", "NEEDS_USER"):
        consts[node.targets[0].id] = ast.literal_eval(node.value)
def row(verdict):
    return types.SimpleNamespace(cells={"verdict": verdict, "judgment": "mechanical",
                                        "risk": "low", "deviates": "no"})
copy = [n for n in tree.body if getattr(n, "name", "") == "is_design_level"]
flow = {}
exec(compile(ast.Module(body=copy, type_ignores=[]), sys.argv[2], "exec"), flow)
differs = [f"{d}/{j}" for d in ("yes", "no", "—") for j in ("mechanical", "choice", "design", "—")
           if flow["is_design_level"]({"Deviates": d, "Judgment": j})
           != triage.is_design_level(types.SimpleNamespace(cells={"deviates": d, "judgment": j}))]
ready = [v for v in triage.VERDICTS if triage.first_status(row(v), False)[0] != v]
shown_itself = [v for v in triage.VERDICTS if triage.shown_status(row(v), None) == v]
needs = [s for s in triage.STATUSES + triage.VERDICTS if s != "validated" and triage.needs_you(None, s)]
print("DIFFERS=" + " ".join(differs))
print("NAMES=" + " ".join(triage.SEVERITIES))
print("FLOWSEV=" + " ".join(consts["SEVERITIES"]))
print("FLOWVERDICTS=" + " ".join(consts["VERDICTS"]))
print("TRIVERDICTS=" + " ".join(triage.VERDICTS))
print("SHOWN=" + " ".join(consts["SHOWN_AS_VERDICT"]))
print("SHOWNTRIAGE=" + " ".join(shown_itself))
print("NEEDSFLOW=" + " ".join(sorted(consts["NEEDS_USER"])))
print("NEEDSTRIAGE=" + " ".join(sorted(set(needs))))
print("BELOW=" + " ".join(consts["BELOW_MAJOR"]))
print("FLOOR=" + consts["LOOP_FLOOR"])
print("READY=" + " ".join(ready))
print("FLOWREADY=" + " ".join(consts["READY_VERDICTS"]))
print("READYSHOWN=" + " ".join(dict.fromkeys(triage.shown_status(row(v), None) for v in ready)))
print("FLOWREADYSHOWN=" + " ".join(consts["READY_STATUSES"]))
PY
  )
  names=$(sed -n 's/^NAMES=//p' <<< "$values")
  below=$(sed -n 's/^BELOW=//p' <<< "$values")
  floor=$(sed -n 's/^FLOOR=//p' <<< "$values")
  assert_eq "$(sed -n 's/^DIFFERS=//p' <<< "$values")" ""
  assert_eq "$(sed -n 's/^FLOWSEV=//p' <<< "$values")" "$names"
  assert_eq "$(sed -n 's/^FLOWVERDICTS=//p' <<< "$values")" "$(sed -n 's/^TRIVERDICTS=//p' <<< "$values")"
  assert_eq "$(sed -n 's/^SHOWN=//p' <<< "$values")" "$(sed -n 's/^SHOWNTRIAGE=//p' <<< "$values")"
  assert_eq "$(sed -n 's/^NEEDSFLOW=//p' <<< "$values")" "$(sed -n 's/^NEEDSTRIAGE=//p' <<< "$values")"
  assert_eq "${names#* $floor }" "$below"
  assert_eq "$(sed -n 's/^FLOWREADY=//p' <<< "$values")" "$(sed -n 's/^READY=//p' <<< "$values")"
  assert_eq "$(sed -n 's/^FLOWREADYSHOWN=//p' <<< "$values")" "$(sed -n 's/^READYSHOWN=//p' <<< "$values")"
  setup_repo
  local severity
  for severity in $names; do
    run prep --work-dir "$W" --min-sev "$severity"
    assert_status 0
  done
}

# plan-2026-12-15.md T9
test_skill_states_the_floor_and_the_base() {
  local skill_md=$REPO/skills/deep-review/SKILL.md hint text
  hint=$(grep '^argument-hint:' "$skill_md") || fail "deep-review's SKILL.md has no argument-hint line"
  assert_contains "$hint" --min-sev
  assert_contains "$hint" --base
  grep -q -E -e '^[[:space:]]*([-*] |[|]).*--base <dir>' "$skill_md" ||
    fail "deep-review's SKILL.md has no caller option item for --base <dir>"
  grep -q -E -e '^[[:space:]]*([-*] |[|]).*--min-sev <severity>' "$skill_md" ||
    fail "deep-review's SKILL.md has no caller option item for --min-sev <severity>"
  text=$(sentences "$skill_md") || fail "cannot read $skill_md"
  printf '%s\n' "$text" | grep -E -e '`Reason` is ' | grep -q -F 'Below floor' ||
    fail "the reason list of deep-review's SKILL.md does not name Below floor"
  printf '%s\n' "$text" | grep -F 'below the floor' | grep -F 'Below floor' | grep -q -i doubt ||
    fail "no sentence of deep-review's SKILL.md drops a doubted candidate as Below floor"
  printf '%s\n' "$text" | grep -i sort | grep -q 'False.*Below floor' ||
    fail "no sort sentence of deep-review's SKILL.md names False before Below floor"
}

# plan-2026-12-15.md T10
test_branch_named_like_a_folder_works_as_target_and_base() {
  setup_folder_branches
  run prep --work-dir "$W" feature main
  assert_status 0
  assert_contains "$(section diffstat)" a.txt
  assert_line "$(section 'changed files (name-status)')" $'M\ta.txt'
  run prep --work-dir "$W" next feature
  assert_status 0
  assert_contains "$(section diffstat)" b.txt
  assert_line "$(section 'changed files (name-status)')" $'A\tb.txt'
}

# plan-2026-12-15.md T11
test_run_folder_changes_neither_numbering_nor_search() {
  setup_run_folder
  local search folder
  printf -v folder %q "$REVIEWS"
  search=$(awk '/^```/ { on = !on; next } on && index($0, "<folder>")' \
    "$REPO/shared-blocks/find-review-dir.md")
  [ -n "$search" ] || fail "shared-blocks/find-review-dir.md holds no search command"
  search=${search//<folder>/"$folder"}
  run bash -c "$search"
  assert_status 0
  assert_eq 02-b/report.md "$stdout"
  run prep --work-dir "$W"
  assert_status 0
  assert_eq "$W/reviews/03-change-spec-flow" "$(value REVIEW_DIR)"
}

# plan-2026-12-29.md T14
test_focus_line_names_the_categories_before_the_floor() {
  setup_repo
  run prep --work-dir "$W" --focus LOG+DES --min-sev Major
  assert_status 0
  assert_eq "$(printf '%s\n' '- **Focus:** LOG, DES' '- **Floor:** Major')" "$(header | tail -n 2)"
  run prep --work-dir "$W"
  assert_status 0
  if header | grep -q '^- \*\*Focus:\*\*'; then
    fail "$(printf 'the header without --focus has a Focus line:\n%s' "$(header)")"
  fi
}

# Runs the prep script with --focus $1, and checks that it stops with one ERROR line that names
# --focus, and creates no review directory.
assert_bad_focus() {
  run prep --work-dir "$W" --focus "$1"
  [ "$status" -eq 1 ] || fail "--focus '$1' exited $status. stderr: $stderr"
  local errors
  errors=$(printf '%s\n' "$stderr" | grep '^ERROR:') || fail "--focus '$1' printed no ERROR line"
  assert_eq 1 "$(printf '%s\n' "$errors" | wc -l | tr -d ' ')"
  assert_contains "$errors" --focus
  [ ! -d "$W/reviews" ] || assert_eq "" "$(ls -A "$W/reviews")"
}

# plan-2026-12-29.md T15
test_bad_focus_creates_no_review_dir() {
  setup_repo
  local list
  for list in '' LOG+FOO LOG+LOG LOG+ log; do assert_bad_focus "$list"; done
}

# added: extends plan-2026-12-29.md T15
test_focus_with_an_empty_element_or_a_comma_creates_no_review_dir() {
  setup_repo
  local list
  for list in +LOG LOG++DES LOG,DES; do assert_bad_focus "$list"; done
}

# Compares the prefixes in the Issue Format section of deep-review's SKILL.md with their copies in
# the argument hint, the prep script, triage.py, flow.py, and merge-review's SKILL.md. triage.py gives an unknown prefix the
# policy behavior, so a stale key would fail silently. FOCUS in flow.py MUST name every prefix that
# triage.py does not map to style or performance.
test_prefix_copies_agree() {
  local skill_md=$REPO/skills/deep-review/SKILL.md prefixes hint keys prefix focus focused
  local behavior matched
  prefixes=$(awk '/^## / { on = $0 == "## Issue Format" } on' "$skill_md" |
    sed -n 's/^- `\([A-Z]*\)` for .*/\1/p' | sort)
  [ -n "$prefixes" ] || fail "the Issue Format section of deep-review's SKILL.md lists no prefix"
  hint=$(sed -n 's/^argument-hint:.*\[--focus \([A-Z+]*\)\].*/\1/p' "$skill_md" | tr + '\n' | sort)
  assert_eq "$prefixes" "$hint"
  keys=$(python3 -I -B - "$REPO/skills/validate-review/scripts" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import triage
print("\n".join(triage.POLICY_OF_PREFIX))
PY
  )
  for prefix in $keys; do
    assert_line "$prefixes" "$prefix"
  done
  focus=$(python3 -I -B - "$REPO/shared-scripts/flow.py" <<'PY'
import ast, sys
for node in ast.parse(open(sys.argv[1]).read()).body:
    if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "FOCUS":
        print("\n".join(sorted(ast.literal_eval(node.value).split("+"))))
PY
  )
  focused=$(python3 -I -B - "$REPO/skills/validate-review/scripts" $prefixes <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import triage
print("\n".join(p for p in sys.argv[2:]
                if triage.POLICY_OF_PREFIX.get(p) not in ("style", "performance")))
PY
  )
  assert_eq "$focused" "$focus"
  # EXT is the prefix of merge-review's own issues, so the Issue Format section leaves it out.
  behavior=$( (grep -v -x -F -e "$keys" <<< "$prefixes"; echo EXT) | sort)
  matched=$(tr '\n' ' ' < "$REPO/skills/merge-review/SKILL.md" | tr -s ' ' |
    sed -n 's/.*MUST match only an issue that holds a \([^.]*\) ID\..*/\1/p' |
    tr -c 'A-Z' '\n' | sed '/^$/d' | sort)
  assert_eq "$behavior" "$matched"
  setup_repo
  for prefix in $prefixes; do
    run prep --work-dir "$W" --focus "$prefix"
    assert_status 0
  done
}
