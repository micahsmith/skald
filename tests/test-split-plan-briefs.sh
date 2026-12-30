# Tests that the briefs which search a plan also reach the tier files of a split plan.

test_briefs_search_the_tier_files_of_a_split_plan() {
  local sentence='If the plan is an index that links tier files, search those files too'
  sentences "$REPO/skills/fix-review/FIXER.md" | grep -q -F "$sentence" ||
    fail "FIXER.md does not send the search to the tier files"
  sentences "$REPO/skills/validate-review/VALIDATOR.md" | grep -q -F "$sentence" ||
    fail "VALIDATOR.md does not send the search to the tier files"
}
