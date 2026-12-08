# Helpers for the tests of the review skills. A test file that sources this file sets TRIAGE to the
# path of a triage.py under $REPO.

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

# Prints the report header. $TARGET sets the Target sha. $SPEC and $PLAN set the Spec and Plan
# values, and each defaults to none.
report_header() {
  printf '# Review: t1\n\n- **Date:** 2026-12-08\n- **Target:** `t1` at `%s`\n- **Base:** `main` (merge-base `%s`)\n- **Spec:** %s\n- **Plan:** %s\n' \
    "$TARGET" "$TARGET" "${SPEC:-none}" "${PLAN:-none}"
}

# Prints one issue. Each argument is "<heading IDs>|<title>|<severity>".
report_issues() {
  local issue ids title severity
  for issue in "$@"; do
    IFS='|' read -r ids title severity <<< "$issue"
    printf '\n### %s %s\n- **Severity:** %s\n- **Confidence:** High\n- **Location:** `a.sh:1`\n\n**Issue Statement:** x\n\n**Proposed Solution:** y\n' \
      "$ids" "$title" "$severity"
  done
}

# Writes $D/report.md with the header and one issue per argument, as report_issues takes them.
write_report() {
  { report_header; printf '\n## Summary\n\nText.\n\n## Issues\n'; report_issues "$@"; } > "$D/report.md"
}

# Creates the spec beside the reviews folder, and names it in the header that write_report writes.
with_spec() {
  touch scratch/spec-2026-12-08.md
  SPEC='`../../spec-2026-12-08.md`'
}
