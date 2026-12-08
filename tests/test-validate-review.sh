# Tests for the validate, ingest, and summary commands of skills/validate-review/scripts/triage.py.

# Keeps __pycache__ out of skills/, which the build copies to the dist branch.
export PYTHONDONTWRITEBYTECODE=1

TRIAGE="skills/validate-review/scripts/triage.py"
VALIDATOR="$REPO/skills/validate-review/VALIDATOR.md"
TABLE='| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |'

triage() {
  python3 "$REPO/$TRIAGE" "$@"
}

# Builds $SANDBOX/repo with one commit, whose .gitignore lists scratch/, and cds into it. Sets S and
# TARGET to the short sha of HEAD, D to the review directory, and ABS_D to its absolute path.
setup_repo() {
  git init -q "$SANDBOX/repo"
  cd "$SANDBOX/repo"
  echo 'scratch/' > .gitignore
  git add .gitignore
  git commit -q -m one
  S=$(git rev-parse --short=7 HEAD)
  TARGET=$S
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

write_default_report() {
  write_report "[SEC-1]|README turns off certificate checks|Blocking" \
    "[LOG-1] [LOG-2]|Logger drops levels|Major" "[LOG-3]|Log grows without bound|Major" \
    "[DES-1]|Two copies of the retry limit|Suggestion" "[STY-1]|Long function|Style"
}

# Sets up the repository and the default report, then runs validate.
validated_default() {
  setup_repo
  write_default_report
  run triage validate "$D"
  assert_status 0
}

# Creates the spec beside the reviews folder, and names it in the header that write_report writes.
with_spec() {
  touch scratch/spec-2026-12-08.md
  SPEC='`../../spec-2026-12-08.md`'
}

# Writes the return of ID $1 with verdict $2. For a confirmed verdict, $3 and $4 are the judgment
# and the risk. Each further argument is one more line.
write_return() {
  local id=$1 verdict=$2 judgment=${3:-} risk=${4:-} line
  shift 2
  [ "$#" -eq 0 ] || shift
  [ "$#" -eq 0 ] || shift
  {
    printf 'ID: %s\nVERDICT: %s\n' "$id" "$verdict"
    [ -z "$judgment" ] || printf 'JUDGMENT: %s\nRISK: %s\nFOOTPRINT: a.sh\n' "$judgment" "$risk"
    printf 'GROUP: none\nREASON: r\n'
    for line in "$@"; do printf '%s\n' "$line"; done
  } > "$D/returns/$id.txt"
}

row() {
  grep "^| $1 |" "$D/validation.md"
}

# Prints the entry of the row whose anchor is $1, without the blank line after it.
entry() {
  awk -v a="<a id=\"$1\"></a>" '$0 == a { on = 1 } on && $0 == "" { exit } on' "$D/validation.md"
}

test_validate_creates_one_open_row_per_issue() {
  validated_default
  assert_file_is "$D/validation.md" "$TABLE
| SEC-1 | README turns off certificate checks | Blocking | open | — | — | — | — |
| LOG-1, LOG-2 | Logger drops levels | Major | open | — | — | — | — |
| LOG-3 | Log grows without bound | Major | open | — | — | — | — |
| DES-1 | Two copies of the retry limit | Suggestion | open | — | — | — | — |
| STY-1 | Long function | Style | open | — | — | — | — |
"
  [ -d "$D/returns" ] || fail "no returns directory"
  assert_contains "$stdout" "RETURNS=$ABS_D/returns"
  assert_contains "$stdout" $'\nSPEC=none\nPLAN=none\n'
  assert_contains "$stdout" "Open: 5"
}

test_validate_twice_changes_nothing() {
  validated_default
  cp "$D/validation.md" "$SANDBOX/before.md"
  run triage validate "$D"
  assert_status 0
  cmp -s "$D/validation.md" "$SANDBOX/before.md" || fail "the second validate changed validation.md"
}

test_new_issue_gets_one_open_row() {
  validated_default
  write_return SEC-1 confirmed mechanical low
  run triage ingest "$D"
  assert_status 0
  cp "$D/validation.md" "$SANDBOX/before.md"
  report_issues "[EXT-1]|New|Major" >> "$D/report.md"
  run triage validate "$D"
  assert_status 0
  assert_file_is "$D/validation.md" "$(sed -n '1,7p' "$SANDBOX/before.md")
| EXT-1 | New | Major | open | — | — | — | — |
$(sed -n '8,$p' "$SANDBOX/before.md")
"
}

test_validate_records_a_leftover_return() {
  validated_default
  write_return SEC-1 confirmed mechanical low
  run triage validate "$D"
  assert_status 0
  assert_contains "$(row SEC-1)" "| confirmed |"
  assert_missing "$D/returns/SEC-1.txt"
  assert_contains "$stdout" "Open: 4"
}

test_validate_keeps_a_rejected_leftover_return() {
  validated_default
  write_return SEC-1 maybe
  run triage validate "$D"
  assert_status 3
  [ -f "$D/returns/SEC-1.txt" ] || fail "the rejected return was deleted"
  assert_contains "$(row SEC-1)" "| open |"
  assert_contains "$stdout" "Open: 5"
}

test_ingest_writes_row_and_anchored_entry() {
  validated_default
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: ./README.md:12-15\nGROUP: none\nREASON: README.md:14 turns the checks off.\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_eq '| SEC-1 | README turns off certificate checks | Blocking | confirmed | mechanical | low | — | `README.md` |' \
    "$(row SEC-1)"
  assert_eq '<a id="sec-1"></a>
### [SEC-1] README turns off certificate checks
- Evidence: README.md:14 turns the checks off.' "$(entry sec-1)"
  assert_missing "$D/returns/SEC-1.txt"
}

# Writes a confirmed choice return for LOG-1 whose RECOMMEND line is $1.
choice_return() {
  write_return LOG-1 confirmed choice medium 'OPTIONS:' '  A. Expire after a TTL.' \
    '  B. Cap with an LRU.' "RECOMMEND: $1"
}

test_choice_entry_has_options_and_recommend() {
  validated_default
  choice_return 'B — r'
  run triage ingest "$D"
  assert_status 0
  assert_eq '<a id="log-1"></a>
### [LOG-1] [LOG-2] Logger drops levels
- Evidence: r
- Options: (A) Expire after a TTL. (B) Cap with an LRU.
- Recommend: B — r' "$(entry log-1)"
}

test_recommend_without_an_option_letter_is_rejected() {
  validated_default
  cp "$D/validation.md" "$SANDBOX/before.md"
  choice_return 'the first one'
  run triage ingest "$D"
  assert_status 3
  assert_contains "$stderr" "RECOMMEND"
  [ -f "$D/returns/LOG-1.txt" ] || fail "the rejected return was deleted"
  cmp -s "$D/validation.md" "$SANDBOX/before.md" || fail "a rejected return changed validation.md"
}

# Validates the default report with a spec in its header, then ingests a confirmed DES-1 return.
# The verdict is $1, and each further argument is one more line of the return.
ingest_des1_with_spec() {
  setup_repo
  with_spec
  write_default_report
  run triage validate "$D"
  assert_status 0
  local verdict=$1
  shift
  write_return DES-1 "$verdict" mechanical low "$@"
  run triage ingest "$D"
}

test_deviation_is_required_when_a_spec_is_named() {
  ingest_des1_with_spec confirmed
  assert_status 3
  assert_contains "$stderr" "DEVIATES"
  [ -f "$D/returns/DES-1.txt" ] || fail "the rejected return was deleted"
  assert_contains "$(row DES-1)" "| open |"
}

test_deviation_yes_needs_a_citation() {
  ingest_des1_with_spec confirmed 'DEVIATES: yes'
  assert_status 3
  [ -f "$D/returns/DES-1.txt" ] || fail "the rejected return was deleted"
}

test_deviation_yes_is_recorded() {
  ingest_des1_with_spec confirmed-alt 'FIX: Keep one limit in src/retry.js.' \
    'DEVIATES: yes — spec §5 TD-3 fixes the limit'
  assert_status 0
  assert_eq '| DES-1 | Two copies of the retry limit | Suggestion | confirmed-alt | mechanical | low | yes | `a.sh` |' \
    "$(row DES-1)"
  assert_eq '<a id="des-1"></a>
### [DES-1] Two copies of the retry limit
- Evidence: r
- Fix: Keep one limit in src/retry.js.
- Deviates: yes — spec §5 TD-3 fixes the limit' "$(entry des-1)"
}

test_deviation_no_shows_no_entry_line() {
  ingest_des1_with_spec confirmed 'DEVIATES: no'
  assert_status 0
  assert_contains "$(row DES-1)" "| low | no | \`a.sh\` |"
  case $(entry des-1) in *Deviates*) fail "the entry has a Deviates line: $(entry des-1)" ;; esac
}

test_no_spec_or_plan_records_a_dash() {
  validated_default
  write_return DES-1 confirmed mechanical low 'DEVIATES: yes — x'
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(row DES-1)" "| low | — | \`a.sh\` |"
  case $(entry des-1) in *Deviates*) fail "the entry has a Deviates line: $(entry des-1)" ;; esac
}

test_rejected_row_has_dashes() {
  validated_default
  write_return STY-1 rejected
  run triage ingest "$D"
  assert_status 0
  assert_eq '| STY-1 | Long function | Style | rejected | — | — | — | — |' "$(row STY-1)"
}

test_validate_prints_absolute_spec_and_plan() {
  setup_repo
  with_spec
  touch scratch/plan-2026-12-08.md
  PLAN='`../../plan-2026-12-08.md`'
  write_default_report
  run triage validate "$D"
  assert_status 0
  assert_contains "$stdout" $'\n'"SPEC=$SANDBOX/repo/scratch/spec-2026-12-08.md"$'\n'
  assert_contains "$stdout" $'\n'"PLAN=$SANDBOX/repo/scratch/plan-2026-12-08.md"$'\n'
}

test_missing_named_spec_fails() {
  setup_repo
  SPEC='`../../spec-2026-12-08.md`'
  write_default_report
  run triage validate "$D"
  assert_status 1
  assert_contains "$stderr" "$SANDBOX/repo/scratch/spec-2026-12-08.md"
  assert_missing "$D/validation.md"
  assert_missing "$D/returns"
}

test_report_stays_byte_identical() {
  validated_default
  cp "$D/report.md" "$SANDBOX/report-before.md"
  write_return SEC-1 confirmed mechanical low
  write_return LOG-1 confirmed-alt design high 'FIX: z'
  write_return LOG-3 rejected
  write_return DES-1 unclear
  write_return STY-1 confirmed mechanical medium
  run triage ingest "$D"
  assert_status 0
  cmp -s "$D/report.md" "$SANDBOX/report-before.md" || fail "report.md changed"
  assert_eq "" "$(git status --porcelain)"
}

test_head_without_target_fails_and_writes_nothing() {
  setup_repo
  git checkout -q -b other
  echo x > x.txt
  git add x.txt
  git commit -q -m other
  TARGET=$(git rev-parse --short=7 HEAD)
  git checkout -q main
  write_default_report
  run triage validate "$D"
  assert_status 1
  assert_contains "$stderr" "$TARGET"
  assert_missing "$D/validation.md"
  assert_missing "$D/returns"
}

test_extra_commit_after_target_is_accepted() {
  setup_repo
  write_default_report
  echo x > x.txt
  git add x.txt
  git commit -q -m two
  run triage validate "$D"
  assert_status 0
}

test_old_format_report_fails() {
  setup_repo
  { printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n'; report_issues "[SEC-1]|First|Major"; } \
    > "$D/report.md"
  run triage validate "$D"
  assert_status 1
  assert_contains "$stderr" "deep-review"
  assert_missing "$D/validation.md"
  assert_missing "$D/returns"
}

test_report_without_issues_validates() {
  setup_repo
  write_report
  run triage validate "$D"
  assert_status 0
  assert_contains "$stdout" "Open: 0"
  run triage summary "$D"
  assert_status 0
  assert_file_is "$D/validation.md" "$TABLE
"
}

test_summary_counts_and_lists_decisions() {
  setup_repo
  with_spec
  write_report "[STY-1]|Long function|Style" "[LOG-10]|Ten|Major" "[DES-1]|Two limits|Suggestion" \
    "[LOG-2]|Two|Major" "[SEC-1]|Certs|Blocking" "[COM-1]|Old callers|Major" "[PERF-1]|Slow|Blocking"
  run triage validate "$D"
  assert_status 0
  write_return SEC-1 confirmed mechanical low 'DEVIATES: no'
  write_return LOG-10 confirmed mechanical high 'DEVIATES: no'
  write_return LOG-2 confirmed choice medium 'OPTIONS:' '  A. a' '  B. b' 'RECOMMEND: A — r' \
    'DEVIATES: no'
  write_return COM-1 confirmed-alt design low 'FIX: z' 'DEVIATES: no'
  write_return DES-1 confirmed mechanical low 'DEVIATES: yes — spec §2 Goals'
  write_return STY-1 unclear
  write_return PERF-1 rejected
  run triage ingest "$D"
  assert_status 0
  run triage summary "$D"
  assert_status 0
  assert_eq "Verdicts: 0 open, 4 confirmed, 1 confirmed-alt, 1 rejected, 1 unclear
Needs you:
COM-1 | Major | validated | Old callers
LOG-2 | Major | validated | Two
LOG-10 | Major | validated | Ten
DES-1 | Suggestion | validated | Two limits
STY-1 | Style | unclear | Long function" "$stdout"
}

test_summary_with_no_decisions_says_none() {
  validated_default
  write_return SEC-1 confirmed mechanical low
  run triage ingest "$D"
  assert_status 0
  run triage summary "$D"
  assert_status 0
  assert_eq "Verdicts: 4 open, 1 confirmed, 0 confirmed-alt, 0 rejected, 0 unclear
Needs you: none" "$stdout"
}

test_summary_without_validation_fails() {
  setup_repo
  write_default_report
  run triage summary "$D"
  assert_status 1
  assert_contains "$stderr" "validation.md"
}

test_ingest_ignores_a_verdict_for_a_validated_row() {
  validated_default
  write_return SEC-1 confirmed mechanical low
  run triage ingest "$D"
  assert_status 0
  local before
  before=$(row SEC-1)
  write_return SEC-1 rejected
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "SEC-1: ignored"
  assert_eq "$before" "$(row SEC-1)"
  assert_missing "$D/returns/SEC-1.txt"
}

test_skill_names_the_strings_validate_prints() {
  validated_default
  local skill key
  skill=$(cat "$REPO/skills/validate-review/SKILL.md")
  for key in RETURNS= SPEC= PLAN= Open:; do
    assert_contains "$stdout" "$key"
    assert_contains "$skill" "$key"
  done
}

# Ported from tests/test-triage.sh.

# Writes a report whose first issue holds the snippet on stdin, then a second issue after it, and
# validates it. Checks that the headings inside the snippet got no row.
write_snippet_report() {
  setup_repo
  {
    report_header
    printf '\n## Issues\n\n### [SEC-1] First\n- **Severity:** Major\n\n'
    cat
    printf '\n### [SEC-2] Second\n- **Severity:** Minor\n\n**Issue Statement:** x\n'
  } > "$D/report.md"
  run triage validate "$D"
  assert_status 0
  assert_file_is "$D/validation.md" "$TABLE
| SEC-1 | First | Major | open | — | — | — | — |
| SEC-2 | Second | Minor | open | — | — | — | — |
"
}

test_four_backtick_snippet_hides_inner_fences() {
  write_snippet_report <<'EOF2'
````markdown
```
### [FAKE-1] Not an issue
```
```
````
EOF2
}

test_tilde_snippet_hides_backtick_lines() {
  write_snippet_report <<'EOF2'
~~~markdown
```
# Heading in code
~~~
EOF2
}

test_diff_snippet_with_context_fences() {
  write_snippet_report <<'EOF2'
```diff
 ```
 text
+### [FAKE-2] Not an issue
 ```text
 more
```
EOF2
}

test_load_merged_heading_form_is_one_row() {
  setup_repo
  write_report "[SEC-1] [SEC-2]|Merged title|Major"
  run triage validate "$D"
  assert_status 0
  assert_contains "$(cat "$D/validation.md")" "| SEC-1, SEC-2 | Merged title | Major | open |"
}

# The heading is line 15 of the report that write_report writes.
assert_heading_rejected() {
  setup_repo
  write_report "$1|title|Major"
  run triage validate "$D"
  [ "$status" -ne 0 ] || fail "accepted the heading: $1"
  assert_contains "$stderr" "line 15"
  assert_missing "$D/validation.md"
}

test_load_rejects_comma_separated_heading() {
  assert_heading_rejected "[LOG-2, LOG-3]"
}

test_load_rejects_unspaced_heading() {
  assert_heading_rejected "[LOG-2][LOG-3]"
}

test_load_rejects_separator_before_second_id() {
  assert_heading_rejected "[LOG-3] / [COM-1]"
}

# Validates two issues, and ingests confirmed returns whose FOOTPRINT lines are $1 and $2.
ingest_footprints() {
  setup_repo
  write_report "[SEC-1]|First|Major" "[SEC-2]|Second|Major"
  run triage validate "$D"
  assert_status 0
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: %s\nREASON: r\n' "$1" \
    > "$D/returns/SEC-1.txt"
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: %s\nREASON: r\n' "$2" \
    > "$D/returns/SEC-2.txt"
  run triage ingest "$D"
}

test_footprint_spellings_load_as_one_path() {
  ingest_footprints 'src/a.js:40-52, test/a.test.js' './src/a.js'
  assert_status 0
  assert_contains "$(row SEC-1)" '| — | `src/a.js`, `test/a.test.js` |'
  assert_contains "$(row SEC-2)" '| — | `src/a.js` |'
}

test_absolute_footprint_path_is_rejected() {
  ingest_footprints '/repo/src/a.js' 'b.js'
  assert_status 3
  assert_contains "$stderr" "FOOTPRINT"
  assert_contains "$(row SEC-1)" "| open |"
  assert_contains "$(row SEC-2)" "| confirmed |"
  [ -f "$D/returns/SEC-1.txt" ] || fail "the rejected return was deleted"
  assert_missing "$D/returns/SEC-2.txt"
}

test_footprint_entry_with_whitespace_is_rejected() {
  ingest_footprints 'a.js and b.js' 'c.js'
  [ "$status" -ne 0 ] || fail "a FOOTPRINT entry with spaces was accepted"
}

test_unknown_key_in_a_return_is_rejected() {
  validated_default
  write_return SEC-1 confirmed mechanical low 'SCOPE: wide'
  run triage ingest "$D"
  [ "$status" -ne 0 ] || fail "a SCOPE: line was accepted"
  assert_contains "$stderr" "SCOPE"
}

test_prose_continuation_lines_are_not_keys() {
  validated_default
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: first part\n  Note: see a.sh:3, which says so; e.g. x: y\nmore text\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(entry sec-1)" "- Evidence: first part Note: see a.sh:3, which says so; e.g. x: y more text"
}

test_control_characters_are_removed_from_returns_and_stdin() {
  validated_default
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: choice\nRISK: low\nFOOTPRINT: a.sh\nREASON: bad\033[31m reason\nOPTIONS:\n  A. opt\033[2J one\n  B. two\nRECOMMEND: A\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  local esc=$'\033'
  case $stdout in *"$esc"*) fail "stdout holds an ESC byte" ;; esac
  case $(cat "$D/validation.md") in *"$esc"*) fail "validation.md holds an ESC byte" ;; esac
  assert_contains "$(cat "$D/validation.md")" "bad[31m reason"
}

test_ingest_handles_long_capital_run_quickly() {
  local limit
  limit=$(command -v timeout || command -v gtimeout) || {
    echo "skipped: needs timeout or gtimeout" >&2
    return 0
  }
  validated_default
  { printf 'ID: SEC-1 '
    head -c 100000 /dev/zero | tr '\0' 'A'
    printf '\nVERDICT: rejected\nREASON: r\n'; } > "$D/returns/SEC-1.txt"
  run "$limit" 5 python3 "$REPO/$TRIAGE" ingest "$D" SEC-1
  assert_status 0
}

test_ingest_with_one_id_leaves_other_returns_in_place() {
  validated_default
  write_return SEC-1 confirmed mechanical low
  write_return LOG-3 confirmed mechanical low
  run triage ingest "$D" SEC-1
  assert_status 0
  assert_contains "$(row SEC-1)" "| confirmed |"
  assert_contains "$(row LOG-3)" "| open |"
  assert_missing "$D/returns/SEC-1.txt"
  [ -f "$D/returns/LOG-3.txt" ] || fail "ingest removed a return file it was not asked for"
}

test_ingest_with_a_missing_name_fails() {
  validated_default
  run triage ingest "$D" SEC-1
  [ "$status" -ne 0 ] || fail "a missing return file was accepted"
  assert_contains "$stderr" "no return file"
}

test_ingest_rejects_a_name_with_a_path() {
  validated_default
  run triage ingest "$D" '../report'
  [ "$status" -ne 0 ] || fail "a path was accepted as a name"
}

test_unreadable_report_gives_clean_error() {
  [ "$(id -u)" -ne 0 ] || return 0
  setup_repo
  write_default_report
  chmod 000 "$D/report.md"
  run triage validate "$D"
  chmod 600 "$D/report.md"
  assert_status 1
  assert_contains "$stderr" "ERROR:"
  assert_contains "$stderr" "Check that the file is readable."
  case $stderr in *Traceback*) fail "traceback in stderr: $stderr" ;; esac
}

# The version check can run only if Python 3.9, which macOS ships, can parse the file.
test_triage_parses_under_python_3_9_grammar() {
  run python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9))' \
    "$REPO/$TRIAGE"
  assert_status 0
}

test_importing_triage_runs_no_command() {
  run python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import triage' "$(dirname "$REPO/$TRIAGE")"
  assert_status 0
  assert_eq "" "$stdout"
  assert_eq "" "$stderr"
}

assert_usage() {
  assert_status 2
  assert_contains "$stderr" "  validate "
  assert_contains "$stderr" "  ingest "
  assert_contains "$stderr" "  summary "
}

test_unknown_command_prints_usage() {
  validated_default
  run triage frob "$D"
  assert_usage
}

test_no_arguments_prints_usage() {
  run triage
  assert_usage
}

# Prints the keys of the first fenced block under "## Return Format" in file $1, one per line.
template_keys() {
  awk '/^## Return Format/ { on = 1 } on && /^```/ { if (inb) exit; inb = 1; next } inb && /^[A-Z]+:/ { sub(/:.*/, ""); print }' "$1"
}

# Prints the alternatives of template field $2 in file $1, one per line.
template_values() {
  awk -v k="$2" '/^## Return Format/ { on = 1 } on && index($0, k ": ") == 1 { sub(/^[A-Z]+: /, ""); n = split($0, a, " \\| "); for (i = 1; i <= n; i++) print a[i]; exit }' "$1"
}

test_return_format_keys_match_return_keys() {
  local accepted keys key
  accepted="$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import triage; print("\n".join(triage.RETURN_KEYS))' \
    "$(dirname "$REPO/$TRIAGE")" | sort)"
  [ -n "$accepted" ] || fail "could not read RETURN_KEYS from triage.py"
  keys="$(template_keys "$VALIDATOR" | sort -u)"
  [ -n "$keys" ] || fail "found no template keys"
  for key in $keys; do
    case $'\n'"$accepted"$'\n' in *$'\n'"$key"$'\n'*) ;; *) fail "RETURN_KEYS lacks $key from the template" ;; esac
  done
  for key in $accepted; do
    case $'\n'"$keys"$'\n' in *$'\n'"$key"$'\n'*) ;; *) fail "the template lacks $key" ;; esac
  done
  case $'\n'"$keys"$'\n' in *$'\nDEVIATES\n'*) ;; *) fail "the template lacks DEVIATES" ;; esac
}

# Removes validation.md and the returns directory, then runs validate again.
revalidate() {
  rm -rf "$D/validation.md" "$D/returns"
  run triage validate "$D"
  assert_status 0
}

test_template_verdict_judgment_and_risk_values_are_ingested() {
  local verdicts judgments risks deviations v j r
  verdicts="$(template_values "$VALIDATOR" VERDICT)"
  judgments="$(template_values "$VALIDATOR" JUDGMENT)"
  risks="$(template_values "$VALIDATOR" RISK)"
  deviations="$(template_values "$VALIDATOR" DEVIATES)"
  [ -n "$verdicts" ] && [ -n "$judgments" ] && [ -n "$risks" ] && [ -n "$deviations" ] ||
    fail "found no template values"
  validated_default
  for v in $verdicts; do
    revalidate
    write_return SEC-1 "$v" mechanical low 'FIX: use z'
    run triage ingest "$D"
    assert_status 0
  done
  for j in $judgments; do
    revalidate
    write_return SEC-1 confirmed "$j" low 'OPTIONS:' '  A. a' '  B. b' 'RECOMMEND: A — r'
    run triage ingest "$D"
    assert_status 0
  done
  for r in $risks; do
    revalidate
    write_return SEC-1 confirmed mechanical "$r"
    run triage ingest "$D"
    assert_status 0
  done
  with_spec
  write_default_report
  while IFS= read -r v; do
    revalidate
    write_return SEC-1 confirmed mechanical low "DEVIATES: $v"
    run triage ingest "$D"
    assert_status 0
  done <<< "$deviations"
}
