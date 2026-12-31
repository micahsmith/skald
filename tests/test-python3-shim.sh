# Tests for tests/skald-shim/python3.

# /bin/echo stands in for the real python3, so that a call that passes through prints its arguments.
shim() {
  run env REAL_PYTHON3=/bin/echo SKALD_BIN=/bin/false "$REPO/tests/skald-shim/python3" "$@"
}

test_shim_refuses_a_script_it_does_not_map() {
  local flags
  # The flags are split into words on purpose.
  for flags in '' '-B' '-I -B' '-W ignore' '-X utf8'; do
    shim $flags dir/renamed.py arg
    assert_status 1
    assert_contains "$stderr" 'dir/renamed.py'
    assert_eq '' "$stdout"
  done
}

test_shim_passes_calls_without_a_script_through() {
  local call
  for call in '-c code x.py' '-Ic code x.py' '-m unittest x.py' '-I -B - x.py' '-V'; do
    shim $call
    assert_status 0
    assert_eq "$call" "$stdout"
  done
}
