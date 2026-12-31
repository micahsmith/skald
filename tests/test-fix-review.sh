# Tests for the fix, set, start, ingest, and summary commands of triage.py, through the symlink in
# skills/fix-review/scripts.

TRIAGE="skills/fix-review/scripts/triage.py"
. "$REPO/tests/review-helpers.sh"
TABLE='| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |'

row() {
  grep "^| $1 |" "$D/fixes.md"
}

# Prints cell $2 of the row of ID $1, counted from 1.
cell() {
  row "$1" | awk -F' [|] ' -v n="$2" '{ sub(/^[|] /, "", $1); sub(/ [|]$/, "", $NF); print $n }'
}

status_of() {
  cell "$1" 5
}

# Prints "<ID> <status>" for each row of fixes.md.
statuses() {
  awk -F' [|] ' '/^[|] [A-Z]+-[0-9]/ { sub(/^[|] /, "", $1); print $1, $5 }' "$D/fixes.md"
}

# Prints the entry of fixes.md whose anchor is $1, without the blank line after it.
entry() {
  awk -v a="<a id=\"$1\"></a>" '$0 == a { on = 1 } on && $0 == "" { exit } on' "$D/fixes.md"
}

# Prints the first ID of each row that $stdout lists under label $1, joined by spaces.
part() {
  printf '%s\n' "$stdout" | awk -v label="$1" '
    $0 == label { on = 1; next }
    on && /^[A-Z][A-Za-z ]*:/ { exit }
    on && /^[|] / { split($0, f, " [|] "); sub(/^[|] /, "", f[1]); sub(/,.*/, "", f[1]); ids = ids (ids ? " " : "") f[1] }
    END { print ids }'
}

# Prints the files and folders under $D, and a checksum of each file.
snapshot() {
  (cd "$D" && find . -print | sort && find . -type f -exec cksum {} + | sort)
}

test_fix_without_validation_fails_cleanly() {
  setup_repo
  with_spec
  write_fix_report
  run triage fix "$D"
  assert_status 1
  assert_contains "$stderr" "validate-review"
  assert_missing "$D/fixes.md"
  assert_missing "$D/returns"
}

test_fix_with_an_open_row_fails_cleanly() {
  validated_fix_report LOG-3
  local before
  before=$(snapshot)
  run triage fix "$D"
  assert_status 1
  assert_contains "$stderr" "LOG-3"
  assert_contains "$stderr" "validate-review"
  assert_eq "$before" "$(snapshot)"
}

test_fix_with_an_issue_missing_from_validation_fails() {
  validated_fix_report
  report_issues "[EXT-1]|New|Major" >> "$D/report.md"
  local before
  before=$(snapshot)
  run triage fix "$D"
  assert_status 1
  assert_contains "$stderr" "EXT-1"
  assert_contains "$stderr" "validate-review"
  assert_eq "$before" "$(snapshot)"
}

test_first_statuses_interactive() {
  fix_default
  assert_file_is "$D/fixes.md" "$TABLE
| SEC-1 | README turns off certificate checks | Blocking | — | rejected | — | — |
| SEC-2 | Token in logs | Major | — | unclear | — | — |
| LOG-1 | Logger drops levels | Major | — | queued | \`a.sh\` | — |
| LOG-2 | Log grows without bound | Major | — | queued | \`b.sh\` | — |
| LOG-3 | Rotation loses lines | Major | — | awaiting-decision | \`c.sh\` | — |
| DES-1 | Two copies of the retry limit | Suggestion | — | awaiting-decision | \`d.sh\` | — |
| DES-2 | Config read in two places | Suggestion | — | awaiting-decision | \`e.sh\` | — |
| COM-1 | Long function | Style | — | awaiting-decision | \`f.sh\` | — |

<a id=\"sec-1\"></a>
### [SEC-1] README turns off certificate checks

<a id=\"sec-2\"></a>
### [SEC-2] Token in logs

<a id=\"log-1\"></a>
### [LOG-1] Logger drops levels

<a id=\"log-2\"></a>
### [LOG-2] Log grows without bound

<a id=\"log-3\"></a>
### [LOG-3] Rotation loses lines

<a id=\"des-1\"></a>
### [DES-1] Two copies of the retry limit

<a id=\"des-2\"></a>
### [DES-2] Config read in two places

<a id=\"com-1\"></a>
### [COM-1] Long function
"
  [ -d "$D/returns" ] || fail "no returns directory"
}

test_first_statuses_auto() {
  fix_default --auto
  assert_eq "SEC-1 rejected
SEC-2 unclear
LOG-1 queued
LOG-2 queued
LOG-3 queued
DES-1 queued
DES-2 awaiting-decision
COM-1 awaiting-decision" "$(statuses)"
  assert_eq '| DES-1 | Two copies of the retry limit | Suggestion | auto: B | queued | `d.sh` | — |' \
    "$(row DES-1)"
  assert_eq '<a id="des-1"></a>
### [DES-1] Two copies of the retry limit
- Decision: auto: B (recommended)' "$(entry des-1)"
  assert_eq "—" "$(cell LOG-3 4)"
}

test_leave_choices_keeps_a_choice_for_the_user() {
  fix_default --auto --leave-choices
  assert_eq '| DES-1 | Two copies of the retry limit | Suggestion | — | awaiting-decision | `d.sh` | — |' \
    "$(row DES-1)"
  assert_eq "LOG-1 queued
LOG-2 queued
LOG-3 queued" "$(statuses | grep ' queued$')"
}

test_dash_deviation_reads_as_no() {
  NO_SPEC=1 validated_fix_report
  assert_contains "$(grep '^| LOG-3 |' "$D/validation.md")" "| high | — |"
  cp -R "$D" scratch/reviews/02-copy
  run triage fix "$D"
  assert_status 0
  assert_eq awaiting-decision "$(status_of LOG-3)"
  assert_eq LOG-3 "$(part Approvals:)"
  assert_eq DES-2 "$(part Discuss:)"
  run triage fix scratch/reviews/02-copy --auto
  assert_status 0
  assert_eq queued "$(D=scratch/reviews/02-copy status_of LOG-3)"
}

test_fix_prints_absolute_spec_and_plan_paths() {
  validated_fix_report
  run triage fix "$D"
  assert_status 0
  assert_eq "SPEC=$SANDBOX/repo/scratch/spec-2026-12-08.md
PLAN=none" "$(printf '%s\n' "$stdout" | sed -n 2,3p)"
}

test_fix_with_a_missing_named_spec_writes_nothing() {
  validated_fix_report
  rm scratch/spec-2026-12-08.md
  local before
  before=$(snapshot)
  run triage fix "$D"
  assert_status 1
  assert_contains "$stderr" "$SANDBOX/repo/scratch/spec-2026-12-08.md"
  assert_eq "$before" "$(snapshot)"
}

test_parts_hold_exactly_the_documented_rows() {
  fix_default
  run triage set "$D" LOG-2 status=blocked reason=x
  assert_status 0
  run triage fix "$D"
  assert_status 0
  assert_eq "RETURNS=$ABS_D/returns" "$(printf '%s\n' "$stdout" | sed -n 1p)"
  assert_eq "Approvals:
Choices:
Not Fixed:
Discuss:
Queued:
Done: 0 fixed, 0 skipped." "$(printf '%s\n' "$stdout" | grep -E '^[A-Z][A-Za-z ]*:')"
  assert_eq LOG-3 "$(part Approvals:)"
  assert_eq DES-1 "$(part Choices:)"
  assert_eq "SEC-1 SEC-2 LOG-2" "$(part 'Not Fixed:')"
  assert_eq "DES-2 COM-1" "$(part Discuss:)"
  assert_eq LOG-1 "$(part Queued:)"
  assert_contains "$stdout" $'\nNot Fixed:\n| SEC-1 | README turns off certificate checks | Blocking | — | rejected | — | — |\n'
}

test_fix_prints_a_group_line_under_a_grouped_row() {
  write_issues SEC-1 SEC-2 SEC-3
  validate_issue SEC-1 a.sh 'SEC-3, SEC-2'
  validate_issue SEC-2 b.sh
  validate_issue SEC-3 c.sh
  ingest_validations
  assert_contains "$stdout" $'| SEC-1 | Title | Minor | — | queued | `a.sh` | — |\n  group: SEC-3, SEC-2\n| SEC-2 |'
  [ "$(printf '%s\n' "$stdout" | grep -c 'group:')" -eq 1 ] || fail "expected one group: line: $stdout"
}

test_fix_counts_fixed_and_skipped_rows() {
  fixed_once
  run triage set "$D" LOG-2 status=skipped reason=r
  assert_status 0
  run triage fix "$D"
  assert_status 0
  assert_eq "Done: 1 fixed, 1 skipped." "$(printf '%s\n' "$stdout" | tail -n 1)"
  case $stdout in *"| LOG-1 |"* | *"| LOG-2 |"*) fail "fix listed a fixed or skipped row: $stdout" ;; esac
}

test_fix_twice_changes_nothing() {
  fix_default
  cp "$D/fixes.md" "$SANDBOX/before.md"
  run triage fix "$D"
  assert_status 0
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "the second fix changed fixes.md"
}

test_override_of_not_fixed_queues_the_row() {
  fix_default
  run triage set "$D" SEC-1 status=queued decision=- <<'EOF2'
User overrode the rejection.
EOF2
  assert_status 0
  assert_eq '| SEC-1 | README turns off certificate checks | Blocking | User overrode the rejection. | queued | — | — |' \
    "$(row SEC-1)"
  assert_eq '<a id="sec-1"></a>
### [SEC-1] README turns off certificate checks
- Decision: User overrode the rejection.' "$(entry sec-1)"
}

test_decision_escapes_pipes_in_the_cell_only() {
  fix_default
  run triage set "$D" DES-1 status=queued decision=- <<'EOF2'
User chose A (TTL | LRU).
EOF2
  assert_status 0
  assert_eq 'User chose A (TTL \| LRU).' "$(cell DES-1 4)"
  assert_contains "$(entry des-1)" "- Decision: User chose A (TTL | LRU)."
}

test_skipping_needs_a_reason() {
  fix_default
  cp "$D/fixes.md" "$SANDBOX/before.md"
  run triage set "$D" DES-2 status=skipped
  assert_status 1
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected set changed fixes.md"
  run triage set "$D" DES-2 status=skipped reason=- <<'EOF2'
The user keeps both reads.
EOF2
  assert_status 0
  assert_eq skipped "$(status_of DES-2)"
  assert_eq '<a id="des-2"></a>
### [DES-2] Config read in two places
- Reason: The user keeps both reads.' "$(entry des-2)"
}

test_existing_rows_keep_their_status() {
  fix_default
  run triage set "$D" LOG-3 status=queued decision=- <<'EOF2'
User approved.
EOF2
  assert_status 0
  run triage fix "$D" --auto
  assert_status 0
  assert_eq queued "$(status_of LOG-3)"
  assert_eq awaiting-decision "$(status_of DES-1)"
  assert_eq "—" "$(cell DES-1 4)"
}

test_new_validated_issue_gets_a_row() {
  fix_default
  report_issues "[EXT-1]|New|Major" >> "$D/report.md"
  run triage validate "$D"
  assert_status 0
  confirmed EXT-1 mechanical low no a.sh
  run triage ingest "$D"
  assert_status 0
  cp "$D/fixes.md" "$SANDBOX/before.md"
  run triage fix "$D"
  assert_status 0
  assert_file_is "$D/fixes.md" "$(sed -n '1,10p' "$SANDBOX/before.md")
| EXT-1 | New | Major | — | queued | \`a.sh\` | — |
$(sed -n '11,$p' "$SANDBOX/before.md")

<a id=\"ext-1\"></a>
### [EXT-1] New
"
}

test_stale_in_progress_row_returns_to_queued() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  assert_eq in-progress "$(status_of LOG-1)"
  assert_eq in-progress "$(status_of LOG-2)"
  run triage fix "$D"
  assert_status 0
  assert_eq queued "$(status_of LOG-1)"
  assert_eq queued "$(status_of LOG-2)"
  assert_eq "—" "$(cell LOG-1 7)"
  assert_eq "—" "$(cell LOG-2 7)"
}

test_stale_row_with_dirty_footprint_gets_partial_note() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  echo 'echo partial' >> a.sh
  run triage fix "$D"
  assert_status 0
  assert_eq queued "$(status_of LOG-1)"
  assert_eq "Partial fix may exist." "$(cell LOG-1 7)"
  assert_eq "—" "$(cell LOG-2 7)"
  run triage start "$D" 4
  assert_status 0
  assert_contains "$stdout" "  LOG-1
    files: \`a.sh\`
    note: Partial fix may exist."
}

# Commits link.sh, a symlink to a.sh.
commit_link() {
  ln -s a.sh link.sh
  git add link.sh
  git commit -q -m link
}

test_stale_row_edited_through_a_link_gets_partial_note() {
  write_issues SEC-1
  commit_link
  validate_issue SEC-1 link.sh
  ingest_validations
  start_free 4
  echo 'echo partial' >> link.sh
  run triage fix "$D"
  assert_status 0
  assert_eq "Partial fix may exist." "$(cell SEC-1 7)"
}

test_stale_rows_on_both_sides_of_a_staged_rename_get_partial_note() {
  write_issues SEC-1 SEC-2 LOG-1
  validate_issue SEC-1 a.sh
  validate_issue SEC-2 moved.sh
  validate_issue LOG-1 b.sh
  ingest_validations
  start_free 4
  git mv a.sh moved.sh
  run triage fix "$D"
  assert_status 0
  assert_eq "Partial fix may exist." "$(cell SEC-1 7)"
  assert_eq "Partial fix may exist." "$(cell SEC-2 7)"
  assert_eq "—" "$(cell LOG-1 7)"
}

test_stale_row_with_a_folder_footprint_gets_partial_note() {
  write_issues SEC-1 SEC-2 LOG-1
  validate_issue SEC-1 lib
  validate_issue SEC-2 li
  validate_issue LOG-1 lib/deep/new.sh
  ingest_validations
  start_free 4
  mkdir -p lib/deep li
  echo 'echo partial' > lib/deep/new.sh
  run triage fix "$D"
  assert_status 0
  assert_eq "Partial fix may exist." "$(cell SEC-1 7)"
  assert_eq "—" "$(cell SEC-2 7)"
  assert_eq "Partial fix may exist." "$(cell LOG-1 7)"
}

test_failed_git_status_gives_every_stale_row_the_partial_note() {
  write_queued_issues SEC-1 SEC-2
  start_free 4
  echo garbage > .git/index
  run triage fix "$D"
  assert_status 0
  assert_eq "Partial fix may exist." "$(cell SEC-1 7)"
  assert_eq "Partial fix may exist." "$(cell SEC-2 7)"
}

test_fix_records_a_leftover_return_before_resetting_stale_rows() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  echo 'echo fixed' >> a.sh
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' > "$D/returns/LOG-1.txt"
  run triage fix "$D"
  assert_status 0
  assert_eq fixed "$(status_of LOG-1)"
  assert_eq "—" "$(cell LOG-1 7)"
  assert_eq queued "$(status_of LOG-2)"
  assert_missing "$D/returns/LOG-1.txt"
}

test_fix_keeps_a_rejected_leftover_return() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  printf 'ID: LOG-1\nSTATUS: done\nNOTE: x\n' > "$D/returns/LOG-1.txt"
  run triage fix "$D"
  assert_status 3
  [ -f "$D/returns/LOG-1.txt" ] || fail "the rejected return was deleted"
  assert_eq queued "$(status_of LOG-1)"
}

# Writes the blocked fixer return of ID $1, with NEEDS $2, TESTS $3, and NOTE $4.
blocked_return() {
  printf 'ID: %s\nSTATUS: blocked\nFILES: none\nTESTS: %s\nNEEDS: %s\nNOTE: %s\n' "$1" "$3" "$2" "$4" \
    > "$D/returns/$1.txt"
}

test_first_blocked_return_queues_one_retry() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  blocked_return LOG-1 none 'not run' 'first stuck'
  run triage ingest "$D"
  assert_status 0
  assert_eq queued "$(status_of LOG-1)"
  assert_eq "Retry after a blocked return. The first fixer wrote: first stuck" "$(cell LOG-1 7)"
  run triage start "$D" 4
  assert_status 0
  assert_contains "$stdout" "UNIT LOG-1
  return: $ABS_D/returns/LOG-1.txt
  model: session default"
  assert_contains "$stdout" "    first fixer: first stuck"
  blocked_return LOG-1 none 'not run' 'second stuck'
  run triage ingest "$D"
  assert_status 0
  assert_eq blocked "$(status_of LOG-1)"
  assert_eq '<a id="log-1"></a>
### [LOG-1] Logger drops levels
- Reason: second stuck' "$(entry log-1)"
}

test_fixed_return_records_changes() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  cp "$D/report.md" "$SANDBOX/report.md"
  cp "$D/validation.md" "$SANDBOX/validation.md"
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh, t/a.test.sh\nTESTS: t — passed\nNEEDS: none\nNOTE: Fixed the level list in a.sh.\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_eq '| LOG-1 | Logger drops levels | Major | — | fixed | `a.sh`, `t/a.test.sh` | — |' "$(row LOG-1)"
  assert_eq '<a id="log-1"></a>
### [LOG-1] Logger drops levels
- Changed: `a.sh`, `t/a.test.sh`
- Tests: t — passed
- Note: Fixed the level list in a.sh.' "$(entry log-1)"
  cmp -s "$D/report.md" "$SANDBOX/report.md" || fail "report.md changed"
  cmp -s "$D/validation.md" "$SANDBOX/validation.md" || fail "validation.md changed"
}

test_start_prints_decision_and_alt_fix() {
  fix_default --auto
  run triage set "$D" DES-2 status=queued decision=- <<'EOF2'
User approved.
EOF2
  assert_status 0
  run triage start "$D" 8
  assert_status 0
  assert_contains "$stdout" "  DES-1
    files: \`d.sh\`
    note: —
    decision: auto: B
"
  assert_contains "$stdout" "  DES-2
    files: \`e.sh\`
    note: —
    decision: User approved.
    fix: use z
"
}

test_fix_checks_ancestry() {
  setup_repo
  git checkout -q -b other
  echo x > x.txt
  git add x.txt
  git commit -q -m other
  TARGET=$(git rev-parse --short=7 HEAD)
  validate_fix_report
  git checkout -q main
  run triage fix "$D"
  assert_status 1
  assert_contains "$stderr" "$TARGET"
  assert_missing "$D/fixes.md"
}

test_summary_lists_needs_you_with_severity() {
  fix_default --auto
  run triage summary "$D"
  assert_status 0
  assert_eq "Verdicts: 0 open, 5 confirmed, 1 confirmed-alt, 1 rejected, 1 unclear, 0 unchecked
Statuses: 4 queued, 2 awaiting-decision, 1 rejected, 1 unclear
Needs you:
DES-2 | Suggestion | awaiting-decision | Config read in two places
COM-1 | Style | awaiting-decision | Long function
SEC-2 | Major | unclear | Token in logs" "$stdout"
}

test_skill_names_the_strings_fix_prints() {
  local skill out key
  skill=$(cat "$REPO/skills/fix-review/SKILL.md")
  fix_default
  out=$stdout
  run triage set "$D" DES-2 status=queued decision=- <<<'User approved.'
  assert_status 0
  run triage start "$D" 8
  assert_status 0
  out="$out$stdout"
  blocked_return LOG-1 none 'not run' stuck
  blocked_return LOG-2 'b.sh, a.sh' 'not run' 'needs a.sh'
  run triage ingest "$D"
  assert_status 0
  run triage start "$D" 1
  assert_status 0
  out="$out$stdout"
  run triage start "$D" 1
  assert_status 0
  out="$out$stdout"
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  run triage start "$D" 1
  assert_status 0
  run triage start "$D" 1
  assert_status 0
  out="$out$stdout"
  for key in RETURNS= SPEC= PLAN= Approvals: Choices: 'Not Fixed:' Discuss: Queued: return: model: files: \
    decision: note: fix: 'No queued rows.' 'No queued unit can start'; do
    assert_contains "$out" "$key"
    assert_contains "$skill" "$key"
  done
  for key in 'session default' mid-size; do
    assert_contains "$out" "$key"
    assert_contains "$skill" "\`$key\`"
  done
}

test_set_note_from_stdin_is_literal() {
  fix_default
  run triage set "$D" LOG-1 status=queued note=- <<'EOF2'
Run `touch "$SANDBOX/pwned"` and $(touch "$SANDBOX/pwned2") first.
EOF2
  assert_status 0
  assert_contains "$(row LOG-1)" \
    '| queued | `a.sh` | Run `touch "$SANDBOX/pwned"` and $(touch "$SANDBOX/pwned2") first. |'
  assert_missing "$SANDBOX/pwned"
  assert_missing "$SANDBOX/pwned2"
}

test_set_reason_from_stdin_is_literal() {
  fix_default
  run triage set "$D" LOG-1 status=skipped reason=- <<'EOF2'
The user keeps `./run.sh` as is.
EOF2
  assert_status 0
  assert_contains "$(entry log-1)" '- Reason: The user keeps `./run.sh` as is.'
}

test_set_rejects_two_stdin_values() {
  fix_default
  cp "$D/fixes.md" "$SANDBOX/before.md"
  run triage set "$D" LOG-1 status=skipped note=- reason=- <<<'text'
  [ "$status" -ne 0 ] || fail "expected failure when both note and reason read stdin"
  run triage set "$D" LOG-1 status=queued decision=- note+=- <<<'text'
  [ "$status" -ne 0 ] || fail "expected failure when both decision and note+ read stdin"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected set changed fixes.md"
}

test_set_flattens_multiline_stdin() {
  fix_default
  run triage set "$D" LOG-2 status=skipped reason=- <<'EOF2'
a

b
EOF2
  assert_status 0
  assert_contains "$(entry log-2)" "- Reason: a b"
}

test_set_note_escapes_every_pipe() {
  fix_default
  run triage set "$D" LOG-1 note=- <<'EOF2'
a|b||c and |lead and trail| and none
EOF2
  assert_status 0
  assert_contains "$(row LOG-1)" '| queued | `a.sh` | a\|b\|\|c and \|lead and trail\| and none |'
}

test_note_append_keeps_escaped_pipe_single() {
  fix_default
  run triage set "$D" LOG-1 status=queued note=- <<'EOF2'
User chose A (TTL | LRU).
EOF2
  assert_status 0
  run triage set "$D" LOG-1 status=queued note+=- <<'EOF2'
Partial fix may exist.
EOF2
  assert_status 0
  assert_contains "$(row LOG-1)" '| queued | `a.sh` | User chose A (TTL \| LRU). Partial fix may exist. |'
}

test_note_append_replaces_placeholder() {
  fix_default
  run triage set "$D" LOG-1 note+="Partial fix may exist."
  assert_status 0
  assert_contains "$(row LOG-1)" '| queued | `a.sh` | Partial fix may exist. |'
}

test_note_replace_keeps_the_retry_marker_so_the_next_block_is_final() {
  retry_marked_row
  run triage set "$D" SEC-1 status=queued note=- <<'EOF'
User chose A.
EOF
  assert_status 0
  assert_contains "$(row SEC-1)" "User chose A. Retry after a blocked return. The first fixer wrote: first stuck"
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: not run\nNOTE: second stuck\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "SEC-1: blocked."
  assert_eq blocked "$(status_of SEC-1)"
}

test_empty_note_replace_keeps_only_the_retry_marker() {
  retry_marked_row
  run triage set "$D" SEC-1 note=- < /dev/null
  assert_status 0
  assert_eq "Retry after a blocked return. The first fixer wrote: first stuck" "$(cell SEC-1 7)"
}

test_note_replace_without_a_marker_replaces_the_whole_note() {
  fix_default
  run triage set "$D" LOG-1 status=queued note=Old
  assert_status 0
  run triage set "$D" LOG-1 note=New
  assert_status 0
  assert_eq New "$(cell LOG-1 7)"
}

test_in_progress_is_rejected_unless_the_row_is_queued_fixed_or_in_progress() {
  fix_default
  cp "$D/fixes.md" "$SANDBOX/before.md"
  run triage set "$D" LOG-3 status=in-progress
  assert_status 1
  assert_contains "$stderr" "LOG-3 is awaiting-decision"
  assert_contains "$stderr" "queued, fixed, or in-progress"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "the rejected set changed fixes.md"
}

test_set_without_heading_names_a_fix() {
  fix_default
  run triage set "$D" EXT-9 status=queued
  assert_status 1
  assert_contains "$stderr" "EXT-9 has no row in fixes.md"
  assert_contains "$stderr" "Run fix"
}

test_control_characters_are_removed_from_stdin() {
  fix_default
  run triage set "$D" LOG-1 status=queued note=- <<<$'note\033[1m text'
  assert_status 0
  local esc=$'\033'
  case $stdout in *"$esc"*) fail "stdout holds an ESC byte" ;; esac
  case $(cat "$D/fixes.md") in *"$esc"*) fail "fixes.md holds an ESC byte" ;; esac
  assert_eq "note[1m text" "$(cell LOG-1 7)"
}

# Starts LOG-1 and LOG-2, then records a fixed return for LOG-1 that changed a.sh and c.sh.
fixed_once() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh, c.sh\nTESTS: t1 — passed\nNOTE: first fix\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(entry log-1)" "- Changed: \`a.sh\`, \`c.sh\`"
}

test_second_fix_keeps_first_fix_record() {
  fixed_once
  run triage set "$D" LOG-1 status=in-progress
  assert_status 0
  assert_contains "$(entry log-1)" "- Changed: \`a.sh\`, \`c.sh\`"
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: test/a.test.sh\nTESTS: t2 — passed\nNOTE: second fix\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_eq '<a id="log-1"></a>
### [LOG-1] Logger drops levels
- Changed: `a.sh`, `c.sh`
- Tests: t1 — passed
- Note: first fix
- Changed: `test/a.test.sh`
- Tests: t2 — passed
- Note: second fix' "$(entry log-1)"
  assert_contains "$(row LOG-1)" '| fixed | `a.sh`, `c.sh`, `test/a.test.sh` |'
}

test_blocking_a_fixed_issue_keeps_changed_line() {
  fixed_once
  run triage set "$D" LOG-1 status=blocked reason=stuck
  assert_status 0
  assert_eq '<a id="log-1"></a>
### [LOG-1] Logger drops levels
- Changed: `a.sh`, `c.sh`
- Tests: t1 — passed
- Note: first fix
- Reason: stuck' "$(entry log-1)"
}

# Starts LOG-1 (footprint a.sh) and ingests a blocked return that lists $1 in NEEDS.
ingest_blocked_with_needs() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  blocked_return LOG-1 "$1" 't1 — failed' stuck
  run triage ingest "$D"
  assert_status 0
}

test_needs_inside_footprint_is_an_ordinary_block() {
  ingest_blocked_with_needs "a.sh"
  assert_contains "$stdout" "LOG-1: queued for one retry"
  case $stdout in *"added to the footprint"*) fail "printed a false footprint message: $stdout" ;; esac
  assert_eq queued "$(status_of LOG-1)"
}

test_needs_with_new_file_queues_the_issue() {
  ingest_blocked_with_needs "a.sh, d.sh"
  assert_contains "$stdout" 'LOG-1: queued, with `d.sh` added to the footprint'
  assert_contains "$(row LOG-1)" '| queued | `a.sh`, `d.sh` | — |'
}

test_needs_line_list_inside_footprint_is_an_ordinary_block() {
  ingest_blocked_with_needs "a.sh:5, 9"
  assert_contains "$stdout" "LOG-1: queued for one retry"
  assert_contains "$(row LOG-1)" '| queued | `a.sh` |'
}

# Runs LOG-1 and ingests blocked returns until it is blocked. The second return has TESTS value $1.
ingest_blocked_with_tests() {
  ingest_blocked_with_needs "a.sh"
  run triage set "$D" LOG-1 status=in-progress
  assert_status 0
  blocked_return LOG-1 none "$1" 'stuck again'
  run triage ingest "$D"
  assert_status 0
}

test_blocked_block_omits_tests_that_did_not_run() {
  ingest_blocked_with_tests "npm test — not run (no tests asked)"
  case $(cat "$D/fixes.md") in *"Tests:"*) fail "the blocked entry lists tests that did not run" ;; esac
}

test_blocked_block_keeps_tests_that_ran() {
  ingest_blocked_with_tests "npm test — failed"
  assert_eq '<a id="log-1"></a>
### [LOG-1] Logger drops levels
- Tests: npm test — failed
- Reason: stuck again' "$(entry log-1)"
}

# Starts LOG-1, and ingests a fixed return for it whose FILES line is $1.
ingest_fixed_with_files() {
  fix_default
  run triage start "$D" 4
  assert_status 0
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: %s\nTESTS: t1 — passed\nNOTE: already present\n' "$1" \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
}

test_fixed_with_files_none_is_accepted_and_recorded() {
  ingest_fixed_with_files "none"
  assert_status 0
  assert_contains "$stdout" "LOG-1: fixed"
  assert_contains "$(entry log-1)" "- Changed: none"
  assert_contains "$(row LOG-1)" '| fixed | `a.sh` |'
}

test_files_none_on_an_empty_footprint_keeps_the_dash_through_repeat_fixes() {
  fix_default
  run triage set "$D" SEC-1 status=queued
  assert_status 0
  assert_contains "$(row SEC-1)" "| queued | — |"
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: none\nTESTS: t1 — passed\nNOTE: first\n' > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(row SEC-1)" "| fixed | — |"
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: none\nTESTS: t2 — passed\nNOTE: again\n' > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(row SEC-1)" "| fixed | — |"
}

test_fixed_with_empty_files_is_rejected() {
  ingest_fixed_with_files ""
  [ "$status" -ne 0 ] || fail "an empty FILES was accepted for a fixed issue"
  assert_contains "$stdout$stderr" "FILES is empty"
}

test_files_none_on_repeat_fix_keeps_first_fix_record() {
  fixed_once
  run triage set "$D" LOG-1 status=in-progress
  assert_status 0
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: none\nTESTS: t2 — passed\nNOTE: nothing left\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(entry log-1)" "- Changed: \`a.sh\`, \`c.sh\`"
  assert_contains "$(row LOG-1)" '| fixed | `a.sh`, `c.sh` |'
}

test_return_for_a_queued_row_is_recorded_and_its_file_deleted() {
  fix_default
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: t1 — passed\nNOTE: no start call\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "LOG-1: fixed"
  assert_eq fixed "$(status_of LOG-1)"
  assert_missing "$D/returns/LOG-1.txt"
}

test_return_for_a_fixed_row_is_recorded_like_a_repeat_fix() {
  fixed_once
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: d.sh\nTESTS: t2 — passed\nNOTE: verify fix\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "LOG-1: fixed"
  assert_contains "$(row LOG-1)" '`a.sh`, `c.sh`, `d.sh`'
  assert_contains "$(entry log-1)" "- Note: verify fix"
}

test_return_for_a_skipped_row_is_still_ignored() {
  fix_default
  run triage set "$D" LOG-1 status=skipped reason=r
  assert_status 0
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: t1 — passed\nNOTE: late\n' \
    > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "LOG-1: ignored"
  assert_eq skipped "$(status_of LOG-1)"
  assert_missing "$D/returns/LOG-1.txt"
}

# Starts LOG-1 and LOG-2, whose returns may share one file.
two_row_unit() {
  fix_default
  run triage start "$D" 4
  assert_status 0
}

fixed_block() {
  printf 'ID: %s\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' "$1"
}

test_multi_row_return_is_applied_to_every_row() {
  two_row_unit
  { fixed_block LOG-1; fixed_block LOG-2; } > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "LOG-1: fixed"
  assert_contains "$stdout" "LOG-2: fixed"
  assert_missing "$D/returns/LOG-1+LOG-2.txt"
}

test_block_spanning_two_rows_is_rejected() {
  two_row_unit
  cp "$D/fixes.md" "$SANDBOX/before.md"
  fixed_block 'LOG-1, LOG-2' > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D"
  assert_status 3
  assert_contains "$stderr" "spans more than one row"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected file changed fixes.md"
  [ -f "$D/returns/LOG-1+LOG-2.txt" ] || fail "the rejected file was deleted"
}

test_two_blocks_for_one_merged_row_are_rejected() {
  setup_repo
  write_report "[SEC-1] [SEC-2]|Merged title|Major"
  run triage validate "$D"
  assert_status 0
  confirmed SEC-1 mechanical low no a.sh
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  cp "$D/fixes.md" "$SANDBOX/before.md"
  { fixed_block SEC-1; printf 'ID: SEC-2\nSTATUS: blocked\nFILES: none\nTESTS: not run (blocked)\nNEEDS: src/config.js\nNOTE: stuck\n'; } \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 3
  assert_contains "$stderr" "repeats a row"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected file changed fixes.md"
  [ -f "$D/returns/SEC-1.txt" ] || fail "the rejected file was deleted"
}

test_stray_block_for_another_row_is_rejected() {
  two_row_unit
  cp "$D/fixes.md" "$SANDBOX/before.md"
  { fixed_block LOG-1; fixed_block LOG-2; fixed_block LOG-3; } > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D"
  [ "$status" -ne 0 ] || fail "a stray block was accepted"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected file changed fixes.md"
  assert_eq awaiting-decision "$(status_of LOG-3)"
}

test_return_with_verdict_and_status_blocks_is_rejected() {
  two_row_unit
  cp "$D/fixes.md" "$SANDBOX/before.md"
  cp "$D/validation.md" "$SANDBOX/validation.md"
  { fixed_block LOG-1; printf 'ID: LOG-2\nVERDICT: rejected\nREASON: r\n'; } > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D"
  assert_status 3
  assert_contains "$stderr" "VERDICT"
  assert_contains "$stderr" "STATUS"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected file changed fixes.md"
  cmp -s "$D/validation.md" "$SANDBOX/validation.md" || fail "a rejected file changed validation.md"
}

test_return_missing_a_named_row_is_rejected() {
  two_row_unit
  fixed_block LOG-1 > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D"
  [ "$status" -ne 0 ] || fail "a file missing a named row was accepted"
}

test_ingest_with_a_multi_row_name_applies_that_file() {
  two_row_unit
  { fixed_block LOG-1; fixed_block LOG-2; } > "$D/returns/LOG-1+LOG-2.txt"
  run triage ingest "$D" 'LOG-1+LOG-2'
  assert_status 0
  assert_contains "$stdout" "LOG-2: fixed"
  assert_missing "$D/returns/LOG-1+LOG-2.txt"
}

test_second_blocked_return_sets_blocked() {
  ingest_blocked_with_tests "t2 — failed"
  assert_contains "$stdout" "LOG-1: blocked. stuck again"
  assert_eq blocked "$(status_of LOG-1)"
  assert_contains "$(entry log-1)" "- Reason: stuck again"
}

test_retry_marker_survives_a_resumed_session() {
  ingest_blocked_with_needs "a.sh"
  run triage fix "$D"
  assert_status 0
  assert_contains "$stdout" "The first fixer wrote: stuck"
  run triage set "$D" LOG-1 status=in-progress
  assert_status 0
  blocked_return LOG-1 none 't — failed' again
  run triage ingest "$D" LOG-1
  assert_status 0
  assert_eq blocked "$(status_of LOG-1)"
}

# Writes a report with one Minor issue per ID, and validates it. The header names no spec.
write_issues() {
  setup_repo
  local id issues=()
  for id in "$@"; do issues+=("[$id]|Title|Minor"); done
  write_report "${issues[@]}"
  run triage validate "$D"
  assert_status 0
}

# Writes the validation return of ID $1 with footprint $2, group $3, verdict $4, and fix $5.
validate_issue() {
  printf 'ID: %s\nVERDICT: %s\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: %s\nGROUP: %s\nREASON: r\nFIX: %s\n' \
    "$1" "${4:-confirmed}" "$2" "${3:-none}" "${5:-unused}" > "$D/returns/$1.txt"
}

# Records the validation returns, then runs fix, which queues every confirmed row.
ingest_validations() {
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
}

# Writes a report with one queued issue per ID, each with its own file named after the ID.
write_queued_issues() {
  write_issues "$@"
  local id
  for id in "$@"; do
    validate_issue "$id" "$id.sh"
  done
  ingest_validations
}

# Gives the row of ID $1 the Files Touched cell $2.
set_files_cell() {
  awk -F' [|] ' -v OFS=' | ' -v id="$1" -v cell="$2" \
    'index($0, "| " id " |") == 1 { $6 = cell } { print }' "$D/fixes.md" > "$SANDBOX/edited.md"
  mv "$SANDBOX/edited.md" "$D/fixes.md"
}

start_free() {
  run triage start "$D" "$1"
  assert_status 0
}

assert_starts() {
  local id
  for id in "$@"; do
    assert_contains "$stdout" "UNIT $id"
    assert_eq in-progress "$(status_of "${id%%+*}")"
  done
}

assert_not_started() {
  case $stdout in *"UNIT $1"*) fail "UNIT $1 started: $stdout" ;; esac
  assert_eq queued "$(status_of "$1")"
}

# Queues SEC-1 for a retry, so its Note holds the retry marker. SEC-2 stays in progress.
retry_marked_row() {
  write_queued_issues SEC-1 SEC-2
  start_free 4
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: not run\nNOTE: first stuck\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$(row SEC-1)" "Retry after a blocked return."
}

test_start_joins_rows_grouped_by_validation() {
  write_issues SEC-1 SEC-2 SEC-3 SEC-4
  validate_issue SEC-1 a.sh SEC-2
  validate_issue SEC-2 b.sh
  validate_issue SEC-3 c.sh
  validate_issue SEC-4 d.sh
  ingest_validations
  start_free 4
  assert_starts SEC-1+SEC-2 SEC-3 SEC-4
  assert_contains "$stdout" "Queued: 0"
}

test_start_joins_a_transitive_link_through_a_shared_partner() {
  write_issues SEC-1 SEC-2 SEC-3
  validate_issue SEC-1 a.sh SEC-2
  validate_issue SEC-2 b.sh
  validate_issue SEC-3 c.sh SEC-2
  ingest_validations
  start_free 4
  assert_starts SEC-1+SEC-2+SEC-3
}

test_start_leaves_out_a_partner_that_is_not_queued() {
  write_issues SEC-1 SEC-2
  validate_issue SEC-1 a.sh SEC-2
  validate_issue SEC-2 b.sh
  ingest_validations
  run triage set "$D" SEC-2 status=skipped reason=no
  assert_status 0
  start_free 4
  assert_starts SEC-1
  assert_eq "UNIT SEC-1" "$(printf '%s\n' "$stdout" | sed -n 1p)"
  assert_eq skipped "$(status_of SEC-2)"
}

test_start_ignores_a_group_in_fixer_text_after_the_retry_marker() {
  write_queued_issues SEC-1 SEC-2
  start_free 4
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: not run\nNOTE: Group: SEC-2.\n' \
    > "$D/returns/SEC-1.txt"
  run triage ingest "$D"
  assert_status 0
  run triage set "$D" SEC-2 status=queued
  assert_status 0
  start_free 4
  assert_starts SEC-1 SEC-2
}

test_start_skips_a_unit_that_overlaps_an_in_progress_row() {
  write_issues SEC-1 SEC-2 SEC-3
  validate_issue SEC-1 a.sh
  validate_issue SEC-2 a.sh
  validate_issue SEC-3 b.sh
  ingest_validations
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  start_free 4
  assert_starts SEC-3
  assert_not_started SEC-2
  assert_contains "$stdout" "Queued: 1"
}

test_start_skips_a_unit_that_overlaps_a_unit_chosen_in_the_same_call() {
  write_issues SEC-1 SEC-2 SEC-3
  validate_issue SEC-1 a.sh
  validate_issue SEC-2 a.sh
  validate_issue SEC-3 b.sh
  ingest_validations
  start_free 4
  assert_starts SEC-1 SEC-3
  assert_not_started SEC-2
  assert_contains "$stdout" "Queued: 1"
}

test_start_never_runs_a_link_and_its_target_together() {
  write_issues SEC-1 SEC-2 SEC-3
  commit_link
  validate_issue SEC-1 link.sh
  validate_issue SEC-2 a.sh
  validate_issue SEC-3 b.sh
  ingest_validations
  start_free 4
  assert_starts SEC-1 SEC-3
  assert_not_started SEC-2
  start_free 4
  assert_not_started SEC-2
}

test_start_stops_at_the_free_count() {
  write_queued_issues SEC-1 SEC-2 SEC-3
  start_free 2
  assert_starts SEC-1 SEC-2
  assert_not_started SEC-3
  assert_contains "$stdout" "Queued: 1"
}

test_start_runs_a_unit_without_a_file_alone_and_holds_the_rest() {
  write_queued_issues SEC-1 SEC-2
  set_files_cell SEC-1 '—'
  start_free 4
  assert_starts SEC-1
  assert_not_started SEC-2
}

test_start_holds_a_unit_without_a_file_while_anything_runs() {
  write_queued_issues SEC-1 SEC-2
  set_files_cell SEC-2 '—'
  start_free 4
  assert_starts SEC-1
  assert_not_started SEC-2
  start_free 4
  assert_contains "$stdout" "No queued unit can start"
  assert_eq queued "$(status_of SEC-2)"
}

test_start_holds_a_unit_without_a_file_chosen_after_another_unit() {
  write_queued_issues SEC-1 SEC-2 SEC-3
  set_files_cell SEC-2 '—'
  start_free 4
  assert_starts SEC-1 SEC-3
  assert_not_started SEC-2
}

test_start_starts_nothing_while_a_unit_without_a_file_runs() {
  write_queued_issues SEC-1 SEC-2
  set_files_cell SEC-1 '—'
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  start_free 4
  assert_contains "$stdout" "No queued unit can start"
  assert_contains "$stdout" "Queued: 1"
  assert_eq queued "$(status_of SEC-2)"
}

test_start_prints_the_fields_of_each_unit() {
  write_issues SEC-1 SEC-2
  validate_issue SEC-1 'a.sh, b.sh' SEC-2 confirmed-alt 'use a|b'
  validate_issue SEC-2 c.sh
  ingest_validations
  run triage set "$D" SEC-1 note='Pick A.' decision='User chose A.'
  assert_status 0
  start_free 4
  assert_eq "UNIT SEC-1+SEC-2
  return: $ABS_D/returns/SEC-1+SEC-2.txt
  model: mid-size
  SEC-1
    files: \`a.sh\`, \`b.sh\`
    note: Pick A.
    decision: User chose A.
    fix: use a|b
  SEC-2
    files: \`c.sh\`
    note: —
Queued: 0" "$stdout"
}

test_start_prints_a_retry_with_the_first_fixers_text() {
  retry_marked_row
  run triage set "$D" SEC-2 status=queued
  assert_status 0
  start_free 4
  assert_contains "$stdout" "UNIT SEC-1
  return: $ABS_D/returns/SEC-1.txt
  model: session default
  SEC-1
    files: \`SEC-1.sh\`
    note: —
    first fixer: first stuck"
  assert_contains "$stdout" "UNIT SEC-2
  return: $ABS_D/returns/SEC-2.txt
  model: mid-size"
}

test_start_keeps_the_retry_marker_after_a_note_override() {
  retry_marked_row
  run triage set "$D" SEC-1 note='User chose A.'
  assert_status 0
  start_free 4
  assert_contains "$stdout" "  model: session default"
  assert_contains "$stdout" "    note: User chose A."
  assert_contains "$stdout" "    first fixer: first stuck"
}

test_start_writes_the_same_fixes_md_as_set_on_each_row() {
  write_issues SEC-1 SEC-2 SEC-3
  validate_issue SEC-1 a.sh SEC-2
  validate_issue SEC-2 b.sh
  validate_issue SEC-3 c.sh
  ingest_validations
  cp -R "$D" scratch/reviews/02-copy
  start_free 4
  local id
  for id in SEC-1 SEC-2 SEC-3; do
    run triage set scratch/reviews/02-copy "$id" status=in-progress
    assert_status 0
  done
  cmp -s "$D/fixes.md" scratch/reviews/02-copy/fixes.md || fail "start and set wrote different files"
}

test_the_return_path_that_start_prints_is_accepted_by_ingest() {
  write_issues SEC-1 SEC-2
  validate_issue SEC-1 a.sh SEC-2
  validate_issue SEC-2 b.sh
  ingest_validations
  start_free 4
  local path
  path="$(printf '%s\n' "$stdout" | sed -n 's/^  return: //p')"
  { fixed_block SEC-1; fixed_block SEC-2; } > "$path"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "SEC-1: fixed"
  assert_contains "$stdout" "SEC-2: fixed"
  assert_missing "$path"
}

test_start_with_no_queued_rows_leaves_fixes_md_alone() {
  write_issues SEC-1
  validate_issue SEC-1 a.sh none rejected
  ingest_validations
  cp "$D/fixes.md" "$SANDBOX/before.md"
  start_free 4
  assert_eq "No queued rows." "$stdout"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "start changed fixes.md"
}

test_start_with_every_unit_blocked_leaves_fixes_md_alone() {
  write_issues SEC-1 SEC-2
  validate_issue SEC-1 a.sh
  validate_issue SEC-2 a.sh
  ingest_validations
  run triage set "$D" SEC-1 status=in-progress
  assert_status 0
  cp "$D/fixes.md" "$SANDBOX/before.md"
  start_free 4
  assert_eq "No queued unit can start until an in-progress fixer returns.
Queued: 1" "$stdout"
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "start changed fixes.md"
}

test_start_without_fixes_md_fails() {
  write_issues SEC-1
  run triage start "$D" 4
  assert_status 1
  assert_contains "$stderr" "Run fix first"
}

test_start_needs_a_positive_whole_number() {
  write_queued_issues SEC-1
  cp "$D/fixes.md" "$SANDBOX/before.md"
  local value
  for value in 0 abc -1 1.5 ""; do
    run triage start "$D" "$value"
    assert_status 1
    assert_contains "$stderr" "positive whole number"
  done
  run triage start "$D"
  assert_status 2
  assert_contains "$stderr" "  start "
  cmp -s "$D/fixes.md" "$SANDBOX/before.md" || fail "a rejected start changed fixes.md"
}

# Prints the keys of the first fenced block under "## Return Format" in file $1, one per line.
template_keys() {
  awk '/^## Return Format/ { on = 1 } on && /^```/ { if (inb) exit; inb = 1; next } inb && /^[A-Z]+:/ { sub(/:.*/, ""); print }' "$1"
}

test_return_format_keys_match_return_keys() {
  local accepted keys key
  accepted="$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import triage; print("\n".join(triage.RETURN_KEYS))' \
    "$(dirname "$REPO/$TRIAGE")" | sort)"
  [ -n "$accepted" ] || fail "could not read RETURN_KEYS from triage.py"
  keys="$( { template_keys "$REPO/skills/validate-review/VALIDATOR.md"; template_keys "$REPO/skills/fix-review/FIXER.md"; } | sort -u)"
  [ -n "$keys" ] || fail "found no template keys"
  for key in $keys; do
    case $'\n'"$accepted"$'\n' in *$'\n'"$key"$'\n'*) ;; *) fail "RETURN_KEYS lacks $key from a template" ;; esac
  done
  for key in $accepted; do
    case $'\n'"$keys"$'\n' in *$'\n'"$key"$'\n'*) ;; *) fail "no template holds $key" ;; esac
  done
  case $'\n'"$keys"$'\n' in *$'\nDEVIATES\n'*) ;; *) fail "the templates lack DEVIATES" ;; esac
}

# Prints the IDs of the rows of fixes.md, sorted, one per line.
row_ids() {
  statuses | awk '{ print $1 }' | sort
}

# plan-2026-12-15.md T1
test_floor_queues_only_the_issues_at_or_above_it() {
  validated_floor_report
  run triage fix "$D" --auto --min-sev Major
  assert_status 0
  assert_eq "$(printf '%s\n' 'ODD-1 queued' 'SEC-1 queued')" "$(statuses | sort)"
  run triage summary "$D"
  assert_status 0
  assert_contains "$(line_of DES-1)" '**validated**'
  assert_contains "$(printf '%s\n' "$stdout" | grep '^Statuses:')" '1 validated'
}

# plan-2026-12-15.md T2
test_later_fix_without_the_floor_adds_the_held_back_row() {
  validated_floor_report
  run triage fix "$D" --auto --min-sev Major
  assert_status 0
  run triage fix "$D" --auto
  assert_status 0
  assert_eq "$(printf '%s\n' DES-1 ODD-1 SEC-1)" "$(row_ids)"
  assert_eq queued "$(status_of DES-1)"
}

# plan-2026-12-15.md T3
test_floor_holds_without_auto_and_in_either_order() {
  validated_floor_report
  local first=$D
  validated_floor_report
  run triage fix "$first" --min-sev Major
  assert_status 0
  assert_eq "$(printf '%s\n' ODD-1 SEC-1)" "$(D=$first row_ids)"
  run triage fix "$D" --min-sev Major --auto
  assert_status 0
  assert_eq "$(printf '%s\n' 'ODD-1 queued' 'SEC-1 queued')" "$(statuses | sort)"
}

# Runs fix with the arguments given, and checks that it fails as a usage error that names the four
# severities and writes no fixes.md.
assert_bad_floor() {
  local severity
  run triage fix "$D" "$@"
  assert_status 2
  for severity in Blocking Major Suggestion Style; do
    assert_contains "$stderr" "$severity"
  done
  assert_missing "$D/fixes.md"
}

# plan-2026-12-15.md T4
test_bad_floor_is_a_usage_error() {
  validated_floor_report
  assert_bad_floor --min-sev major
  assert_bad_floor --min-sev Critical
  assert_bad_floor --auto --min-sev
}

# plan-2026-12-15.md T5
test_skill_states_the_floor() {
  local skill_md=$REPO/skills/fix-review/SKILL.md
  assert_contains "$(grep '^argument-hint:' "$skill_md")" '--min-sev <severity>'
  local text
  text=$(sentences "$skill_md") || fail "cannot read $skill_md"
  assert_contains "$text" '--min-sev'
  printf '%s\n' "$text" | grep -i -E 'both (of its )?modes' | grep -q -E -e '--min-sev|floor' ||
    fail "no sentence of fix-review's SKILL.md states the floor for both modes"
  printf '%s\n' "$text" | grep -F 'below the floor' | grep -q -F validated ||
    fail "no sentence of fix-review's SKILL.md says an issue below the floor stays validated"
}

# Step 5 of fix-review names the rows that a test failure can count against, so that a row whose
# fixer changed nothing keeps its status and its reason.
step_5() {
  sed -n '/^### 5\. Verify$/,/^### 6\. Report$/p' "$REPO/skills/fix-review/SKILL.md" |
    tr '\n' ' '
}

test_only_fixed_rows_take_part_in_the_attribution() {
  assert_contains "$(step_5)" 'Only `fixed` rows take part in the attribution, in both modes.'
}

test_a_declined_repair_keeps_its_status_when_the_failure_remains() {
  assert_contains "$(step_5)" 'A row that its repair fixer left `declined` MUST keep that status'
}

# Writes the declined fixer return of ID $1, with NOTE $2. $3 and $4 replace its STATUS and FILES.
declined_return() {
  printf 'ID: %s\nSTATUS: %s\nFILES: %s\nTESTS: none — not run (nothing changed)\nNEEDS: none\nNOTE: %s\n' \
    "$1" "${3:-declined}" "${4:-none}" "$2" > "$D/returns/$1.txt"
}

# Builds a review whose only issue is STY-1, and starts its fixer.
started_style_issue() {
  queued_style_issues "[STY-1]|Long function|Style"
  run triage start "$D" 1
  assert_status 0
}

# Validates and fixes a review with one style issue per argument, as report_issues takes them.
queued_style_issues() {
  review_with_issues "$@"
  run triage validate "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
}

test_start_joins_unchecked_rows_with_the_same_files() {
  queued_style_issues "[STY-1]|One|Style|\`a.sh:1\`, \`b.sh:1\`" \
    "[STY-2]|Two|Style|\`b.sh:2\`, \`a.sh:2\`"
  start_free 4
  assert_starts STY-1+STY-2
  assert_eq in-progress "$(status_of STY-2)"
  assert_contains "$stdout" "Queued: 0"
}

test_start_keeps_unchecked_rows_with_different_or_no_files_apart() {
  queued_style_issues "[STY-1]|One|Style|\`a.sh:1\`" "[STY-2]|Two|Style|\`b.sh:1\`" \
    "[STY-3]|Three|Style|none" "[STY-4]|Four|Style|none"
  start_free 4
  assert_starts STY-1 STY-2
  assert_eq "$(printf '%s\n' 'UNIT STY-1' 'UNIT STY-2')" "$(printf '%s\n' "$stdout" | grep '^UNIT')"
  run triage set "$D" STY-1 status=skipped reason=no
  assert_status 0
  run triage set "$D" STY-2 status=skipped reason=no
  assert_status 0
  start_free 4
  assert_starts STY-3
  assert_not_started STY-4
}

test_start_joins_at_most_ten_unchecked_rows_with_the_same_files() {
  local n issues=()
  for n in 1 2 3 4 5 6 7 8 9 10 11 12; do issues+=("[STY-$n]|Title|Style|\`a.sh:$n\`"); done
  queued_style_issues "${issues[@]}"
  start_free 4
  assert_starts STY-1+STY-2+STY-3+STY-4+STY-5+STY-6+STY-7+STY-8+STY-9+STY-10
  assert_contains "$stdout" "Queued: 2"
  local id
  for id in 1 2 3 4 5 6 7 8 9 10; do
    run triage set "$D" "STY-$id" status=skipped reason=no
    assert_status 0
  done
  start_free 4
  assert_starts STY-11+STY-12
}

# plan-2026-12-29.md T7
test_unchecked_issue_is_queued_in_every_mode_and_a_floor_holds_it_back() {
  local options
  for options in '' --auto '--auto --leave-choices' '--min-sev Major'; do
    review_with_issues "[STY-1]|One|Style" "[STY-2]|Two|Major"
    run triage validate "$D"
    assert_status 0
    run triage fix "$D" $options
    assert_status 0
    case $options in
      --min-sev*) assert_eq 'STY-2 queued' "$(statuses)" ;;
      *) assert_eq "$(printf '%s\n' 'STY-1 queued' 'STY-2 queued')" "$(statuses | sort)" ;;
    esac
  done
}

# plan-2026-12-29.md T8
test_declined_return_is_recorded_with_its_reason() {
  local reason='The project guide asks for this form.'
  started_style_issue
  assert_contains "$stdout"$'\n' $'\n    verdict: unchecked\n'
  declined_return STY-1 "$reason"
  run triage ingest "$D"
  assert_status 0
  assert_contains "$stdout" "STY-1: declined. $reason"
  assert_eq declined "$(status_of STY-1)"
  assert_contains "$(entry sty-1)"$'\n' $'\n'"- Reason: $reason"$'\n'
  assert_contains "$(line_of STY-1)" "$reason"
  run triage summary "$D"
  assert_status 0
  assert_contains "$stdout" 'Needs you: none'
}

# Builds a review with the unchecked STY-1 and the confirmed LOG-1, and starts both fixers.
started_style_and_confirmed_issues() {
  review_with_issues "[STY-1]|One|Style" "[LOG-1]|Two|Major"
  run triage validate "$D"
  assert_status 0
  confirmed LOG-1 mechanical low no b.sh
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
  run triage start "$D" 2
  assert_status 0
}

# plan-2026-12-29.md T9
test_declined_is_refused_without_a_reason_or_for_a_confirmed_issue() {
  started_style_and_confirmed_issues
  assert_eq in-progress "$(status_of STY-1)"
  assert_eq in-progress "$(status_of LOG-1)"

  declined_return STY-1 ''
  run triage ingest "$D" STY-1
  assert_status 3
  [ -f "$D/returns/STY-1.txt" ] || fail "the refused return of STY-1 was deleted"
  assert_eq in-progress "$(status_of STY-1)"

  declined_return LOG-1 'The project guide asks for this form.'
  run triage ingest "$D" LOG-1
  assert_status 3
  [ -f "$D/returns/LOG-1.txt" ] || fail "the refused return of LOG-1 was deleted"
  assert_eq in-progress "$(status_of LOG-1)"

  local before
  before=$(snapshot)
  run triage set "$D" STY-1 status=declined
  assert_status 1
  assert_eq "$before" "$(snapshot)"
}

test_refused_status_names_only_the_statuses_the_row_allows() {
  started_style_and_confirmed_issues

  declined_return STY-1 'The project guide asks for this form.' done
  run triage ingest "$D" STY-1
  assert_status 3
  assert_contains "$stdout$stderr" 'STY-1: STATUS must be fixed, blocked, or declined.'

  declined_return LOG-1 'The project guide asks for this form.' done
  run triage ingest "$D" LOG-1
  assert_status 3
  assert_contains "$stdout$stderr" 'LOG-1: STATUS must be fixed or blocked.'
}

test_declined_is_refused_when_files_names_a_path() {
  started_style_issue
  declined_return STY-1 'The project guide asks for this form.' declined 'a.sh, b.sh'
  run triage ingest "$D"
  assert_status 3
  assert_contains "$stdout$stderr" '`a.sh`, `b.sh`'
  [ -f "$D/returns/STY-1.txt" ] || fail "the refused return of STY-1 was deleted"
  assert_eq in-progress "$(status_of STY-1)"
}

test_declined_return_after_a_fix_drops_the_record_of_the_fix() {
  started_style_issue
  printf 'ID: STY-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: bash t/a.test.sh — passed\nNEEDS: none\nNOTE: Split the function.\n' \
    > "$D/returns/STY-1.txt"
  run triage ingest "$D"
  assert_status 0
  run triage set "$D" STY-1 status=in-progress
  assert_status 0
  declined_return STY-1 'The project guide asks for this form.'
  run triage ingest "$D"
  assert_status 0
  assert_eq "$(printf '%s\n' '<a id="sty-1"></a>' '### [STY-1] Long function' \
    '- Reason: The project guide asks for this form.')" "$(entry sty-1)"
}

# plan-2026-12-29.md T10
test_user_can_override_a_declined_issue() {
  started_style_issue
  declined_return STY-1 'The project guide asks for this form.'
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
  assert_eq STY-1 "$(part 'Not Fixed:')"

  local before
  before=$(snapshot)
  run triage set "$D" STY-1 status=queued
  assert_status 1
  run triage set "$D" STY-1 status=queued decision=
  assert_status 1
  assert_eq "$before" "$(snapshot)"

  run triage set "$D" STY-1 status=queued decision=- <<'EOF2'
User chose to split the function.
EOF2
  assert_status 0
  run triage start "$D" 1
  assert_status 0
  assert_contains "$stdout" 'decision: User chose to split the function.'
  assert_lacks "$stdout" verdict:
  assert_lacks "$(entry sty-1)" Reason:

  declined_return STY-1 'The project guide asks for this form.'
  run triage ingest "$D"
  assert_status 3
  assert_eq in-progress "$(status_of STY-1)"
}
