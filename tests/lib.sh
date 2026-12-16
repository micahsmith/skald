# Helpers for tests. scripts/test.sh loads this file before each test file.

# Prints the message to stderr and ends the test as failed.
fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

# Runs a command without ending the test when the command fails. Sets $status to its exit code, and
# $stdout and $stderr to its output.
run() {
  status=0
  "$@" > "$SANDBOX/.stdout" 2> "$SANDBOX/.stderr" || status=$?
  stdout=$(cat "$SANDBOX/.stdout")
  stderr=$(cat "$SANDBOX/.stderr")
}

assert_status() {
  [ "$status" -eq "$1" ] || fail "expected exit $1, got $status. stderr: $stderr"
}

# Arguments are expected then actual, unlike assert_contains, which takes the text then the needle.
assert_eq() {
  [ "$1" = "$2" ] || fail "$(printf 'expected:\n%s\nactual:\n%s' "$1" "$2")"
}

assert_contains() {
  case $1 in
    *"$2"*) ;;
    *) fail "$(printf 'expected text containing: %s\nactual:\n%s' "$2" "$1")" ;;
  esac
}

# Compares trailing newlines too, which $(cat FILE) would strip.
assert_file_is() {
  actual=$(cat "$1" && printf x) || fail "cannot read $1"
  [ "${actual%x}" = "$2" ] ||
    fail "$(printf '%s differs.\n--- expected\n%s\n--- actual\n%s' "$1" "$2" "${actual%x}")"
}

assert_missing() {
  [ ! -e "$1" ] && [ ! -L "$1" ] || fail "$1 exists"
}

# Prints each sentence of the Markdown file $1 after its front matter, one per line, with runs of
# spaces squeezed. A sentence ends at a period and a space, at a blank line, and before a heading, a
# list item, a table row, or a fence.
sentences() {
  awk '
    function flush() {
      gsub(/[ \t]+/, " ", text)
      n = split(text, parts, "[.] ")
      for (i = 1; i <= n; i++) if (parts[i] ~ /[^ ]/) print parts[i]
      text = ""
    }
    NR == 1 && $0 == "---" { front = 1; next }
    front { if ($0 == "---") front = 0; next }
    /^[ \t]*$/ || /^[ \t]*([-*+] |[0-9]+[.] |#|[|]|```|~~~)/ { flush() }
    { text = text " " $0 }
    END { flush() }
  ' "$1"
}
