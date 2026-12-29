# Helpers for the tests of the review skills. A test file that sources this file sets TRIAGE to the
# path of a triage.py under $REPO.

VALIDATION_TABLE='| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |'

triage() {
  python3 "$REPO/$TRIAGE" "$@"
}

# Builds $SANDBOX/repo and cds into it. Its one commit holds a.sh to f.sh and a .gitignore that lists
# scratch/. Sets TARGET to the short sha of HEAD, D to the review directory, and ABS_D to its
# absolute path.
setup_repo() {
  git init -q "$SANDBOX/repo"
  cd "$SANDBOX/repo"
  echo 'scratch/' > .gitignore
  local name
  for name in a b c d e f; do echo "echo $name" > "$name.sh"; done
  git add .
  git commit -q -m one
  TARGET=$(git rev-parse --short=7 HEAD)
  D=scratch/reviews/01-t1
  ABS_D="$SANDBOX/repo/$D"
  mkdir -p "$D"
}

# Sets D and ABS_D to a review directory without a report. The first call builds the repository with
# setup_repo, and each later call adds the next review directory to it. A directory that has no
# report.md yet, such as the one that setup_repo makes, is used first.
new_review_dir() {
  if [ -d "$SANDBOX/repo" ]; then
    cd "$SANDBOX/repo"
    local n=1
    while printf -v D 'scratch/reviews/%02d-t1' "$n"; [ -e "$D/report.md" ]; do n=$((n + 1)); done
    ABS_D="$SANDBOX/repo/$D"
    mkdir -p "$D"
  else
    setup_repo
  fi
}

# Prints the report header. $TARGET sets the Target sha. $SPEC and $PLAN set the Spec and Plan
# values, and each defaults to none.
report_header() {
  printf '# Review: t1\n\n- **Date:** 2026-12-08\n- **Target:** `t1` at `%s`\n- **Base:** `main` (merge-base `%s`)\n- **Spec:** %s\n- **Plan:** %s\n' \
    "$TARGET" "$TARGET" "${SPEC:-none}" "${PLAN:-none}"
}

# Prints one issue per argument. Each argument is "<heading IDs>|<title>|<severity>[|<Location>]".
# The Location text may span several lines, and defaults to `a.sh:1` in backticks.
report_issues() {
  local issue ids title severity location
  for issue in "$@"; do
    IFS='|' read -r -d '' ids title severity location < <(printf '%s\0' "$issue")
    printf '\n### %s %s\n- **Severity:** %s\n- **Confidence:** High\n- **Location:** %s\n\n**Issue Statement:** x\n\n**Proposed Solution:** y\n' \
      "$ids" "$title" "$severity" "${location:-\`a.sh:1\`}"
  done
}

# Writes $D/report.md with the header and one issue per argument, as report_issues takes them.
write_report() {
  { report_header; printf '\n## Summary\n\nText.\n\n## Issues\n'; report_issues "$@"; } > "$D/report.md"
}

# Builds the next review directory with new_review_dir, and writes its report with one issue per
# argument, as report_issues takes them. When VALIDATION is set, it holds the rows and the entries of
# an existing validation.md, without the table header. Sets D and ABS_D. For a report that names a
# spec, call setup_repo and with_spec first.
review_with_issues() {
  new_review_dir
  write_report "$@"
  [ -z "${VALIDATION:-}" ] ||
    printf '%s\n%s\n' "$VALIDATION_TABLE" "$VALIDATION" > "$D/validation.md"
}

# Creates the spec beside the reviews folder, and names it in the header that write_report writes.
with_spec() {
  touch scratch/spec-2026-12-08.md
  SPEC='`../../spec-2026-12-08.md`'
}

# Writes $D/report.md with the 8 issues that the fix and status tests share.
write_fix_report() {
  write_report "[SEC-1]|README turns off certificate checks|Blocking" "[SEC-2]|Token in logs|Major" \
    "[LOG-1]|Logger drops levels|Major" "[LOG-2]|Log grows without bound|Major" \
    "[LOG-3]|Rotation loses lines|Major" "[DES-1]|Two copies of the retry limit|Suggestion" \
    "[DES-2]|Config read in two places|Suggestion" "[COM-1]|Long function|Style"
}

# Writes the validator return of ID $1 with verdict $2. Each further argument is one more line.
verdict() {
  local id=$1 verdict=$2
  shift 2
  { printf 'ID: %s\nVERDICT: %s\nREASON: r\n' "$id" "$verdict"; printf '%s\n' "$@"; } \
    > "$D/returns/$id.txt"
}

# Writes a confirmed return of ID $1 with judgment $2, risk $3, DEVIATES value $4, and footprint $5.
# Each further argument is one more line.
confirmed() {
  local id=$1 judgment=$2 risk=$3 deviates=$4 footprint=$5
  shift 5
  verdict "$id" confirmed "JUDGMENT: $judgment" "RISK: $risk" "FOOTPRINT: $footprint" \
    "DEVIATES: $deviates" "$@"
}

# Writes the fix report into a fresh repository, and validates its 8 issues. Skips the returns
# of the IDs given as arguments. With NO_SPEC set, the header names no spec.
validated_fix_report() {
  setup_repo
  validate_fix_report "$@"
}

# As validated_fix_report, in the repository that already exists.
validate_fix_report() {
  [ -n "${NO_SPEC:-}" ] || with_spec
  write_fix_report
  run triage validate "$D"
  assert_status 0
  printf 'ID: SEC-1\nVERDICT: rejected\nREASON: guarded at a.sh:3\n' > "$D/returns/SEC-1.txt"
  verdict SEC-2 unclear
  confirmed LOG-1 mechanical low no a.sh
  confirmed LOG-2 mechanical medium no b.sh
  confirmed LOG-3 mechanical high no c.sh
  confirmed DES-1 choice medium no d.sh 'OPTIONS:' '  A. a' '  B. b' 'RECOMMEND: B — r'
  verdict DES-2 confirmed-alt 'JUDGMENT: design' 'RISK: low' 'FOOTPRINT: e.sh' 'DEVIATES: no' \
    'FIX: use z'
  confirmed COM-1 mechanical low 'yes — spec §2 Goals' f.sh
  local id
  for id in "$@"; do rm "$D/returns/$id.txt"; done
  run triage ingest "$D"
  assert_status 0
}

# Builds a review directory whose report holds SEC-1 (Major), DES-1 (Suggestion), and ODD-1
# (Critical, an unknown severity that triage.py ranks as Major), and confirms each issue as
# mechanical with low risk. The directory has no fixes.md. Each call makes a directory with
# review_with_issues. Sets D and ABS_D.
validated_floor_report() {
  review_with_issues "[SEC-1]|Token in logs|Major" \
    "[DES-1]|Two copies of the retry limit|Suggestion" "[ODD-1]|Retry count overflows|Critical"
  mkdir -p "$D/returns"
  confirmed SEC-1 mechanical low no a.sh
  confirmed DES-1 mechanical low no b.sh
  confirmed ODD-1 mechanical low no c.sh
  run triage validate "$D"
  assert_status 0
}

# Validates the fix report, then runs fix with the arguments given, such as --auto.
fix_default() {
  validated_fix_report
  run triage fix "$D" "$@"
  assert_status 0
}

# Prints the line after the status.md heading whose first ID is $1.
line_of() {
  awk -v h="### [$1]" 'on { print; exit } index($0, h) == 1 { on = 1 }' "$D/status.md"
}
