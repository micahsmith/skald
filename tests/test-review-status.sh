# Tests for status.md, which triage.py renders from report.md, validation.md, and fixes.md, and for
# the issues that merge-review adds to report.md.

TRIAGE="skills/validate-review/scripts/triage.py"
. "$REPO/tests/review-helpers.sh"
GOLDEN="$REPO/tests/fixtures/review-session"

stage() {
  sed -n 's/^- \*\*Stage:\*\* //p' "$D/status.md"
}

files_line() {
  grep '^- \*\*Files:\*\*' "$D/status.md"
}

# Prints the first ID of each entry under the status.md part named $1, joined by spaces, or the
# part's only line when it has no entry.
part_ids() {
  awk -v part="## $1" '
    $0 == part { on = 1; next }
    on && /^## / { exit }
    on && /^### \[/ { sub(/^### \[/, ""); sub(/\].*/, ""); out = out (out ? " " : "") $0; next }
    on && $0 != "" && out == "" { out = $0 }
    END { print out }' "$D/status.md"
}

render() {
  run triage render "$D"
  assert_status 0
}

# Prints fixture $1 of the golden session, with the placeholder sha replaced by $TARGET.
golden() {
  sed "s/0000000/$TARGET/g" "$GOLDEN/$1"
}

# Copies the golden report.md into a fresh repository, and creates the spec that its header names.
golden_setup() {
  setup_repo
  D=scratch/reviews/01-impl-example
  ABS_D="$SANDBOX/repo/$D"
  mkdir -p "$D"
  touch scratch/spec-2026-12-08.md
  golden report.md > "$D/report.md"
}

# Runs triage with the arguments, and checks that it succeeded. Then runs $after, which
# golden_session sets.
step() {
  last_step="triage $*"
  run triage "$@"
  assert_status 0
  "$after"
}

# Runs the golden session in $D. Runs the command named by $1, if any, after each triage command.
golden_session() {
  local after=${1:-true}
  step validate "$D"
  printf 'ID: SEC-1\nVERDICT: confirmed-alt\nJUDGMENT: mechanical\nRISK: low\nFOOTPRINT: README.md\nGROUP: none\nDEVIATES: no\nREASON: README.md:14 sets NODE_TLS_REJECT_UNAUTHORIZED=0, and no\n  other setup step needs it.\nFIX: Delete the line from README.md, and document the --ca flag in its place.\n' \
    > "$D/returns/SEC-1.txt"
  step ingest "$D" SEC-1
  printf 'ID: SEC-2\nVERDICT: confirmed\nJUDGMENT: choice\nRISK: medium\nFOOTPRINT: src/cache.js, test/cache.test.js:10-30\nGROUP: none\nDEVIATES: no\nREASON: src/cache.js:8 adds entries, and no code path removes them.\nOPTIONS:\n  A. Expire each entry after a TTL. Simple, but stale entries live until the TTL ends.\n  B. Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.\nRECOMMEND: A — every caller already passes a timestamp.\n' \
    > "$D/returns/SEC-2.txt"
  step ingest "$D" SEC-2
  printf 'ID: SEC-3\nVERDICT: unclear\nREASON: src/session.js:21 sets Secure only when NODE_ENV is production, and no deploy file sets NODE_ENV.\n' \
    > "$D/returns/SEC-3.txt"
  step ingest "$D" SEC-3
  printf 'ID: LOG-1, LOG-2\nVERDICT: confirmed\nJUDGMENT: mechanical\nRISK: high\nFOOTPRINT: ./src/log.js:30-41, src/config.js\nGROUP: none\nDEVIATES: no\nREASON: src/log.js:33 splits the level list on "|" and keeps two parts, and src/config.js reads the same list.\n' \
    > "$D/returns/LOG-1.txt"
  step ingest "$D" LOG-1
  printf 'ID: DES-1\nVERDICT: confirmed\nJUDGMENT: design\nRISK: low\nFOOTPRINT: src/http.js, src/retry.js\nGROUP: none\nDEVIATES: yes — spec §5 TD-3 gives each client its own retry limit.\nREASON: src/http.js:12 and src/retry.js:4 each set a retry limit of 3.\n' \
    > "$D/returns/DES-1.txt"
  step ingest "$D" DES-1
  step fix "$D"
  step set "$D" SEC-2 status=queued decision=- <<'EOF'
User chose A.
EOF
  step start "$D" 4
  printf 'ID: SEC-1\nSTATUS: fixed\nFILES: README.md\nTESTS: not run (the change is to docs only)\nNEEDS: none\nNOTE: Deleted the NODE_TLS_REJECT_UNAUTHORIZED line from README.md, and documented the --ca flag under Local Setup.\n' \
    > "$D/returns/SEC-1.txt"
  step ingest "$D" SEC-1
  printf 'ID: SEC-2\nSTATUS: blocked\nFILES: none\nTESTS: npm test -- test/cache.test.js — failed\nNEEDS: none\nNOTE: The TTL needs a clock, and test/cache.test.js stubs none.\n' \
    > "$D/returns/SEC-2.txt"
  step ingest "$D" SEC-2
  step set "$D" LOG-1 status=skipped reason=- <<'EOF'
The user accepts the risk.
EOF
}

# A change to the format of validation.md, fixes.md, or status.md MUST update the fixtures in
# tests/fixtures/review-session in the same commit.
test_golden_session_matches_expected_files() {
  golden_setup
  golden_session
  local name
  for name in validation.md fixes.md status.md; do
    golden "$name" > "$SANDBOX/expected-$name"
    cmp -s "$SANDBOX/expected-$name" "$D/$name" ||
      fail "$name differs from the fixture: $(diff -u "$SANDBOX/expected-$name" "$D/$name")"
  done
}

# Checks that $D/status.md equals a render of a copy of $D that lacks status.md.
check_fresh_render() {
  [ -f "$D/status.md" ] || fail "no status.md after: $last_step"
  rm -rf "$SANDBOX/copy"
  cp -R "$D" "$SANDBOX/copy"
  rm "$SANDBOX/copy/status.md"
  run triage render "$SANDBOX/copy"
  assert_status 0
  cmp -s "$D/status.md" "$SANDBOX/copy/status.md" ||
    fail "status.md is stale after: $last_step. $(diff -u "$SANDBOX/copy/status.md" "$D/status.md")"
}

test_status_matches_a_fresh_render_after_each_command() {
  golden_setup
  golden_session check_fresh_render
}

# Validates a review with two issues, and writes a return that rejects SEC-1.
one_verdict_waiting() {
  setup_repo
  write_report "[SEC-1]|One|Major" "[SEC-2]|Two|Major"
  run triage validate "$D"
  assert_status 0
  verdict SEC-1 rejected
}

test_status_is_current_after_a_batch_with_a_rejected_return() {
  one_verdict_waiting
  verdict SEC-2 bogus
  run triage ingest "$D"
  assert_status 3
  last_step="triage ingest"
  check_fresh_render
}

test_status_is_current_after_an_ingest_that_stops_on_an_error() {
  one_verdict_waiting
  verdict SEC-2 rejected
  chmod 000 "$D/returns/SEC-2.txt"
  run triage ingest "$D"
  assert_status 1
  chmod 600 "$D/returns/SEC-2.txt"
  last_step="triage ingest"
  check_fresh_render
}

test_stage_validating() {
  setup_repo
  write_report "[SEC-1]|One|Major" "[SEC-2]|Two|Major"
  run triage validate "$D"
  assert_status 0
  verdict SEC-1 rejected
  run triage ingest "$D"
  assert_status 0
  render
  assert_eq validating "$(stage)"
}

test_stage_validated_without_fixes() {
  setup_repo
  write_report "[SEC-1]|One|Major"
  run triage validate "$D"
  assert_status 0
  verdict SEC-1 rejected
  run triage ingest "$D"
  assert_status 0
  render
  assert_eq validated "$(stage)"
  assert_eq '- **Files:** [report](report.md) · [validation](validation.md)' "$(files_line)"
}

test_stage_validated_when_fixes_lacks_a_row() {
  setup_repo
  write_report "[SEC-1]|One|Major"
  run triage validate "$D"
  assert_status 0
  verdict SEC-1 rejected
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
  assert_eq done "$(stage)"
  report_issues "[EXT-1]|New|Major" >> "$D/report.md"
  run triage validate "$D"
  assert_status 0
  verdict EXT-1 rejected
  run triage ingest "$D"
  assert_status 0
  render
  assert_eq validated "$(stage)"
}

test_stage_fixing() {
  fix_default
  render
  assert_eq fixing "$(stage)"
  assert_eq '- **Files:** [report](report.md) · [validation](validation.md) · [fixes](fixes.md)' \
    "$(files_line)"
}

test_stage_fixing_under_a_floor() {
  fix_default --auto --min-sev Major
  run triage start "$D" 4
  assert_status 0
  render
  assert_eq fixing "$(stage)"
}

test_stage_waiting() {
  fix_default
  run triage set "$D" LOG-1 status=skipped reason=x
  assert_status 0
  run triage set "$D" LOG-2 status=skipped reason=x
  assert_status 0
  render
  assert_eq waiting "$(stage)"
}

test_stage_done() {
  setup_repo
  write_report "[SEC-1]|One|Blocking" "[SEC-2]|Two|Major" "[SEC-3]|Three|Major"
  run triage validate "$D"
  assert_status 0
  verdict SEC-1 rejected
  confirmed SEC-2 mechanical low no a.sh
  confirmed SEC-3 mechanical low no b.sh
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D"
  assert_status 0
  printf 'ID: SEC-2\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' > "$D/returns/SEC-2.txt"
  run triage ingest "$D"
  assert_status 0
  run triage set "$D" SEC-3 status=skipped reason=x
  assert_status 0
  render
  assert_eq done "$(stage)"
  assert_eq None. "$(part_ids 'Needs you')"
  assert_eq "SEC-1 SEC-2 SEC-3" "$(part_ids 'All other issues')"
}

test_validated_choice_needs_you_and_low_mechanical_does_not() {
  setup_repo
  write_report "[DES-1]|Two copies of the retry limit|Suggestion" "[LOG-1]|Logger drops levels|Major"
  run triage validate "$D"
  assert_status 0
  confirmed DES-1 choice medium no d.sh 'OPTIONS:' '  A. a' '  B. b' 'RECOMMEND: B — r'
  confirmed LOG-1 mechanical low no a.sh
  run triage ingest "$D"
  assert_status 0
  render
  assert_eq DES-1 "$(part_ids 'Needs you')"
  assert_eq LOG-1 "$(part_ids 'All other issues')"
  assert_eq 'Suggestion · confirmed · choice · **validated** — options: (A) a (B) b; recommend: B — r · [validation](validation.md#des-1)' \
    "$(line_of DES-1)"
  assert_eq 'Major · confirmed · mechanical · **validated** · [validation](validation.md#log-1)' \
    "$(line_of LOG-1)"
}

test_parts_sort_by_severity_then_id() {
  setup_repo
  write_report "[COM-1]|Long function|Style" "[LOG-10]|Ten|Major" "[SEC-1]|One|Blocking" \
    "[LOG-2]|Two|Major" "[ODD-1]|Odd|Critical"
  run triage validate "$D"
  assert_status 0
  render
  assert_eq "SEC-1 LOG-2 LOG-10 ODD-1 COM-1" "$(part_ids 'All other issues')"
  assert_eq None. "$(part_ids 'Needs you')"
  assert_eq 'Blocking · **open**' "$(line_of SEC-1)"
  local id
  for id in COM-1 LOG-10 SEC-1 LOG-2 ODD-1; do verdict "$id" unclear; done
  run triage ingest "$D"
  assert_status 0
  assert_eq "SEC-1 LOG-2 LOG-10 ODD-1 COM-1" "$(part_ids 'Needs you')"
  assert_eq None. "$(part_ids 'All other issues')"
}

test_entry_shows_fields_and_details() {
  fix_default
  printf 'ID: LOG-1\nSTATUS: fixed\nFILES: a.sh\nTESTS: t — passed\nNOTE: done\n' > "$D/returns/LOG-1.txt"
  run triage ingest "$D"
  assert_status 0
  run triage set "$D" DES-1 status=queued decision=- <<'EOF'
User chose A.
EOF
  assert_status 0
  run triage set "$D" LOG-2 status=skipped reason=- <<'EOF'
Not worth it.
EOF
  assert_status 0
  render
  assert_eq 'Major · confirmed · mechanical · **fixed** — changed: `a.sh` · [validation](validation.md#log-1) · [fixes](fixes.md#log-1)' \
    "$(line_of LOG-1)"
  assert_eq 'Major · confirmed · mechanical · **awaiting-decision** — needs a decision: high risk · [validation](validation.md#log-3) · [fixes](fixes.md#log-3)' \
    "$(line_of LOG-3)"
  assert_eq 'Suggestion · confirmed-alt · design · **awaiting-decision** — needs a decision: design · [validation](validation.md#des-2) · [fixes](fixes.md#des-2)' \
    "$(line_of DES-2)"
  assert_eq 'Style · confirmed · mechanical · deviates · **awaiting-decision** — needs a decision: deviates · [validation](validation.md#com-1) · [fixes](fixes.md#com-1)' \
    "$(line_of COM-1)"
  assert_eq 'Blocking · rejected · **rejected** — reason: guarded at a.sh:3 · [validation](validation.md#sec-1) · [fixes](fixes.md#sec-1)' \
    "$(line_of SEC-1)"
  assert_eq 'Major · unclear · **unclear** — reason: r · [validation](validation.md#sec-2) · [fixes](fixes.md#sec-2)' \
    "$(line_of SEC-2)"
  assert_eq 'Major · confirmed · mechanical · **skipped** — reason: Not worth it. · [validation](validation.md#log-2) · [fixes](fixes.md#log-2)' \
    "$(line_of LOG-2)"
  assert_eq 'Suggestion · confirmed · choice · **queued** — decision: User chose A. · [validation](validation.md#des-1) · [fixes](fixes.md#des-1)' \
    "$(line_of DES-1)"
}

test_every_link_targets_an_existing_anchor() {
  golden_setup
  golden_session
  local links link file anchor
  links=$(grep -oE '\((validation|fixes)\.md#[^)]+\)' "$D/status.md")
  [ -n "$links" ] || fail "status.md holds no link to an anchor"
  for link in $links; do
    file=${link#(}
    file=${file%%#*}
    anchor=${link#*#}
    anchor=${anchor%)}
    grep -qxF "<a id=\"$anchor\"></a>" "$D/$file" || fail "$file has no anchor for $link"
  done
  assert_contains "$(line_of LOG-1)" '[validation](validation.md#log-1) · [fixes](fixes.md#log-1)'
}

test_status_has_no_table_and_says_generated() {
  golden_setup
  golden_session
  ! grep -n '^|' "$D/status.md" || fail "status.md holds a table row"
  assert_contains "$(cat "$D/status.md")" \
    'Generated by the triage script from report.md, validation.md, and fixes.md. Edits to this file are overwritten.'
}

test_render_without_validation_writes_nothing() {
  setup_repo
  write_report "[SEC-1]|One|Major"
  run triage render "$D"
  assert_status 0
  assert_contains "$stdout" "No validation.md"
  assert_missing "$D/status.md"
}

# Inserts issue EXT-1 into $D/report.md after the last Major issue, where merge-review puts it.
merge_ext_issue() {
  local issue
  issue=$(report_issues "[EXT-1]|Added|Major")
  ISSUE=${issue#?} awk '
    $0 == "## Major" { major = 1 }
    major && /^## / && $0 != "## Major" { print ENVIRON["ISSUE"]; print ""; major = 0 }
    { print }' "$D/report.md" > "$SANDBOX/report.md"
  mv "$SANDBOX/report.md" "$D/report.md"
  grep -qxF '### [EXT-1] Added' "$D/report.md" || fail "EXT-1 is missing from report.md"
}

test_merged_issue_shows_open_after_render() {
  golden_setup
  golden_session
  merge_ext_issue
  render
  assert_eq validating "$(stage)"
  assert_eq "SEC-1 EXT-1 LOG-1 SEC-2" "$(part_ids 'All other issues')"
  assert_eq 'Major · **open**' "$(line_of EXT-1)"
}

test_merged_issue_gets_a_row_on_next_validate() {
  golden_setup
  golden_session
  merge_ext_issue
  awk '
    table && !/^\|/ { print "| EXT-1 | Added | Major | open | — | — | — | — |"; table = 0; done = 1 }
    /^\|/ && !done { table = 1 }
    { print }' "$D/validation.md" > "$SANDBOX/expected.md"
  run triage validate "$D"
  assert_status 0
  cmp -s "$SANDBOX/expected.md" "$D/validation.md" ||
    fail "validation.md differs: $(diff -u "$SANDBOX/expected.md" "$D/validation.md")"
}

test_skill_names_render_and_validate_review() {
  local skill
  skill=$(cat "$REPO/skills/merge-review/SKILL.md")
  assert_contains "$skill" 'scripts/triage.py render'
  assert_contains "$skill" 'validate-review'
  assert_contains "$skill" '<!-- shared: find-review-dir -->'
  case $skill in *'review-*.md'*) fail "merge-review/SKILL.md names review-*.md" ;; esac
}

test_search_block_is_in_three_skills() {
  local name
  for name in validate-review fix-review merge-review; do
    assert_eq "$(printf '%s\n%s' '<!-- shared: find-review-dir -->' '<!-- end shared -->')" \
      "$(grep -A 1 -xF '<!-- shared: find-review-dir -->' "$REPO/skills/$name/SKILL.md")"
  done
}

# plan-2026-12-29.md T11
test_unchecked_issue_shows_its_own_status() {
  review_with_issues "[STY-1]|One|Style" "[STY-2]|Two|Major"
  run triage validate "$D"
  assert_status 0
  run triage fix "$D" --auto --min-sev Major
  assert_status 0
  run triage summary "$D"
  assert_status 0
  local counts verdicts
  counts=$(printf '%s\n' "$stdout" | grep '^Statuses:')
  verdicts=$(printf '%s\n' "$stdout" | grep '^Verdicts:')
  assert_contains "$counts" '1 queued'
  assert_contains "$counts" '1 unchecked'
  assert_lacks "$counts" validated
  case $verdicts in *' 2 unchecked') ;; *) fail "the Verdicts line ends otherwise: $verdicts" ;; esac
  assert_contains "$(line_of STY-1)" '**unchecked**'
  assert_word "$(part_ids 'All other issues')" STY-1
}

# plan-2026-12-29.md T12
test_issues_that_conflict_with_the_spec_or_plan_come_first() {
  setup_repo
  with_spec
  review_with_issues "[LOG-1]|One|Major" "[LOG-2]|Two|Suggestion" "[DES-1]|Three|Style"
  run triage validate "$D"
  assert_status 0
  verdict LOG-1 unclear
  confirmed LOG-2 mechanical low 'yes — spec §2 Goals' b.sh
  confirmed DES-1 design low no c.sh
  run triage ingest "$D"
  assert_status 0
  run triage fix "$D" --auto
  assert_status 0
  run triage summary "$D"
  assert_status 0
  assert_eq "$(printf '%s\n' LOG-2 DES-1 LOG-1)" \
    "$(printf '%s\n' "$stdout" | awk 'on { print $1 } /^Needs you:/ { on = 1 }')"
  assert_eq 'LOG-2 DES-1 LOG-1' "$(part_ids 'Needs you')"
}
