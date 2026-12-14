# Helpers for the tests that build plan fixtures. A test file that sources this file needs no other
# setup.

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

# Edits plan $1 so that its Spec is None and its own Acceptance Criteria section holds the six
# criteria of spec $2. Deletes the spec.
nospec_plan() {
  rewrite "$1" awk '
    FNR == NR { if (/^- \*\*AC-[0-9]+\.\*\*/) criteria = criteria $0 "\n"; next }
    /^\*\*Spec\.\*\*/ { $0 = "**Spec.** None" }
    /^## Tier 1:/ { printf "## Acceptance Criteria\n\n%s\n", criteria }
    1
  ' "$2"
  rm "$2"
}

# Moves the first $2 tier sections of plan $1 into tier files beside it, each under a title, and
# leaves $1 as the index: the lines before ## Tier 1:, then a ## Tier Files section that links each
# tier file. The tier file of tier N is named like the plan, with -tN before the extension.
split_plan() {
  local plan=$1 count=$2 n
  for n in $(seq 1 "$count"); do
    {
      printf '# Plan: Word stats, tier %s\n\n' "$n"
      awk -v heading="## Tier $n:" '/^##? / { on = index($0, heading) == 1 } on' "$plan"
    } > "${plan%.md}-t$n.md"
  done
  rewrite "$plan" awk '/^## Tier 1:/ { exit } 1'
  printf '## Tier Files\n\n' >> "$plan"
  for n in $(seq 1 "$count"); do
    printf -- '- [Tier %s](%s)\n' "$n" "$(basename "${plan%.md}")-t$n.md" >> "$plan"
  done
}
