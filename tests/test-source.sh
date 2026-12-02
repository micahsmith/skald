# Tests for the rules that the plugin source follows. Most tests break a copy of the source at
# $SANDBOX/src.

# Prints one line for each problem in the plugin source at the folder $1, which holds skills/,
# hooks/, and shared-blocks/. Each line names a path relative to $1, or a block name.
source_problems() {
  (
    cd "$1" || exit 1
    # Limits the [a-z0-9-] range below to ASCII in every locale.
    export LC_ALL=C
    {
      find shared-blocks -type f -name '*.md' | sed 's/^/block /'
      find skills hooks -type f -name '*.md' | sed 's/^/marked /'
      find skills shared-blocks -name '*.md' \( -type f -o -type l \) | sed 's/^/portable /'
    } | sort | awk '
      BEGIN {
        opening = "^<!-- shared: [a-z0-9-]+ -->$"
        banned[1] = "${CLAUDE_"; reason[1] = "is Claude Code syntax"
        banned[2] = "!`"; reason[2] = "is Claude Code syntax"
        banned[3] = "$ARGUMENTS"; reason[3] = "is Claude Code syntax"
        banned[4] = "../"; reason[4] = "refers to a file outside the skill folder"
      }
      function use(name, path) {
        if (!(name in files)) names[++name_count] = name
        if (!((name, path) in used)) {
          used[name, path] = 1
          files[name]++
          user[name] = path
        }
      }
      function check_markers(path,    line, n, inside, start, filled, name) {
        while ((getline line < path) > 0) {
          n++
          if (line ~ opening) {
            if (inside)
              print path ":" n ": a second opening marker comes before the closing marker of line " start
            name = line
            sub(/^<!-- shared: /, "", name)
            sub(/ -->$/, "", name)
            use(name, path)
            inside = 1
            start = n
            filled = 0
          } else if (inside && line == "<!-- end shared -->") {
            if (filled)
              print path ":" start ": the marker pair holds text, but the build fills it from shared-blocks/" name ".md"
            inside = 0
          } else if (line == "<!-- end shared -->") {
            print path ":" n ": a closing marker has no opening marker"
          } else if (inside) {
            filled = 1
          }
        }
        close(path)
        if (inside) print path ":" start ": the block \"" name "\" has no closing marker"
      }
      function check_portable(path,    line, n, i) {
        while ((getline line < path) > 0) {
          n++
          for (i = 1; i in banned; i++) {
            if (index(line, banned[i])) {
              print path ":" n ": \"" banned[i] "\" " reason[i]
              close(path)
              return
            }
          }
        }
        close(path)
      }
      {
        kind = $1
        path = substr($0, length(kind) + 2)
      }
      kind == "block" {
        name = path
        sub(/^shared-blocks\//, "", name)
        sub(/\.md$/, "", name)
        blocks[++block_count] = name
        has_file[name] = 1
      }
      kind == "marked" { check_markers(path) }
      kind == "portable" { check_portable(path) }
      END {
        for (i = 1; i <= name_count; i++) {
          name = names[i]
          if (!(name in has_file)) print name ": the block has no file shared-blocks/" name ".md"
          if (files[name] == 1) print name ": only " user[name] " uses the block"
        }
        for (i = 1; i <= block_count; i++)
          if (!(blocks[i] in files)) print blocks[i] ": no marker uses shared-blocks/" blocks[i] ".md"
      }
    '
    # cmp confirms each pair, because files with different content can share a checksum and size.
    find skills hooks -type f -exec cksum {} + | sort | awk '
      {
        key = $1 " " $2
        path = $0
        sub(/^[^ ]+ [^ ]+ /, "", path)
        if (key == last) print first "\t" path
        else { first = path; last = key }
      }
    ' | while IFS=$'\t' read -r first other; do
      if cmp -s "$first" "$other"; then
        echo "$other: same content as $first. Make one a relative symlink to the other."
      fi
    done
  )
}

# Copies skills/, hooks/, and shared-blocks/ into the folder $1, which defaults to src. The copy
# keeps symlinks, because a copied link target would count as a duplicate file.
copy_source() {
  mkdir "${1:-src}"
  cp -RP "$REPO/skills" "$REPO/hooks" "$REPO/shared-blocks" "${1:-src}"
}

# Rewrites the file $1 with the awk program $2.
edit() {
  awk "$2" "$1" > "$1.tmp"
  mv "$1.tmp" "$1"
}

check() {
  run source_problems "$1"
  assert_status 0
  assert_eq '' "$stderr"
}

assert_one_problem() {
  case $stdout in
    '' | *$'\n'*) fail "$(printf 'expected one problem naming %s, got:\n%s' "$1" "$stdout")" ;;
  esac
  assert_contains "$stdout" "$1"
}

test_committed_source_passes() {
  check "$REPO"
  assert_eq '' "$stdout"
}

test_text_between_source_markers_fails() {
  copy_source
  edit src/skills/merge-review/CONVERTER.md \
    '{ print } $0 == "<!-- shared: review-issue-format -->" { print "x" }'
  check src
  assert_one_problem skills/merge-review/CONVERTER.md
}

test_unknown_block_name_fails() {
  copy_source
  for file in src/skills/brainstorm/SKILL.md src/skills/handoff/SKILL.md; do
    printf '<!-- shared: ghost -->\n<!-- end shared -->\n' >> "$file"
  done
  check src
  assert_one_problem ghost
}

test_unused_block_file_fails() {
  copy_source
  printf 'Orphan.\n' > src/shared-blocks/orphan.md
  check src
  assert_one_problem orphan
}

test_missing_block_fails() {
  copy_source
  edit src/skills/merge-review/CONVERTER.md \
    '$0 != "<!-- shared: review-issue-format -->" && $0 != "<!-- end shared -->"'
  check src
  assert_one_problem review-issue-format
}

test_unclosed_marker_fails() {
  copy_source
  edit src/skills/deep-review/SKILL.md '$0 != "<!-- end shared -->"'
  check src
  assert_one_problem skills/deep-review/SKILL.md
}

test_stray_closing_marker_fails() {
  copy_source
  edit src/skills/deep-review/SKILL.md '{ print } END { print "<!-- end shared -->" }'
  check src
  assert_one_problem skills/deep-review/SKILL.md
  assert_contains "$stdout" "closing marker has no opening marker"
}

test_duplicate_file_fails() {
  copy_source
  mkdir src/skills/merge-review/scripts
  cp src/skills/deep-review/scripts/prepare-review.sh src/skills/merge-review/scripts/
  check src
  assert_one_problem skills/deep-review/scripts/prepare-review.sh
  assert_contains "$stdout" skills/merge-review/scripts/prepare-review.sh
}

test_linked_file_passes() {
  copy_source
  mkdir src/skills/merge-review/scripts
  ln -s ../../deep-review/scripts/prepare-review.sh src/skills/merge-review/scripts/prepare-review.sh
  check src
  assert_eq '' "$stdout"
}

test_claude_only_syntax_fails() {
  n=0
  for line in '${CLAUDE_PLUGIN_ROOT}/x' '!`date`' '$ARGUMENTS' '../x.md'; do
    n=$((n + 1))
    echo "case: $line"
    copy_source "src$n"
    printf '%s\n' "$line" >> "src$n/skills/handoff/SKILL.md"
    check "src$n"
    assert_one_problem skills/handoff/SKILL.md
  done
}
