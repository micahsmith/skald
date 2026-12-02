# Tests for skills/resolve-review/scripts/triage.py.

# Keeps __pycache__ out of skills/, which the build copies to the dist branch.
export PYTHONDONTWRITEBYTECODE=1

TRIAGE="skills/resolve-review/scripts/triage.py"

triage() {
  python3 "$REPO/$TRIAGE" "$@"
}

write_report() {
  cat > "$SANDBOX/report.md" <<'REPORT'
# Report

## Summary

Text.

## Issues

### [SEC-1] Title
- **Severity:** Major
- **Confidence:** High
- **Location:** `a.sh:1`

**Issue Statement:** x

**Proposed Solution:** y

- **Validation:** confirmed
  - Evidence: e
REPORT
  run triage load "$SANDBOX/report.md"
  assert_status 0
}

test_set_note_from_stdin_is_literal() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note=- <<'EOF2'
Run `touch "$SANDBOX/pwned"` and $(touch "$SANDBOX/pwned2") first.
EOF2
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" \
    '| queued | — | Run `touch "$SANDBOX/pwned"` and $(touch "$SANDBOX/pwned2") first. |'
  assert_missing "$SANDBOX/pwned"
  assert_missing "$SANDBOX/pwned2"
}

test_set_reason_from_stdin_is_literal() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 status=skipped reason=- <<'EOF2'
The user keeps `./run.sh` as is.
EOF2
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" 'The user keeps `./run.sh` as is.'
}

test_set_rejects_two_stdin_values() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 status=skipped note=- reason=- <<'EOF2'
text
EOF2
  [ "$status" -ne 0 ] || fail "expected failure when both note and reason read stdin"
}

# Writes a report whose first issue holds a snippet, then a second issue after it.
write_snippet_report() {
  {
    printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n\n### [SEC-1] First\n- **Severity:** Major\n\n'
    cat
    printf '\n### [SEC-2] Second\n- **Severity:** Minor\n\n**Issue Statement:** x\n'
  } > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$stdout" "SEC-1"
  assert_contains "$stdout" "SEC-2"
  run triage set "$SANDBOX/report.md" SEC-1 status=skipped reason=first
  assert_status 0
  run triage set "$SANDBOX/report.md" SEC-2 status=skipped reason=second
  assert_status 0
  local one two
  one="$(sed -n '/^### \[SEC-1\]/,/^### \[SEC-2\]/p' "$SANDBOX/report.md")"
  two="$(sed -n '/^### \[SEC-2\]/,$p' "$SANDBOX/report.md")"
  assert_contains "$one" "Reason: first"
  assert_contains "$two" "Reason: second"
  case "$one" in *"Reason: second"*) fail "SEC-2 block landed in SEC-1" ;; esac
  case "$two" in *"Reason: first"*) fail "SEC-1 block landed in SEC-2" ;; esac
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
  run triage set "$SANDBOX/report.md" FAKE-2 status=queued
  [ "$status" -ne 0 ] || fail "a heading inside a snippet was read as an issue"
}

# Writes a report with SEC-1 (confirmed-alt) and SEC-2 (confirmed), validated and queued.
write_validated_report() {
  cat > "$SANDBOX/report.md" <<'REPORT'
# Report

## Summary

Text.

## Issues

### [SEC-1] First
- **Severity:** Major

**Issue Statement:** x

### [SEC-2] Second
- **Severity:** Major

**Issue Statement:** y
REPORT
  run triage load "$SANDBOX/report.md"
  assert_status 0
  printf 'ID: SEC-1\nVERDICT: confirmed-alt\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: r\nFIX: use z\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: b.sh\nREASON: r\n' \
    > "$SANDBOX/report.returns/SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
}

test_confirmed_alt_verdict_survives_a_new_note() {
  write_validated_report
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note=- <<'EOF2'
User approved the high-risk fix.
EOF2
  assert_status 0
  run triage load "$SANDBOX/report.md"
  assert_status 0
  local row
  row="$(grep '^| SEC-1 |' "$SANDBOX/report.md")"
  assert_contains "$row" "| confirmed-alt |"
  assert_contains "$row" "User approved the high-risk fix."
  assert_contains "$(cat "$SANDBOX/report.md")" "  - Fix: use z"
}

test_confirmed_alt_fix_survives_an_override_of_blocked() {
  write_validated_report
  run triage set "$SANDBOX/report.md" SEC-1 status=blocked reason=stuck
  assert_status 0
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note=- <<'EOF2'
User overrode the block.
EOF2
  assert_status 0
  local out
  out="$(cat "$SANDBOX/report.md")"
  assert_contains "$out" "  - Fix: use z"
  case $out in *"Resolution:** blocked"*) fail "the override kept the blocked resolution" ;; esac
}

test_load_adds_missing_row_inside_existing_table() {
  cat > "$SANDBOX/report.md" <<'REPORT'
# Report

## Summary

Text.

## Triage

| ID | Title | Verdict | Judgment | Risk | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | First | confirmed | mechanical | low | fixed | `a.sh` | keep |

## Issues

### [SEC-1] First
- **Severity:** Major

### [EXT-1] Has `a || b` pipes
- **Severity:** Major
REPORT
  run triage load "$SANDBOX/report.md"
  assert_status 0
  local out
  out="$(cat "$SANDBOX/report.md")"
  assert_contains "$out" '| SEC-1 | First | confirmed | mechanical | low | fixed | `a.sh` | keep |'
  assert_contains "$out" '| EXT-1 | Has `a \|\| b` pipes | — | — | — | open | — | — |'
  assert_contains "$stdout" "EXT-1"
  local table
  table="$(sed -n '/^## Triage/,/^## Issues/p' "$SANDBOX/report.md")"
  assert_contains "$table" "EXT-1"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  [ "$(grep -c '^| EXT-1' "$SANDBOX/report.md")" -eq 1 ] || fail "second load duplicated the row"
}

test_load_accepts_report_named_like_an_awk_assignment() {
  write_report
  mv "$SANDBOX/report.md" "$SANDBOX/OUT=x.md"
  (cd "$SANDBOX" && triage load 'OUT=x.md') >/dev/null 2>&1 || fail "load failed"
  assert_contains "$(cat "$SANDBOX/OUT=x.md")" "| SEC-1 |"
  assert_missing "$SANDBOX/x.md"
}

test_rejects_id_cell_that_is_not_whole_ids() {
  write_report
  sed -i 's#^| SEC-1 |#| SEC-1/../../outside |#' "$SANDBOX/report.md"
  cp "$SANDBOX/report.md" "$SANDBOX/before.md"
  run triage load "$SANDBOX/report.md"
  [ "$status" -ne 0 ] || fail "expected load to reject the ID cell"
  assert_contains "$stderr" "is not an ID"
  cmp -s "$SANDBOX/report.md" "$SANDBOX/before.md" || fail "report changed"
}

test_load_accepts_comma_ids_without_space() {
  write_report
  sed -i 's#^| SEC-1 |#| SEC-1,SEC-2 |#' "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
}

# Sets each ID argument's row to in-progress, as the coordinator does before a fixer starts.
start_rows() {
  local id
  for id in "$@"; do
    run triage set "$SANDBOX/report.md" "$id" status=in-progress
    assert_status 0
  done
}

# Writes a report whose SEC-1 was fixed once, touching a.sh and c.sh.
write_fixed_report() {
  write_validated_report
  start_rows SEC-1 SEC-2
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: a.sh, c.sh\nTESTS: t1 — passed\nNOTE: first fix\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" "Changed: \`a.sh\`, \`c.sh\`."
}

test_second_fix_keeps_first_fix_record() {
  write_fixed_report
  run triage set "$SANDBOX/report.md" SEC-1 status=in-progress
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" "Changed: \`a.sh\`, \`c.sh\`."
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: test/a.test.sh\nTESTS: t2 — passed\nNOTE: second fix\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  local out
  out="$(cat "$SANDBOX/report.md")"
  assert_contains "$out" "Changed: \`a.sh\`, \`c.sh\`."
  assert_contains "$out" "Changed: \`test/a.test.sh\`."
  assert_contains "$out" "Note: first fix"
  assert_contains "$out" "Note: second fix"
  assert_contains "$out" '| fixed | `a.sh`, `c.sh`, `test/a.test.sh` |'
}

test_blocking_a_fixed_issue_keeps_changed_line() {
  write_fixed_report
  run triage set "$SANDBOX/report.md" SEC-1 status=blocked reason=stuck
  assert_status 0
  local out
  out="$(cat "$SANDBOX/report.md")"
  assert_contains "$out" "Resolution:** blocked"
  assert_contains "$out" "Reason: stuck"
  assert_contains "$out" "Changed: \`a.sh\`, \`c.sh\`."
}

# Runs SEC-1 (footprint a.sh) and ingests a blocked return that lists $1 in NEEDS.
ingest_blocked_with_needs() {
  write_validated_report
  start_rows SEC-1 SEC-2
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: t1 — failed\nNEEDS: %s\nNOTE: stuck\n' "$1" \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
}

test_needs_inside_footprint_is_an_ordinary_block() {
  ingest_blocked_with_needs "a.sh"
  assert_contains "$stdout" "SEC-1: queued for one retry"
  case $stdout in *"added to the footprint"*) fail "printed a false footprint message: $stdout" ;; esac
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| queued |"
}

test_needs_with_new_file_queues_the_issue() {
  ingest_blocked_with_needs "a.sh, d.sh"
  assert_contains "$stdout" 'SEC-1: queued, with `d.sh` added to the footprint'
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" '| queued | `a.sh`, `d.sh` |'
}

# Runs SEC-1 and ingests blocked returns until it is blocked. The second return has TESTS value $1.
ingest_blocked_with_tests() {
  ingest_blocked_with_needs "a.sh"
  start_rows SEC-1
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: %s\nNOTE: stuck again\n' "$1" \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
}

test_blocked_block_omits_tests_that_did_not_run() {
  ingest_blocked_with_tests "npm test — not run (no tests asked)"
  case $(cat "$SANDBOX/report.md") in *"Tests:"*) fail "blocked block lists tests that did not run" ;; esac
}

test_blocked_block_keeps_tests_that_ran() {
  ingest_blocked_with_tests "npm test — failed"
  assert_contains "$(cat "$SANDBOX/report.md")" "Tests: npm test — failed"
}

# Ingests two confirmed validations whose FOOTPRINT lines are $1 and $2.
ingest_footprints() {
  write_report_two_issues
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: %s\nREASON: r\n' "$1" \
    > "$SANDBOX/report.returns/SEC-1.txt"
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: %s\nREASON: r\n' "$2" \
    > "$SANDBOX/report.returns/SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
}

write_report_two_issues() {
  printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n\n### [SEC-1] First\n- **Severity:** Major\n\n### [SEC-2] Second\n- **Severity:** Major\n' \
    > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
}

test_footprint_spellings_load_as_one_path() {
  ingest_footprints 'src/a.js:40-52, test/a.test.js' './src/a.js'
  assert_status 0
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" '| `src/a.js`, `test/a.test.js` | — |'
  assert_contains "$(grep '^| SEC-2 |' "$SANDBOX/report.md")" '| queued | `src/a.js` | — |'
}

test_absolute_footprint_path_is_rejected() {
  ingest_footprints '/repo/src/a.js' 'b.js'
  assert_status 3
  assert_contains "$stderr" "FOOTPRINT"
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| open |"
  assert_contains "$(grep '^| SEC-2 |' "$SANDBOX/report.md")" "| queued |"
  [ -f "$SANDBOX/report.returns/SEC-1.txt" ] || fail "the rejected return was deleted"
  assert_missing "$SANDBOX/report.returns/SEC-2.txt"
}

test_footprint_entry_with_whitespace_is_rejected() {
  ingest_footprints 'a.js and b.js' 'c.js'
  [ "$status" -ne 0 ] || fail "a FOOTPRINT entry with spaces was accepted"
}

# Ingests a fixed return for SEC-1 whose FILES line is $1.
ingest_fixed_with_files() {
  write_validated_report
  start_rows SEC-1 SEC-2
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: %s\nTESTS: t1 — passed\nNOTE: already present\n' "$1" \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
}

test_fixed_with_files_none_is_accepted_and_recorded() {
  ingest_fixed_with_files "none"
  assert_status 0
  assert_contains "$stdout" "SEC-1: fixed"
  assert_contains "$(cat "$SANDBOX/report.md")" "Changed: none."
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| fixed | — |"
}

test_fixed_with_empty_files_is_rejected() {
  ingest_fixed_with_files ""
  [ "$status" -ne 0 ] || fail "an empty FILES was accepted for a fixed issue"
  assert_contains "$stdout$stderr" "FILES is empty"
}

test_files_none_on_repeat_fix_keeps_first_fix_record() {
  write_fixed_report
  run triage set "$SANDBOX/report.md" SEC-1 status=in-progress
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: none\nTESTS: t2 — passed\nNOTE: nothing left\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" "Changed: \`a.sh\`, \`c.sh\`."
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" '| fixed | `a.sh`, `c.sh` |'
}

# Writes a report of three issues with no Group bullets, queues them with notes $1, $2, and $3.
write_noted_report() {
  {
    printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n'
    for id in STY-5 STY-9 PERF-5; do
      printf '\n### [%s] Title\n- **Severity:** Minor\n\n**Issue Statement:** x\n\n**Proposed Solution:** y\n\n- **Validation:** confirmed\n  - Evidence: e\n' "$id"
    done
  } > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  local id note i=0
  for id in STY-5 STY-9 PERF-5; do
    i=$((i + 1))
    eval "note=\${$i}"
    run triage set "$SANDBOX/report.md" "$id" status=queued "note=$note"
    assert_status 0
  done
}

# Prints the line of $stdout that follows the row whose ID cell is $1.
line_after_row() {
  printf '%s\n' "$stdout" | awk -v id="$1" 'on { print; exit } index($0, "| " id " |") == 1 { on = 1 }'
}

assert_group_after() {
  assert_eq "  group: $2" "$(line_after_row "$1")"
}

assert_no_group_after() {
  case $(line_after_row "$1") in *"group:"*) fail "a group: line follows the $1 row: $stdout" ;; esac
}

test_load_prints_group_line_from_old_note() {
  write_noted_report 'Group: STY-9.' 'Group: STY-5.' 'Unrelated.'
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_group_after STY-5 STY-9
  assert_group_after STY-9 STY-5
  assert_no_group_after PERF-5
}

test_load_strips_own_ids_from_old_note() {
  write_noted_report 'Group: STY-5, STY-9.' 'Group: STY-5, STY-9.' 'Group: PERF-5.'
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_group_after STY-5 STY-9
  assert_group_after STY-9 STY-5
  assert_no_group_after PERF-5
}

test_load_ignores_ids_outside_the_group_sentence() {
  write_noted_report 'PERF-5 is related. Group: STY-9. PERF-5 edits the same lines.' 'Unrelated.' 'Unrelated.'
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_group_after STY-5 STY-9
  [ "$(printf '%s\n' "$stdout" | grep -c 'group:')" -eq 1 ] || fail "expected one group: line: $stdout"
}

# Prints a confirmed, mechanical, low-risk validation of ID $1 whose GROUP line is $2.
grouped_validation() {
  printf 'ID: %s\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nGROUP: %s\nREASON: r\n' "$1" "$2"
}

test_load_prints_group_line_from_validation() {
  {
    printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n'
    for id in SEC-1 SEC-2 SEC-3; do printf '\n### [%s] Title\n- **Severity:** Minor\n' "$id"; done
  } > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  grouped_validation SEC-1 'SEC-3, SEC-2' > "$SANDBOX/report.returns/SEC-1.txt"
  grouped_validation SEC-2 none > "$SANDBOX/report.returns/SEC-2.txt"
  grouped_validation SEC-3 none > "$SANDBOX/report.returns/SEC-3.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_group_after SEC-1 'SEC-3, SEC-2'
  assert_no_group_after SEC-2
  assert_no_group_after SEC-3
}

test_load_ignores_group_line_in_fenced_code() {
  printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n\n### [SEC-1] First\n- **Severity:** Minor\n\n**Issue Statement:** x\n\n```markdown\n- **Validation:** confirmed\n  - Group: SEC-2\n```\n\n### [SEC-2] Second\n- **Severity:** Minor\n' \
    > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  grouped_validation SEC-1 none > "$SANDBOX/report.returns/SEC-1.txt"
  grouped_validation SEC-2 none > "$SANDBOX/report.returns/SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_no_group_after SEC-1
}

test_note_append_keeps_escaped_pipe_single() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note=- <<'EOF2'
User chose A (TTL | LRU).
EOF2
  assert_status 0
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note+=- <<'EOF2'
Partial fix may exist.
EOF2
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" \
    '| queued | — | User chose A (TTL \| LRU). Partial fix may exist. |'
}

test_note_append_replaces_placeholder() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 note+="Partial fix may exist."
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" '| open | — | Partial fix may exist. |'
}

test_rewrite_keeps_the_report_file_mode() {
  write_report
  chmod 640 "$SANDBOX/report.md"
  run triage set "$SANDBOX/report.md" SEC-1 status=skipped reason=r
  assert_status 0
  case "$(ls -l "$SANDBOX/report.md")" in
    -rw-r-----*) ;;
    *) fail "the report lost its file mode: $(ls -l "$SANDBOX/report.md")" ;;
  esac
}

test_load_keeps_unchanged_report_file() {
  write_report
  before="$(ls -i "$SANDBOX/report.md")"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  [ "$(ls -i "$SANDBOX/report.md")" = "$before" ] || fail "load replaced an unchanged report"
}

test_untouched_rows_and_sections_keep_their_bytes() {
  write_report_two_issues
  awk '/^\| SEC-1 \|/ { gsub(/ \| /, "  | ") } { print } /^### \[SEC-1\]/ { s = 1 } s && /^- \*\*Severity/ { print ""; print ""; s = 0 }' \
    "$SANDBOX/report.md" > "$SANDBOX/padded.md"
  mv "$SANDBOX/padded.md" "$SANDBOX/report.md"
  grep '^| SEC-1 ' "$SANDBOX/report.md" > "$SANDBOX/row-before.txt"
  sed -n '/^### \[SEC-1\]/,/^### \[SEC-2\]/p' "$SANDBOX/report.md" > "$SANDBOX/section-before.txt"
  assert_file_is "$SANDBOX/row-before.txt" $'| SEC-1  | First  | —  | —  | —  | open  | —  | — |\n'
  assert_file_is "$SANDBOX/section-before.txt" $'### [SEC-1] First\n- **Severity:** Major\n\n\n\n### [SEC-2] Second\n'
  run triage set "$SANDBOX/report.md" SEC-2 status=skipped reason=r
  assert_status 0
  assert_contains "$(grep '^| SEC-2 |' "$SANDBOX/report.md")" "| skipped |"
  grep '^| SEC-1 ' "$SANDBOX/report.md" | cmp -s - "$SANDBOX/row-before.txt" || fail "the SEC-1 row changed"
  sed -n '/^### \[SEC-1\]/,/^### \[SEC-2\]/p' "$SANDBOX/report.md" | cmp -s - "$SANDBOX/section-before.txt" ||
    fail "the SEC-1 section changed"
}

test_line_endings_and_multiline_stdin() {
  write_report_two_issues
  awk '/^### \[SEC-1\]/ { s = 1 } s && /^- \*\*Severity/ { $0 = $0 "\r"; s = 0 } { printf "%s%s", sep, $0; sep = "\n" }' \
    "$SANDBOX/report.md" > "$SANDBOX/cr.md"
  mv "$SANDBOX/cr.md" "$SANDBOX/report.md"
  [ -n "$(tail -c 1 "$SANDBOX/report.md")" ] || fail "the report still ends with a newline"
  run triage set "$SANDBOX/report.md" SEC-2 status=skipped reason=- <<'EOF2'
a

b
EOF2
  assert_status 0
  [ "$(grep -cFx -e $'- **Severity:** Major\r' "$SANDBOX/report.md")" -eq 1 ] || fail "the line that ends in \\r changed"
  [ -z "$(tail -c 1 "$SANDBOX/report.md")" ] || fail "the report does not end with a newline"
  assert_contains "$(cat "$SANDBOX/report.md")" "  - Reason: a b"
}

test_set_note_escapes_every_pipe() {
  write_report
  run triage set "$SANDBOX/report.md" SEC-1 note=- <<'EOF2'
a|b||c and |lead and trail| and none
EOF2
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" \
    '| open | — | a\|b\|\|c and \|lead and trail\| and none |'
}

# Prints the keys of the first fenced block under "## Return Format" in file $1, one per line.
template_keys() {
  awk '/^## Return Format/ { on = 1 } on && /^```/ { if (inb) exit; inb = 1; next } inb && /^[A-Z]+:/ { sub(/:.*/, ""); print }' "$1"
}

# Prints the alternatives of template field $2 in file $1, one per line.
template_values() {
  awk -v k="$2" '/^## Return Format/ { on = 1 } on && index($0, k ": ") == 1 { sub(/^[A-Z]+: /, ""); n = split($0, a, " \\| "); for (i = 1; i <= n; i++) print a[i]; exit }' "$1"
}

test_return_format_keys_match_read_return() {
  local accepted keys key
  accepted="$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import triage; print("\n".join(triage.RETURN_KEYS))' \
    "$REPO/skills/resolve-review/scripts" | sort)"
  [ -n "$accepted" ] || fail "could not read RETURN_KEYS from triage.py"
  keys="$( { template_keys "$REPO/skills/resolve-review/VALIDATOR.md"; template_keys "$REPO/skills/resolve-review/FIXER.md"; } | sort -u)"
  [ -n "$keys" ] || fail "found no template keys"
  for key in $keys; do
    case $'\n'"$accepted"$'\n' in *$'\n'"$key"$'\n'*) ;; *) fail "RETURN_KEYS lacks $key from a template" ;; esac
  done
  for key in $accepted; do
    case $'\n'"$keys"$'\n' in *$'\n'"$key"$'\n'*) ;; *) [ "$key" = NEEDS ] || fail "no template holds $key" ;; esac
  done
}

# The version check can run only if Python 3.9, which macOS ships, can parse the file.
test_triage_parses_under_python_3_9_grammar() {
  run python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9))' \
    "$REPO/skills/resolve-review/scripts/triage.py"
  assert_status 0
}

test_importing_triage_runs_no_command() {
  run python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import triage' "$REPO/skills/resolve-review/scripts"
  assert_status 0
  assert_eq "" "$stdout"
  assert_eq "" "$stderr"
}

test_template_verdict_judgment_and_risk_values_are_ingested() {
  local v verdicts judgments risks j r
  verdicts="$(template_values "$REPO/skills/resolve-review/VALIDATOR.md" VERDICT)"
  judgments="$(template_values "$REPO/skills/resolve-review/VALIDATOR.md" JUDGMENT)"
  risks="$(template_values "$REPO/skills/resolve-review/VALIDATOR.md" RISK)"
  [ -n "$verdicts" ] && [ -n "$judgments" ] && [ -n "$risks" ] || fail "found no template values"
  for v in $verdicts; do
    write_report
    printf 'ID: SEC-1\nVERDICT: %s\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: r\nFIX: use z\n' "$v" \
      > "$SANDBOX/report.returns/SEC-1.txt"
    run triage ingest "$SANDBOX/report.md"
    assert_status 0
  done
  for j in $judgments; do
    write_report
    printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: %s\nRISK: low\nFOOTPRINT: a.sh\nREASON: r\nOPTIONS:\n  A. a\n  B. b\nRECOMMEND: A — r\n' "$j" \
      > "$SANDBOX/report.returns/SEC-1.txt"
    run triage ingest "$SANDBOX/report.md"
    assert_status 0
  done
  for r in $risks; do
    write_report
    printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: %s\nFOOTPRINT: a.sh\nREASON: r\n' "$r" \
      > "$SANDBOX/report.returns/SEC-1.txt"
    run triage ingest "$SANDBOX/report.md"
    assert_status 0
  done
}

test_skill_names_the_strings_that_triage_prints() {
  local skill gone
  skill="$(cat "$REPO/skills/resolve-review/SKILL.md")"
  ingest_blocked_with_needs "a.sh"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$stdout" "RETURNS="
  assert_contains "$stdout" "Retry after a blocked return."
  assert_contains "$skill" "RETURNS=<path>"
  assert_contains "$skill" "group:"
  assert_contains "$skill" "Retry after a blocked return."
  for gone in '`model:`' '`fix:`' 'No queued issues.'; do
    case $skill in *"$gone"*) fail "SKILL.md still names $gone" ;; esac
  done
}

test_unknown_command_prints_usage() {
  write_report
  run triage frob "$SANDBOX/report.md"
  assert_status 2
  assert_contains "$stderr" "  load "
  assert_contains "$stderr" "  ingest "
  assert_contains "$stderr" "  set "
  case $stderr in *wave*) fail "usage still names wave: $stderr" ;; esac
}

test_no_arguments_prints_usage() {
  run triage
  assert_status 2
  assert_contains "$stderr" "  load "
  assert_contains "$stderr" "  ingest "
  assert_contains "$stderr" "  set "
}

test_unknown_key_in_a_return_is_rejected() {
  write_report
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: r\nSCOPE: wide\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  [ "$status" -ne 0 ] || fail "a SCOPE: line was accepted"
  assert_contains "$stderr" "SCOPE"
}

test_prose_continuation_lines_are_not_keys() {
  write_report
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: first part\n  Note: see a.sh:3, which says so; e.g. x: y\nmore text\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" "first part Note: see a.sh:3, which says so; e.g. x: y more text"
}

# Writes a report with SEC-1 and SEC-2 in one unit, both in progress, and SEC-3 left open.
write_two_row_unit() {
  {
    printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n'
    for id in SEC-1 SEC-2 SEC-3; do
      printf '\n### [%s] Title\n- **Severity:** Minor\n\n**Issue Statement:** x\n\n**Proposed Solution:** y\n\n- **Validation:** confirmed\n  - Evidence: e\n' "$id"
    done
  } > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  run triage set "$SANDBOX/report.md" SEC-1 status=queued note='Group: SEC-2.'
  assert_status 0
  run triage set "$SANDBOX/report.md" SEC-2 status=queued note='Group: SEC-1.'
  assert_status 0
  start_rows SEC-1 SEC-2
}

fixed_block() {
  printf 'ID: %s\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' "$1"
}

test_multi_row_return_is_applied_to_every_row() {
  write_two_row_unit
  { fixed_block SEC-1; fixed_block SEC-2; } > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$stdout" "SEC-1: fixed"
  assert_contains "$stdout" "SEC-2: fixed"
  assert_missing "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
}

test_block_spanning_two_rows_is_rejected() {
  write_two_row_unit
  local before
  before="$(cat "$SANDBOX/report.md")"
  fixed_block 'SEC-1, SEC-2' > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  [ "$status" -eq 3 ] || fail "expected exit 3 for a rejected file, got $status"
  assert_contains "$stderr" "spans more than one row"
  [ "$(cat "$SANDBOX/report.md")" = "$before" ] || fail "a rejected file changed the report"
  [ -f "$SANDBOX/report.returns/SEC-1+SEC-2.txt" ] || fail "the rejected file was deleted"
}

test_stray_block_for_another_row_is_rejected() {
  write_two_row_unit
  local before
  before="$(cat "$SANDBOX/report.md")"
  printf 'ID: SEC-3\nVERDICT: rejected\nREASON: planted\n' > "$SANDBOX/stray.txt"
  { fixed_block SEC-1; fixed_block SEC-2; cat "$SANDBOX/stray.txt"; } \
    > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  [ "$status" -ne 0 ] || fail "a stray block was accepted"
  [ "$(cat "$SANDBOX/report.md")" = "$before" ] || fail "a rejected file changed the report"
  assert_contains "$(cat "$SANDBOX/report.md")" "| SEC-3 | Title | — | — | — | open |"
}

test_return_missing_a_named_row_is_rejected() {
  write_two_row_unit
  fixed_block SEC-1 > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md"
  [ "$status" -ne 0 ] || fail "a file missing a named row was accepted"
}

test_load_merged_heading_form_is_one_row() {
  write_report
  sed -i 's/^### \[SEC-1\] Title/### [SEC-1] [SEC-2] Merged title/' "$SANDBOX/report.md"
  rm -rf "$SANDBOX/report.returns"
  sed -i '/^| SEC-1/d' "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$(cat "$SANDBOX/report.md")" "| SEC-1, SEC-2 | Merged title |"
}

assert_heading_rejected() {
  printf '# Report\n\n## Summary\n\nText.\n\n## Issues\n\n%s\n- **Severity:** Major\n' "$1" \
    > "$SANDBOX/report.md"
  run triage load "$SANDBOX/report.md"
  [ "$status" -ne 0 ] || fail "accepted the heading: $1"
  assert_contains "$stderr" "line 9"
}

test_load_rejects_comma_separated_heading() {
  assert_heading_rejected "### [LOG-2, LOG-3] title"
}

test_load_rejects_unspaced_heading() {
  assert_heading_rejected "### [LOG-2][LOG-3] title"
}

test_load_rejects_separator_before_second_id() {
  assert_heading_rejected "### [LOG-3] / [COM-1] title"
}

test_ingest_with_one_id_leaves_other_returns_in_place() {
  write_report_two_issues
  printf 'ID: SEC-1\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: a.sh\nREASON: r\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: b.sh\nREASON: r\n' \
    > "$SANDBOX/report.returns/SEC-2.txt"
  run triage ingest "$SANDBOX/report.md" SEC-1
  assert_status 0
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| queued |"
  assert_contains "$(grep '^| SEC-2 |' "$SANDBOX/report.md")" "| open |"
  assert_missing "$SANDBOX/report.returns/SEC-1.txt"
  [ -f "$SANDBOX/report.returns/SEC-2.txt" ] || fail "ingest removed a return file it was not asked for"
}

test_ingest_with_a_multi_row_name_applies_that_file() {
  write_two_row_unit
  { fixed_block SEC-1; fixed_block SEC-2; } > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md" 'SEC-1+SEC-2'
  assert_status 0
  assert_contains "$stdout" "SEC-2: fixed"
  assert_missing "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
}

test_ingest_with_a_name_still_rejects_mismatched_ids() {
  write_two_row_unit
  fixed_block SEC-1 > "$SANDBOX/report.returns/SEC-1+SEC-2.txt"
  run triage ingest "$SANDBOX/report.md" 'SEC-1+SEC-2'
  [ "$status" -eq 3 ] || fail "expected exit 3, got $status"
  [ -f "$SANDBOX/report.returns/SEC-1+SEC-2.txt" ] || fail "the rejected file was deleted"
}

test_ingest_with_a_missing_name_fails() {
  write_report
  run triage ingest "$SANDBOX/report.md" SEC-1
  [ "$status" -ne 0 ] || fail "a missing return file was accepted"
  assert_contains "$stderr" "no return file"
}

test_ingest_rejects_a_name_with_a_path() {
  write_report
  run triage ingest "$SANDBOX/report.md" '../report'
  [ "$status" -ne 0 ] || fail "a path was accepted as a name"
}

test_first_blocked_return_queues_a_retry_with_the_note() {
  ingest_blocked_with_needs "a.sh"
  local row
  row="$(grep '^| SEC-1 |' "$SANDBOX/report.md")"
  assert_contains "$row" "| queued |"
  assert_contains "$row" "Retry after a blocked return. The first fixer wrote: stuck"
  case $(cat "$SANDBOX/report.md") in *"Resolution:"*) fail "a first block wrote a resolution block" ;; esac
}

test_second_blocked_return_sets_blocked() {
  ingest_blocked_with_tests "t2 — failed"
  assert_contains "$stdout" "SEC-1: blocked. stuck again"
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| blocked |"
  assert_contains "$(cat "$SANDBOX/report.md")" "Reason: stuck again"
}

test_retry_marker_survives_a_resumed_session() {
  ingest_blocked_with_needs "a.sh"
  run triage load "$SANDBOX/report.md"
  assert_status 0
  assert_contains "$stdout" "The first fixer wrote: stuck"
  start_rows SEC-1
  printf 'ID: SEC-1\nSTATUS: blocked\nFILES: none\nTESTS: t — failed\nNOTE: again\n' \
    > "$SANDBOX/report.returns/SEC-1.txt"
  run triage ingest "$SANDBOX/report.md" SEC-1
  assert_status 0
  assert_contains "$(grep '^| SEC-1 |' "$SANDBOX/report.md")" "| blocked |"
}

# A change to the report format MUST update tests/fixtures/triage-session-expected.md in the same
# commit.
test_golden_session_matches_expected_report() {
  local r="$SANDBOX/report.md" ret="$SANDBOX/report.returns"
  cp "$REPO/tests/fixtures/triage-session-report.md" "$r"
  run triage load "$r"
  assert_status 0
  printf 'ID: SEC-1\nVERDICT: confirmed-alt\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: README.md\nGROUP: none\nREASON: README.md:14 sets NODE_TLS_REJECT_UNAUTHORIZED=0, and no\n  other setup step needs it.\nFIX: Delete the line from README.md, and document the --ca flag in its place.\n' \
    > "$ret/SEC-1.txt"
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: choice\nRISK: medium\nFOOTPRINT: src/cache.js, test/cache.test.js:10-30\nGROUP: none\nREASON: src/cache.js:8 adds entries, and no code path removes them.\nOPTIONS:\n  A. Expire each entry after a TTL. Simple, but stale entries live until the TTL ends.\n  B. Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.\nRECOMMEND: A — every caller already passes a timestamp.\n' \
    > "$ret/SEC-2.txt"
  printf 'ID: SEC-3\nVERDICT: rejected\nREASON: src/session.js:21 sets Secure when the request is HTTPS.\n' \
    > "$ret/SEC-3.txt"
  printf 'ID: LOG-1, LOG-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: ./src/log.js:30-41\nGROUP: LOG-3\nREASON: src/log.js:33 splits the level list on "|" and drops the rest.\n' \
    > "$ret/LOG-1.txt"
  printf 'ID: LOG-3\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: high\nFOOTPRINT: src/log.js, src/rotate.js\nGROUP: none\nREASON: src/log.js:50 opens the file in append mode, and nothing rotates it.\n' \
    > "$ret/LOG-3.txt"
  run triage ingest "$r" SEC-1 SEC-2 SEC-3 LOG-1 LOG-3
  assert_status 0
  run triage set "$r" SEC-2 status=queued note=- <<'EOF2'
User chose A.
EOF2
  assert_status 0
  start_rows SEC-1 LOG-1
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: README.md\nTESTS: not run (the change is to docs only)\nNEEDS: none\nNOTE: Deleted the NODE_TLS_REJECT_UNAUTHORIZED line from README.md, and documented the --ca flag under Local Setup.\n' \
    > "$ret/SEC-1.txt"
  printf 'ID: LOG-1, LOG-2\nSTATUS: blocked\nFILES: none\nTESTS: npm test -- test/log.test.js — failed\nNEEDS: none\nNOTE: The level parser in src/log.js also feeds src/config.js, so the named fix breaks config loading.\n' \
    > "$ret/LOG-1.txt"
  run triage ingest "$r" SEC-1 LOG-1
  assert_status 0
  run triage set "$r" LOG-3 status=skipped reason=- <<'EOF2'
The user accepts the risk.
EOF2
  assert_status 0
  cp "$r" "$SANDBOX/copy.md"
  run triage load "$SANDBOX/copy.md"
  assert_status 0
  cmp -s "$r" "$SANDBOX/copy.md" || fail "load changed the finished report: $(diff "$r" "$SANDBOX/copy.md")"
  cmp -s "$REPO/tests/fixtures/triage-session-expected.md" "$r" ||
    fail "the report differs from the expected report: $(diff -u "$REPO/tests/fixtures/triage-session-expected.md" "$r")"
}
