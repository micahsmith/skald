# Tests for check-plan.py of the write-plan skill.

# Keeps __pycache__ out of skills/, which the build copies to the dist branch.
export PYTHONDONTWRITEBYTECODE=1

P=plan-2026-12-08.md
S=spec-2026-12-08.md

# The only place that names the script, so that a port of the script changes only this helper.
check_plan() {
  run python3 "$REPO/skills/write-plan/scripts/check-plan.py" "$@"
}

base_pair() {
  cp "$REPO/tests/fixtures/check-plan/$P" "$REPO/tests/fixtures/check-plan/$S" "$SANDBOX/"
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

# Prints the number of the $3-th line (default 1) of file $1 that contains $2 as a fixed string.
line_of() {
  local n
  n=$(grep -n -F -e "$2" "$1" | sed -n "${3:-1}p" | cut -d: -f1)
  [ -n "$n" ] || fail "no line ${3:-1} of $1 contains: $2"
  printf '%s\n' "$n"
}

# Prints the number of the line of field $3 in entry $2 of file $1.
field_line() {
  local n
  n=$(awk -v id="$2" -v field="$3" '
    index($0, "#### " id ". ") == 1 { on = 1; next }
    /^#/ { on = 0 }
    on && index($0, "- **" field ".**") == 1 { print NR; exit }
  ' "$1")
  [ -n "$n" ] || fail "entry $2 of $1 has no $3 field"
  printf '%s\n' "$n"
}

# Replaces field $3 of entry $2 in file $1, continuation lines included, with the text $4. An empty
# $4 deletes the field.
edit_field() {
  local n
  n=$(field_line "$1" "$2" "$3")
  TEXT=$4 rewrite "$1" awk -v n="$n" '
    NR == n { if (ENVIRON["TEXT"] != "") print ENVIRON["TEXT"]; skip = 1; next }
    skip && /^[ \t]+[^ \t]/ { next }
    { skip = 0; print }
  '
}

# Replaces the value of field $3 in entry $2 of file $1 with $4, continuation lines included.
set_field() {
  edit_field "$1" "$2" "$3" "- **$3.** $4"
}

# Deletes field $3 of entry $2 in file $1, continuation lines included.
drop_field() {
  edit_field "$1" "$2" "$3" ""
}

# Deletes entry $2 of file $1, from its heading up to the next heading.
drop_entry() {
  rewrite "$1" awk -v id="$2" '
    index($0, "#### " id ". ") == 1 { skip = 1; next }
    /^#/ { skip = 0 }
    !skip
  '
}

assert_line_count() {
  local n=0
  [ -z "$stdout" ] || n=$(printf '%s\n' "$stdout" | grep -c '')
  [ "$n" -eq "$1" ] || fail "$(printf 'expected %s lines on stdout, got %s:\n%s' "$1" "$n" "$stdout")"
}

# Checks that a line of stdout starts with $1, and that the text after $1 holds each further
# argument as a whole word.
assert_has_line() {
  local prefix=$1 line word
  shift
  while IFS= read -r line; do
    case $line in
      "$prefix"*) ;;
      *) continue ;;
    esac
    for word in "$@"; do
      printf '%s\n' "${line#"$prefix"}" | grep -q -w -F -e "$word" || continue 2
    done
    return 0
  done <<< "$stdout"
  fail "$(printf 'expected a line starting "%s" and holding: %s\nstdout:\n%s' "$prefix" "$*" "$stdout")"
}

assert_one_line() {
  assert_line_count 1
  assert_has_line "$@"
}

assert_no_output() {
  assert_eq "" "$stdout"
  assert_eq "" "$stderr"
}

test_valid_plan_passes() {
  base_pair
  check_plan "$P"
  assert_status 0
  assert_no_output
}

test_no_arguments_print_usage() {
  check_plan
  assert_status 2
  assert_contains "$stderr" "check-plan.py <plan>"
  assert_eq "" "$stdout"
}

test_two_arguments_print_usage() {
  base_pair
  check_plan "$P" "$S"
  assert_status 2
  assert_contains "$stderr" "check-plan.py <plan>"
  assert_eq "" "$stdout"
}

test_missing_plan_exits_2() {
  check_plan nope/plan.md
  assert_status 2
  assert_contains "$stderr" "nope/plan.md"
  case $stderr in *Traceback*) fail "stderr holds a traceback: $stderr" ;; esac
  assert_eq "" "$stdout"
}

test_folder_as_plan_exits_2() {
  mkdir d
  check_plan d
  assert_status 2
  printf '%s\n' "$stderr" | grep -q -w -F d || fail "stderr does not name d: $stderr"
  assert_eq "" "$stdout"
}

test_old_python_exits_2() {
  base_pair
  old_python
  PYTHONPATH="$SANDBOX/py310" check_plan "$P"
  assert_status 2
  printf '%s\n' "$stderr" | grep -q -w -F 3.11 || fail "stderr does not name 3.11: $stderr"
  printf '%s\n' "$stderr" | grep -q -w -F 3.10.0 || fail "stderr does not name 3.10.0: $stderr"
  assert_eq "" "$stdout"
}

test_title_must_be_a_plan_heading() {
  base_pair
  rewrite "$P" sed '1s/.*/# Word stats/'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:1: " "# Plan:"
}

test_missing_header_line_is_reported() {
  local marker label
  for marker in '**Goal.**' '**Spec.**' '**Start branch:**'; do
    base_pair
    rewrite "$P" awk -v m="$marker" 'index($0, m) != 1'
    check_plan "$P"
    assert_status 1
    label=${marker#\*\*}
    label=${label%?\*\*}
    assert_one_line "$P:1: " "$label"
  done
}

test_empty_goal_is_reported() {
  base_pair
  rewrite "$P" sed 's/^\*\*Goal\.\*\*.*/**Goal.**/'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '**Goal.**'): " Goal
}

test_malformed_spec_value_is_reported() {
  base_pair
  rewrite "$P" sed 's/^\*\*Spec\.\*\*.*/**Spec.** the spec/'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '**Spec.**'): " Spec
}

test_missing_tier_table_is_reported() {
  base_pair
  rewrite "$P" sed '/^| Tier | Units |$/,/^| 3 |/d'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:1: " "tier table"
}

test_table_disagrees_with_sections() {
  base_pair
  rewrite "$P" sed -e 's/^| 1 | U1 |$/| 1 | U1, U3 |/' -e 's/^| 2 | U2, U3 |$/| 2 | U2 |/'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '| 1 |'): U3: " "tier 1" "tier 2"
}

test_unlisted_units_are_reported() {
  base_pair
  rewrite "$P" sed '/^| 3 | U4, U5 |$/d'
  check_plan "$P"
  assert_status 1
  assert_line_count 2
  assert_has_line "$P:$(line_of "$P" '| Tier |'): U4: "
  assert_has_line "$P:$(line_of "$P" '| Tier |'): U5: "
}

test_extra_table_row_is_reported() {
  base_pair
  rewrite "$P" awk '{ print } $0 == "| 3 | U4, U5 |" { print "| 4 | U6 |" }'
  check_plan "$P"
  assert_status 1
  assert_line_count 2
  assert_has_line "$P:$(line_of "$P" '| 4 |'): Tier 4: "
  assert_has_line "$P:$(line_of "$P" '| 4 |'): U6: "
}

test_tier_heading_out_of_order() {
  base_pair
  rewrite "$P" sed 's/^## Tier 2:/## Tier 3:/'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '## Tier ' 2): Tier 2: " 3
}

test_missing_subsection_is_reported() {
  base_pair
  rewrite "$P" awk '$0 == "### Fixtures" && ++n == 2 { next } 1'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '## Tier 2:'): Tier 2: " Fixtures
}

test_subsections_out_of_order() {
  base_pair
  rewrite "$P" awk '
    /^## Tier / { t++ }
    t == 2 && /^### (Fixtures|Tests)$/ { $0 = ($0 == "### Tests") ? "### Fixtures" : "### Tests" }
    1
  '
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '## Tier 2:'): Tier 2: " order
}

test_extra_subsection_is_reported() {
  base_pair
  rewrite "$P" awk '/^## Tier / { t++ } t == 2 && $0 == "### Tests" { print "### Notes"; print "" } 1'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '### Notes'): Tier 2: " Notes
}

test_tier_without_test_is_reported() {
  base_pair
  drop_entry "$P" T2
  drop_entry "$P" T3
  check_plan "$P"
  assert_status 1
  assert_has_line "$P:$(line_of "$P" '## Tier 2:'): Tier 2: " test
}

test_tier_without_unit_is_reported() {
  base_pair
  drop_entry "$P" U2
  drop_entry "$P" U3
  check_plan "$P"
  assert_status 1
  assert_has_line "$P:$(line_of "$P" '## Tier 2:'): Tier 2: " unit
}

test_empty_fixtures_subsection_is_reported() {
  base_pair
  drop_entry "$P" F3
  set_field "$P" T4 Setup "A file that holds a b b c c c."
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '### Fixtures' 3): Tier 3: " None.
}

test_fixtures_none_line_passes() {
  base_pair
  drop_entry "$P" F3
  set_field "$P" T4 Setup "A file that holds a b b c c c."
  rewrite "$P" awk '{ print } $0 == "### Fixtures" && ++n == 3 { print ""; print "None." }'
  check_plan "$P"
  assert_status 0
  assert_eq "" "$stdout"
}

test_fenced_lines_are_ignored() {
  local n
  base_pair
  n=$(field_line "$P" U4 Interfaces)
  rewrite "$P" awk -v n="$n" '
    { print }
    NR == n { print "  ```"; print "## Tier 9: Copy"; print "#### T9. Copy"; print "  ```" }
  '
  check_plan "$P"
  assert_status 0
  assert_eq "" "$stdout"
}

test_duplicate_test_id_is_reported() {
  base_pair
  rewrite "$P" sed 's/^#### T5\./#### T4./'
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### T4.' 2): T4: "
}

test_duplicate_unit_id_is_reported() {
  base_pair
  rewrite "$P" sed 's/^#### U5\./#### U4./'
  check_plan "$P"
  assert_status 1
  assert_has_line "$P:$(line_of "$P" '#### U4.' 2): U4: "
}

test_id_gaps_pass() {
  base_pair
  rewrite "$P" sed -e 's/^#### U5\./#### U9./' -e 's/^| 3 | U4, U5 |$/| 3 | U4, U9 |/'
  set_field "$P" T6 Cites "AC-6, U9"
  check_plan "$P"
  assert_status 0
  assert_eq "" "$stdout"
}

test_missing_test_field_is_reported() {
  local field
  for field in Cites Kind Setup Action Expected; do
    base_pair
    drop_field "$P" T4 "$field"
    check_plan "$P"
    assert_status 1
    assert_has_line "$P:$(line_of "$P" '#### T4.'): T4: " "$field"
  done
}

test_missing_unit_field_is_reported() {
  local field
  for field in 'Depends on' 'What to build' Interfaces; do
    base_pair
    drop_field "$P" U2 "$field"
    check_plan "$P"
    assert_status 1
    assert_one_line "$P:$(line_of "$P" '#### U2.'): U2: " "$field"
  done
}

test_missing_fixture_field_is_reported() {
  local field
  for field in 'Sets up' Inputs Returns; do
    base_pair
    drop_field "$P" F2 "$field"
    check_plan "$P"
    assert_status 1
    assert_one_line "$P:$(line_of "$P" '#### F2.'): F2: " "$field"
  done
}

test_empty_field_counts_as_missing() {
  base_pair
  edit_field "$P" T2 Action "- **Action.**"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### T2.'): T2: " Action
}

test_wrapped_setup_is_read() {
  base_pair
  edit_field "$P" T1 Setup "$(printf -- '- **Setup.** F1 and\n  F2.')"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" T1 Setup): T1: " F2
}

test_manual_kind_is_reported() {
  base_pair
  set_field "$P" T5 Kind manual
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" T5 Kind): T5: " manual
}

test_every_valid_kind_passes() {
  local kind
  for kind in automated human '`agent`' agent.; do
    base_pair
    set_field "$P" T6 Kind "$kind"
    check_plan "$P"
    assert_status 0
    assert_eq "" "$stdout"
  done
}

test_same_tier_dependency_is_reported() {
  base_pair
  set_field "$P" U3 "Depends on" "U1, U2"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" U3 'Depends on'): U3: " U2 "tier 2"
}

test_undefined_dependency_is_reported() {
  base_pair
  set_field "$P" U4 "Depends on" "U2, U9"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" U4 'Depends on'): U4: " U9
}

test_later_tier_dependency_is_reported() {
  base_pair
  set_field "$P" U2 "Depends on" "U1, U4"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" U2 'Depends on'): U2: " U4 "tier 3"
}

test_cites_nothing_is_reported() {
  base_pair
  set_field "$P" T2 Cites "the counting rule"
  check_plan "$P"
  assert_status 1
  assert_has_line "$P:$(field_line "$P" T2 Cites): T2: " Cites
}

test_undefined_cited_unit_is_reported() {
  base_pair
  set_field "$P" T1 Cites "AC-1, U1, U9"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" T1 Cites): T1: " U9
}

test_interface_test_before_its_unit() {
  base_pair
  set_field "$P" T1 Cites "AC-1, U2"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### T1.'): T1: " "tier 2"
}

test_interface_test_after_its_unit() {
  base_pair
  set_field "$P" T5 Cites "AC-5, U2"
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### T5.'): T5: " "tier 2"
}

test_test_citing_two_tiers_sits_in_the_later() {
  base_pair
  set_field "$P" T4 Cites "AC-4, U1, U4"
  check_plan "$P"
  assert_status 0
  assert_eq "" "$stdout"
}

test_acceptance_test_gets_no_placement_check() {
  base_pair
  set_field "$P" T4 Cites "AC-4"
  check_plan "$P"
  assert_status 0
  assert_eq "" "$stdout"
}

test_setup_names_a_later_fixture() {
  base_pair
  set_field "$P" T1 Setup "F1 and F2."
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" T1 Setup): T1: " F2
}

test_setup_names_an_undefined_fixture() {
  base_pair
  set_field "$P" T1 Setup "F1 and F9."
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(field_line "$P" T1 Setup): T1: " F9
}

test_fixture_defined_before_first_use() {
  base_pair
  set_field "$P" T1 Setup "None."
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### F1.'): F1: " "tier 2"
}

test_unused_fixture_is_reported() {
  base_pair
  set_field "$P" T4 Setup "A file that holds a b b c c c."
  check_plan "$P"
  assert_status 1
  assert_one_line "$P:$(line_of "$P" '#### F3.'): F3: "
}
