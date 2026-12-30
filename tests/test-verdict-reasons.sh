# VALIDATOR.md's shared Verdict table names the policy of each extra reason to reject, so that a
# behavior validator cannot read one as its own.
test_rejected_row_limits_each_extra_reason_to_its_policy() {
  local row
  row=$(grep '^| `rejected` |' "$REPO/skills/validate-review/VALIDATOR.md")
  assert_contains "$row" 'false or already fixed.'
  assert_contains "$row" 'For `design`, also when the spec or the plan accepts'
  assert_contains "$row" 'For `performance`, also when the issue is not worth fixing.'
}
