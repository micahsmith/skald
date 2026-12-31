#!/usr/bin/env bash
set -uo pipefail

# Usage: test.sh [FILE...]
#   Runs every test_<name> function in each FILE, or in every tests/test-*.sh file when no FILE is
#   given. Each test runs in its own subshell, inside a new folder that $SANDBOX names, with
#   tests/lib.sh loaded. $REPO names the repository root. The script exits 0 only when at least one
#   test ran and every test passed.
#   With SKALD_BIN set to a skald binary, the tests run that binary in place of the Python scripts
#   that it ports, through tests/skald-shim/python3. That run skips the tests in $PYTHON_ONLY.

# These tests check the scripts' Python syntax, their guard against an old python3, or facts that
# they read from the Python source. Unit tests in crates/skald cover the binary's return keys, ID
# prefixes, and Spec header.
PYTHON_ONLY='old_python_exits_2
run_script_and_shared_module_parse_as_python_3_8_and_refuse_3_10
run_script_parses_as_python_3_8_and_refuses_3_10
return_format_keys_match_return_keys
rank_and_verdict_copies_agree
prefix_copies_agree
header_is_read_by_run_review_flow
triage_parses_under_python_3_9_grammar
importing_triage_runs_no_command'

# A set CDPATH makes cd print the new folder, which corrupts the $(cd ...) captures below.
unset CDPATH

# Variables that name a repository make the tests' git commands act on the caller's repository, as in
# a git hook.
while IFS= read -r git_var; do unset "$git_var"; done < <(git rev-parse --local-env-vars)
unset GIT_NAMESPACE

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
export REPO

if [ -n "${SKALD_BIN:-}" ]; then
  SKALD_BIN=$(cd "$(dirname "$SKALD_BIN")" && pwd -P)/$(basename "$SKALD_BIN")
  [ -x "$SKALD_BIN" ] || { printf 'SKALD_BIN names no program: %s\n' "$SKALD_BIN" >&2; exit 1; }
  REAL_PYTHON3=$(command -v python3) ||
    { printf 'the tests need python3, which is not on PATH\n' >&2; exit 1; }
  export SKALD_BIN REAL_PYTHON3 PATH="$REPO/tests/skald-shim:$PATH"
fi

# Runs inside a command substitution, so the test's state and its exit end with that subshell.
run_test() {
  SANDBOX=$(cd "$1" && pwd -P) || exit 1
  cd "$SANDBOX" || exit 1
  export SANDBOX HOME="$SANDBOX" XDG_CONFIG_HOME="$SANDBOX/.config"
  # Keeps __pycache__ out of skills/, so that the working tree stays clean. An inherited
  # PYTHONPYCACHEPREFIX would move bytecode elsewhere, so tests that look for __pycache__ would miss
  # it.
  export PYTHONDONTWRITEBYTECODE=1
  unset PYTHONPYCACHEPREFIX
  export GIT_CONFIG_GLOBAL="$SANDBOX/.gitconfig" GIT_CONFIG_NOSYSTEM=1
  printf '[user]\n\tname = Test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n' \
    > "$SANDBOX/.gitconfig"
  . "$REPO/tests/lib.sh"
  . "$2"
  set -e
  "test_$3"
}

if [ "$#" -eq 0 ]; then
  cd "$REPO" || exit 1
  set -- tests/test-*.sh
fi

passed=0
failed=0
sandbox=
trap '[ -z "$sandbox" ] || rm -rf "$sandbox"' EXIT

for file in "$@"; do
  path=$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)/$(basename "$file")
  if ! listing=$( (. "$REPO/tests/lib.sh" && . "$path" && declare -F) 2>&1 ); then
    failed=$((failed + 1))
    printf 'FAIL %s load\n%s\n' "$file" "$listing"
    continue
  fi
  names=$(printf '%s\n' "$listing" | awk '$1 == "declare" && $3 ~ /^test_/ { print substr($3, 6) }')

  for name in $names; do
    if [ -n "${SKALD_BIN:-}" ] && grep -qxF -- "$name" <<< "$PYTHON_ONLY"; then
      printf 'skip %s %s\n' "$file" "$name"
      continue
    fi
    sandbox=$(mktemp -d "${TMPDIR:-/tmp}/skald-test.XXXXXX") || exit 1
    output=$(run_test "$sandbox" "$path" "$name" 2>&1)
    status=$?
    rm -rf "$sandbox"
    sandbox=

    if [ "$status" -eq 0 ]; then
      passed=$((passed + 1))
      printf 'ok %s %s\n' "$file" "$name"
    else
      failed=$((failed + 1))
      printf 'FAIL %s %s\n' "$file" "$name"
      [ -z "$output" ] || printf '%s\n' "$output"
    fi
  done
done

printf '%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ] && [ "$passed" -gt 0 ]
