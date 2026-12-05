# Tests for scripts/build-plugin.sh. Most tests build a small plugin source at $SANDBOX/plugin.

FILLED=$'Intro\n<!-- shared: kb -->\n\n## KB\n\nRun it.\n\n<!-- end shared -->\nOutro\n'

make_fixture() {
  mkdir -p plugin/.claude-plugin plugin/hooks plugin/scripts plugin/shared-blocks plugin/skills/a
  cp "$REPO/scripts/build-plugin.sh" plugin/scripts/
  printf '{"name": "fixture"}\n' > plugin/.claude-plugin/plugin.json
  printf '{}\n' > plugin/hooks/hooks.json
  printf '\n## KB\n\nRun it.\n\n' > plugin/shared-blocks/kb.md
  printf 'Intro\n<!-- shared: kb -->\n<!-- end shared -->\nOutro\n' > plugin/skills/a/SKILL.md
}

build() {
  run bash plugin/scripts/build-plugin.sh "$@"
}

test_fills_a_block() {
  make_fixture
  build out
  assert_status 0
  assert_file_is out/skills/a/SKILL.md "$FILLED"
}

test_replaces_text_between_markers() {
  make_fixture
  printf 'Intro\n<!-- shared: kb -->\nold text\n<!-- end shared -->\nOutro\n' > plugin/skills/a/SKILL.md
  build out
  assert_status 0
  assert_file_is out/skills/a/SKILL.md "$FILLED"
}

test_fills_supporting_files() {
  make_fixture
  mkdir plugin/skills/b
  printf '<!-- shared: kb -->\n<!-- end shared -->\n' > plugin/skills/b/CONVERTER.md
  build out
  assert_status 0
  assert_contains "$(cat out/skills/b/CONVERTER.md)" '## KB'
}

test_dereferences_links() {
  make_fixture
  printf 'echo kb\n' > plugin/hooks/kb.sh
  chmod 755 plugin/hooks/kb.sh
  mkdir plugin/skills/a/scripts
  ln -s ../../../hooks/kb.sh plugin/skills/a/scripts/kb.sh
  build out
  assert_status 0
  [ -f out/skills/a/scripts/kb.sh ] && [ ! -L out/skills/a/scripts/kb.sh ] ||
    fail "out/skills/a/scripts/kb.sh is not a regular file"
  assert_file_is out/skills/a/scripts/kb.sh $'echo kb\n'
  [ -x out/skills/a/scripts/kb.sh ] || fail "out/skills/a/scripts/kb.sh is not executable"
  assert_eq '' "$(find out -type l)"
}

test_missing_block_file_fails() {
  make_fixture
  printf 'Intro\n<!-- shared: nope -->\n<!-- end shared -->\n' > plugin/skills/a/SKILL.md
  build out
  assert_status 1
  assert_contains "$stderr" nope
  assert_contains "$stderr" skills/a/SKILL.md
  assert_missing out
}

test_unclosed_marker_fails() {
  make_fixture
  printf 'Intro\n<!-- shared: kb -->\nOutro\n' > plugin/skills/a/SKILL.md
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/SKILL.md:2
}

test_nested_marker_fails() {
  make_fixture
  printf 'Intro\n<!-- shared: kb -->\n<!-- shared: kb -->\n<!-- end shared -->\n' \
    > plugin/skills/a/SKILL.md
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/SKILL.md
}

test_stray_closing_marker_fails() {
  make_fixture
  printf 'Intro\n<!-- end shared -->\nOutro\n' > plugin/skills/a/SKILL.md
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/SKILL.md:2
}

test_stray_closing_marker_after_block_fails() {
  make_fixture
  printf '<!-- shared: kb -->\n<!-- end shared -->\n<!-- end shared -->\n' > plugin/skills/a/SKILL.md
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/SKILL.md:3
}

test_dangling_link_fails() {
  make_fixture
  mkdir plugin/skills/a/scripts
  ln -s ../../../hooks/missing.sh plugin/skills/a/scripts/kb.sh
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/scripts/kb.sh
}

test_link_outside_repository_fails() {
  make_fixture
  printf 'echo outside\n' > outside.sh
  mkdir plugin/skills/a/scripts
  ln -s ../../../../outside.sh plugin/skills/a/scripts/kb.sh
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/scripts/kb.sh
}

test_link_outside_skills_and_hooks_fails() {
  make_fixture
  mkdir plugin/.git plugin/skills-x
  printf 'secret\n' > plugin/.git/config
  printf 'x\n' > plugin/skills-x/f
  ln -s ../../../.git/config plugin/skills/a/cfg
  build out
  assert_status 1
  assert_contains "$stderr" skills/a/cfg
  rm plugin/skills/a/cfg
  ln -s ../../skills-x/f plugin/skills/a/cfg
  build out2
  assert_status 1
  assert_contains "$stderr" skills/a/cfg
}

test_plugin_json_link_fails() {
  make_fixture
  mv plugin/.claude-plugin/plugin.json plugin/real.json
  ln -s ../real.json plugin/.claude-plugin/plugin.json
  build out
  assert_status 1
  assert_contains "$stderr" plugin.json
}

test_non_empty_out_dir_is_untouched() {
  make_fixture
  mkdir out
  printf 'keep\n' > out/keep.txt
  build out
  assert_status 1
  [ -f out/keep.txt ] || fail "out/keep.txt is gone"
  assert_missing out/skills
}

test_failed_build_empties_reused_out_dir() {
  make_fixture
  printf 'Intro\n<!-- shared: nope -->\n<!-- end shared -->\n' > plugin/skills/a/SKILL.md
  mkdir out
  build out
  assert_status 1
  [ -d out ] || fail "out is gone"
  assert_eq '' "$(ls -A out)"
}

test_default_out_dir_is_replaced() {
  make_fixture
  mkdir plugin/skills/b
  printf 'B\n' > plugin/skills/b/SKILL.md
  build
  assert_status 0
  [ -d plugin/target/plugin/skills/b ] || fail "the first build lacks skills/b"
  rm -r plugin/skills/b
  build
  assert_status 0
  assert_missing plugin/target/plugin/skills/b
}

test_output_holds_only_the_plugin() {
  make_fixture
  mkdir plugin/tests
  printf 'readme\n' > plugin/README.md
  printf 'claude\n' > plugin/CLAUDE.md
  printf '{}\n' > plugin/.claude-plugin/marketplace.json
  printf 'test_x() { :; }\n' > plugin/tests/test-x.sh
  build out
  assert_status 0
  assert_eq "$(printf '.claude-plugin\nhooks\nskills')" "$(ls -A out)"
  assert_eq plugin.json "$(ls -A out/.claude-plugin)"
}

test_committed_plugin_builds() {
  run bash "$REPO/scripts/build-plugin.sh" "$SANDBOX/out"
  assert_status 0
  assert_eq '' "$(find out -type l)"
  for dir in "$REPO"/skills/*/; do
    name=$(basename "$dir")
    [ -f "out/skills/$name/SKILL.md" ] || fail "out/skills/$name/SKILL.md is missing"
  done
  for file in skills/deep-review/SKILL.md skills/merge-review/CONVERTER.md; do
    assert_eq 1 "$(grep -cF '### [SEC-1] <one-line title>' "out/$file")"
  done
}

test_output_has_no_bytecode_cache() {
  make_fixture
  mkdir -p plugin/skills/a/scripts/__pycache__
  printf 'x\n' > plugin/skills/a/scripts/__pycache__/m.cpython-312.pyc
  printf 'x = 1\n' > plugin/skills/a/scripts/m.py
  build out
  assert_status 0
  assert_eq '' "$(find out -name __pycache__)"
  [ -f out/skills/a/scripts/m.py ] || fail "out/skills/a/scripts/m.py is missing"
}
