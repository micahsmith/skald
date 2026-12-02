# Tests for scripts/publish-plugin.sh. Each test publishes $SANDBOX/build from $SANDBOX/clone, whose
# origin is the bare repository $SANDBOX/origin.git.

make_clone() {
  git init --quiet "$1"
  git -C "$1" remote add origin "$SANDBOX/origin.git"
}

make_fixture() {
  git init --quiet --bare origin.git
  make_clone clone
  mkdir build
  printf '1\n' > build/a.txt
  cd clone
}

origin() {
  git --git-dir="$SANDBOX/origin.git" "$@"
}

publish() {
  run bash "$REPO/scripts/publish-plugin.sh" "$SANDBOX/build" dist "$1"
}

# Publishes the build to dist from a second clone, as an earlier CI run would. The clone under test
# then holds no copy of dist, so its own publish has to fetch dist. Sets $first to the new tip.
publish_first() {
  make_fixture
  make_clone "$SANDBOX/earlier"
  (cd "$SANDBOX/earlier" && bash "$REPO/scripts/publish-plugin.sh" "$SANDBOX/build" dist m1) ||
    fail "the first publish failed"
  first=$(origin rev-parse dist)
}

test_creates_branch_when_missing() {
  make_fixture
  publish m1
  assert_status 0
  assert_eq a.txt "$(origin ls-tree -r --name-only dist)"
  assert_eq '' "$(origin log -1 --format=%P dist)"
  assert_eq m1 "$(origin log -1 --format=%B dist)"
}

test_appends_a_commit_when_changed() {
  publish_first
  printf '2\n' > "$SANDBOX/build/a.txt"
  publish m2
  assert_status 0
  assert_eq "$first" "$(origin log -1 --format=%P dist)"
  assert_eq 2 "$(origin show dist:a.txt)"
}

test_unchanged_build_makes_no_commit() {
  publish_first
  publish m2
  assert_status 0
  assert_contains "$stdout" unchanged
  assert_eq "$first" "$(origin rev-parse dist)"
}

test_removed_file_leaves_the_branch() {
  publish_first
  rm "$SANDBOX/build/a.txt"
  printf 'b\n' > "$SANDBOX/build/b.txt"
  publish m2
  assert_status 0
  assert_eq b.txt "$(origin ls-tree -r --name-only dist)"
}

test_executable_bit_is_kept() {
  make_fixture
  printf 'echo run\n' > "$SANDBOX/build/run.sh"
  chmod 755 "$SANDBOX/build/run.sh"
  publish m1
  assert_status 0
  assert_contains "$(origin ls-tree dist run.sh)" '100755 blob'
}

test_caller_checkout_is_untouched() {
  make_fixture
  printf 'x\n' > x.txt
  git add x.txt
  git commit --quiet -m x
  head=$(git rev-parse HEAD)
  publish m1
  assert_status 0
  assert_eq "$head" "$(git rev-parse HEAD)"
  assert_eq '' "$(git status --porcelain)"
}

test_missing_build_dir_fails() {
  make_fixture
  run bash "$REPO/scripts/publish-plugin.sh" "$SANDBOX/missing" dist m1
  assert_status 1
  assert_eq '' "$(origin for-each-ref refs/heads/dist)"
}
