# Tests that the fixer brief checks a better fix before the fixer applies it.

test_fixer_applies_a_better_fix_only_after_the_declined_check() {
  local fixer=$REPO/skills/fix-review/FIXER.md
  sentences "$fixer" | grep -F 'MAY apply a better fix' |
    grep -q -F 'only if none of the conditions under "When to Return `declined`" holds for that fix' ||
    fail "FIXER.md lets the fixer apply a better fix without the check for declined"
}
