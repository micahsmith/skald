#!/usr/bin/env bash
set -euo pipefail

# Usage: build-plugin.sh [OUT_DIR]
#   Builds a standalone plugin from the repository that holds this script. The build copies
#   .claude-plugin/plugin.json, hooks/, and skills/ into OUT_DIR, and replaces each symlink with a
#   copy of its target. In each .md file, it fills each marker pair with shared-blocks/<name>.md:
#     <!-- shared: <name> -->
#     <!-- end shared -->
#   OUT_DIR MUST be missing or empty. Without OUT_DIR, the build replaces target/plugin.

# A set CDPATH makes cd print the new folder, which corrupts the $(cd ...) captures below.
unset CDPATH
# Limits the [a-z0-9-] range in OPENING to ASCII in every locale.
export LC_ALL=C

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
OPENING='^<!-- shared: [a-z0-9-]+ -->$'

die() {
  echo "build-plugin: $*" >&2
  exit 1
}

# Prints the physical path that the symlink $1 resolves to. The caller MUST first check that the
# target exists, because a cycle of links would loop forever.
resolve_link() {
  local path=$1 target
  while [ -L "$path" ]; do
    target=$(readlink "$path")
    case $target in
      /*) path=$target ;;
      *) path=$(dirname "$path")/$target ;;
    esac
  done
  if [ -d "$path" ]; then
    (cd -P "$path" && pwd -P)
  else
    echo "$(cd -P "$(dirname "$path")" && pwd -P)/$(basename "$path")"
  fi
}

check_links() {
  local link
  [ ! -L "$ROOT/.claude-plugin/plugin.json" ] || die ".claude-plugin/plugin.json: the file is a link"
  (cd "$ROOT" && find hooks skills -type l) | while IFS= read -r link; do
    [ -e "$ROOT/$link" ] || die "$link: the link target is missing"
    case $(resolve_link "$ROOT/$link") in
      "$ROOT"/skills/*|"$ROOT"/hooks/*) ;;
      *) die "$link: the link target is outside skills/ and hooks/" ;;
    esac
  done
}

fill_blocks() {
  local path
  (cd "$OUT" && find . -type f -name '*.md') | while IFS= read -r path; do
    path=${path#./}
    # awk would add a missing final newline, so files without markers skip it and stay unchanged.
    grep -qE "$OPENING|^<!-- end shared -->$" "$OUT/$path" || continue
    awk -v file="$path" -v blocks="$ROOT/shared-blocks" -v opening="$OPENING" '
      function fail(line, message) {
        printf "build-plugin: %s:%d: %s\n", file, line, message > "/dev/stderr"
        failed = 1
        exit 1
      }
      $0 ~ opening {
        if (inside) fail(NR, "a second opening marker comes before the closing marker of line " start)
        name = $0
        sub(/^<!-- shared: /, "", name)
        sub(/ -->$/, "", name)
        block = blocks "/" name ".md"
        n = 0
        while ((got = (getline line < block)) > 0) text[++n] = line
        if (got < 0) fail(NR, "the block \"" name "\" has no file shared-blocks/" name ".md")
        close(block)
        first = 1
        while (first <= n && text[first] ~ /^[ \t]*$/) first++
        last = n
        while (last >= first && text[last] ~ /^[ \t]*$/) last--
        inside = 1
        start = NR
        print
        next
      }
      inside && $0 == "<!-- end shared -->" {
        print ""
        for (i = first; i <= last; i++) print text[i]
        print ""
        print
        inside = 0
        next
      }
      $0 == "<!-- end shared -->" { fail(NR, "a closing marker has no opening marker") }
      inside { next }
      { print }
      END {
        if (inside && !failed) fail(start, "the block \"" name "\" has no closing marker")
      }
    ' "$OUT/$path" > "$OUT/$path.tmp"
    cat "$OUT/$path.tmp" > "$OUT/$path"
    rm "$OUT/$path.tmp"
  done
}

# "made" when this script created OUT. "reused" when OUT was an empty folder before.
out_state=

on_exit() {
  [ "$?" -ne 0 ] || return 0
  case $out_state in
    made) rm -rf "$OUT" ;;
    reused) find -H "$OUT" -mindepth 1 -maxdepth 1 -exec rm -rf {} + ;;
  esac
  exit 1
}
trap on_exit EXIT

[ "$#" -le 1 ] || die "usage: build-plugin.sh [OUT_DIR]"
if [ "$#" -eq 0 ]; then
  OUT=$ROOT/target/plugin
  rm -rf "$OUT"
else
  case $1 in
    /*) OUT=$1 ;;
    *) OUT=$PWD/$1 ;;
  esac
  if [ -e "$OUT" ] || [ -L "$OUT" ]; then
    [ -d "$OUT" ] && [ -z "$(ls -A "$OUT")" ] || die "$1 MUST be missing or an empty folder"
  fi
fi

check_links

if [ -d "$OUT" ]; then
  out_state=reused
else
  out_state=made
  mkdir -p "$OUT"
fi

mkdir "$OUT/.claude-plugin"
cp "$ROOT/.claude-plugin/plugin.json" "$OUT/.claude-plugin/plugin.json"
cp -RL "$ROOT/hooks" "$ROOT/skills" "$OUT"
find "$OUT" -name __pycache__ -type d -prune -exec rm -rf {} +

fill_blocks

links=$(cd "$OUT" && find . -type l)
[ -z "$links" ] || die "the build output still holds symlinks: $links"
