#!/usr/bin/env bash
set -euo pipefail

# Usage: publish-plugin.sh BUILD_DIR BRANCH MESSAGE
#   Run inside a clone whose origin is the target repository. Commits a tree that equals BUILD_DIR
#   on top of origin/BRANCH and pushes it to BRANCH. The commit has no parent when BRANCH is new.
#   Prints "unchanged" and makes no commit when BUILD_DIR equals the tree of origin/BRANCH. The
#   caller's HEAD, index, and working tree stay unchanged. The push never forces.

# A set CDPATH can send cd to a folder other than BUILD_DIR.
unset CDPATH

die() {
  echo "publish-plugin: $*" >&2
  exit 1
}

[ "$#" -eq 3 ] || die "usage: publish-plugin.sh BUILD_DIR BRANCH MESSAGE"
build=$1
branch=$2
message=$3

[ -d "$build" ] || die "$build: the build folder is missing"
[ -n "$(ls -A "$build")" ] || die "$build: the build folder is empty"

GIT_DIR=$(git rev-parse --absolute-git-dir)
export GIT_DIR

tmp=$(mktemp -d "${TMPDIR:-/tmp}/publish-plugin.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# The temporary index starts empty, so the tree it yields holds exactly the files in BUILD_DIR.
export GIT_INDEX_FILE=$tmp/index

# ls-remote exits 2 when the branch is missing, and 128 when it cannot reach origin.
listed=0
git ls-remote --exit-code --heads origin "refs/heads/$branch" > /dev/null || listed=$?
case $listed in
  0)
    git fetch --quiet --depth 1 origin "+refs/heads/$branch:refs/remotes/origin/$branch"
    parent=$(git rev-parse --verify "refs/remotes/origin/$branch^{commit}")
    ;;
  2) parent= ;;
  *) die "cannot read $branch from origin" ;;
esac

(cd "$build" && git --work-tree=. add --all --force .)
tree=$(git write-tree)

if [ -n "$parent" ] && [ "$(git rev-parse "$parent^{tree}")" = "$tree" ]; then
  echo unchanged
  exit 0
fi

if [ -n "$parent" ]; then
  commit=$(git commit-tree "$tree" -p "$parent" -m "$message")
else
  commit=$(git commit-tree "$tree" -m "$message")
fi

git push origin "$commit:refs/heads/$branch" || die "origin rejected the push to $branch"
echo "published $commit to $branch"
