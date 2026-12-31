# Tests for scripts/test.sh.

test_missing_python3_is_reported() {
  mkdir bin
  local tool
  for tool in git dirname basename; do
    ln -s "$(command -v "$tool")" "bin/$tool"
  done
  # Any executable passes the SKALD_BIN check, which runs before the python3 lookup.
  run env PATH="$SANDBOX/bin" SKALD_BIN="$BASH" "$BASH" "$REPO/scripts/test.sh"
  assert_status 1
  assert_contains "$stderr" 'python3, which is not on PATH'
}
