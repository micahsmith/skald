# merge-review's matching rules, which decide whether an outside claim reaches a validator.

# Prints step 3 of merge-review on one line, so that line wrapping does not matter.
dedup_step() {
  awk '/^### /{f=($0=="### 3. Deduplicate")} f' "$REPO/skills/merge-review/SKILL.md" | tr '\n' ' ' | tr -s ' '
}

test_non_style_finding_does_not_join_a_style_issue() {
  assert_contains "$(dedup_step)" \
    'A finding about anything other than style MUST NOT match an issue whose IDs are all `STY`.'
}

test_behavior_finding_joins_only_a_behavior_issue() {
  assert_contains "$(dedup_step)" \
    'A finding that claims wrong behavior or a security or privacy risk MUST match only an issue that holds a `SEC`, `LOG`, `COM`, or `EXT` ID.'
}

test_design_finding_does_not_join_a_performance_or_style_issue() {
  assert_contains "$(dedup_step)" \
    'A design finding MUST NOT match an issue whose IDs are all `PERF` or `STY`.'
}
