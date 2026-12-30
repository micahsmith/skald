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

assert_lacks() {
  case $1 in
    *"$2"*) fail "$(printf 'expected text without: %s\nactual:\n%s' "$2" "$1")" ;;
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

# Fails unless the text $1 holds $2 as a whole word.
assert_word() {
  grep -q -w -F -e "$2" <<< "$1" || fail "$(printf 'expected the word %s in:\n%s' "$2" "$1")"
}

# Fails unless $1 is a symlink with a relative target that is itself not a symlink and is the
# regular file $2.
assert_link_to() {
  local target
  [ -L "$1" ] || fail "$1 is not a symlink"
  target=$(readlink "$1")
  case $target in /*) fail "$1 links to the absolute path $target" ;; esac
  [ -f "$2" ] && [ ! -L "$2" ] || fail "$2 is not a regular file"
  [ ! -L "$(dirname "$1")/$target" ] || fail "$1 links to another symlink, $target"
  [ "$(dirname "$1")/$target" -ef "$2" ] || fail "$1 does not link to $2"
}

# Prints each paragraph and each list item of the Markdown file $1 after its front matter, one per
# line. A block ends at a blank line and before a heading, a list item, a table row, or a fence.
blocks() {
  awk '
    function flush() { if (text ~ /[^ ]/) print substr(text, 2); text = "" }
    NR == 1 && $0 == "---" { front = 1; next }
    front { if ($0 == "---") front = 0; next }
    /^[ \t]*$/ || /^[ \t]*([-*+] |[0-9]+[.] |#|[|]|```|~~~)/ { flush() }
    /^[ \t]*$/ { next }
    { sub(/^[ \t]+/, ""); text = text " " $0 }
    END { flush() }
  ' "$1"
}

# Prints each sentence of the Markdown file $1 after its front matter, one per line, with runs of
# spaces squeezed. A sentence ends at a period and a space and at the end of a block.
sentences() {
  blocks "$1" | awk '
    {
      gsub(/[ \t]+/, " ")
      n = split($0, parts, "[.] ")
      for (i = 1; i <= n; i++) if (parts[i] ~ /[^ ]/) print parts[i]
    }
  '
}
