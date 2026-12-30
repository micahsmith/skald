# Step 5 of fix-review names the rows that a test failure can count against, so that a row whose fixer
# changed nothing keeps its status and its reason.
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
