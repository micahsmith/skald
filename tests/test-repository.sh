# Tests for the repository files that the build does not copy.

MARKETPLACE=.claude-plugin/marketplace.json
WORKFLOW=.github/workflows/publish-plugin.yml

# Fails unless the text $2 occurs exactly $1 times in the marketplace file.
assert_occurs() {
  count=$(awk -v text="$2" '
    { while ((i = index($0, text)) > 0) { n++; $0 = substr($0, i + length(text)) } }
    END { print n + 0 }
  ' "$REPO/$MARKETPLACE")
  [ "$count" -eq "$1" ] || fail "expected $1 of '$2' in $MARKETPLACE, found $count"
}

test_marketplace_points_at_the_dist_branch() {
  assert_occurs 1 '"source": {"source": "github", "repo": "micahsmith/skald", "ref": "dist"}'
  assert_occurs 0 '"source": "./"'
  assert_occurs 1 '"name": "skald"'
  assert_occurs 1 '"name": "code-skillset"'
}

test_marketplace_ref_matches_the_branch_the_workflow_publishes() {
  published=$(awk '
    { for (i = 1; i <= NF; i++) if ($i == "scripts/publish-plugin.sh") { print $(i + 2); exit } }
  ' "$REPO/$WORKFLOW")
  [ -n "$published" ] || fail "no branch argument after scripts/publish-plugin.sh in $WORKFLOW"
  assert_occurs 1 "\"ref\": \"$published\""
}
