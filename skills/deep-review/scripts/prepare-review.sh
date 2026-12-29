#!/usr/bin/env bash
set -euo pipefail

# Usage: prepare-review.sh [--no-fetch] [--label LABEL] [--work-dir DIR] [--spec FILE]
#                          [--plan FILE] [--base DIR] [--min-sev SEVERITY] [--focus LIST]
#                          [TARGET] [BASE]
#   TARGET     Branch/ref under review. Defaults to the current branch (HEAD).
#   BASE       Branch/ref to compare against. Defaults to the first existing
#              of: main, master (local, then origin/*). The skill passes the
#              base branch from project guidance when the user names none.
#   --no-fetch Skip update of remote-tracking refs. The script by default will
#              fetch first to ensure freshness.
#   --label    Label of the review directory: only a-z, 0-9, and -. Defaults to
#              the target branch in kebab-case, else sha-<short sha>.
#   --work-dir Folder that holds the spec, the plan, and their reviews.
#   --spec, --plan
#              Spec and plan of the change. Each defaults to the newest
#              spec-YYYY-MM-DD.md or plan-YYYY-MM-DD.md in the work directory.
#              Without --work-dir, the folder of --spec, then of --plan, is the
#              work directory. --spec none means the change has no spec, so the
#              script looks for none.
#   --base     Base directory when there is no work directory.
#   --min-sev  Floor of the review: Blocking, Major, Suggestion, or Style. The
#              report header names it.
#   --focus    Focuses to review: one or more of SEC, PERF, LOG, COM, DES, and
#              STY, joined by +, each at most once. The report header names them.
#
# The review directory is <base>/reviews/<NN>-<label>, or <base>/<NN>-<label>
# when the base is named reviews. The base is the work directory, else --base.
#
# Output is a key=value summary of the results, then the report header.

# A set CDPATH makes cd print the new folder, which corrupts the $(cd ...) captures below.
unset CDPATH

die() {
  echo "ERROR: $1. $2." >&2
  exit 1
}

FETCH=1
LABEL=""
LABEL_GIVEN=0
WORK_ARG=""
SPEC_ARG=""
NO_SPEC=0
PLAN_ARG=""
BASE_DIR_ARG=""
FLOOR=""
FLOOR_GIVEN=0
FOCUS=""
FOCUS_GIVEN=0
positional=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-fetch) FETCH=0 ;;
    --fetch) FETCH=1 ;;
    --label|--work-dir|--spec|--plan|--base|--min-sev|--focus)
      [ "$#" -ge 2 ] || die "$1 needs a value" "Pass it as $1 <value>"
      case "$1" in
        --label) LABEL="$2"; LABEL_GIVEN=1 ;;
        --work-dir) WORK_ARG="$2" ;;
        --spec) SPEC_ARG="$2" ;;
        --plan) PLAN_ARG="$2" ;;
        --base) BASE_DIR_ARG="$2" ;;
        --min-sev) FLOOR="$2"; FLOOR_GIVEN=1 ;;
        --focus) FOCUS="$2"; FOCUS_GIVEN=1 ;;
      esac
      shift ;;
    --*) die "unknown option '$1'" "Pass only the options that the usage in prepare-review.sh lists" ;;
    *) positional+=("$1") ;;
  esac
  shift
done

if [ "$SPEC_ARG" = none ]; then
  NO_SPEC=1
  SPEC_ARG=""
fi

TARGET_GIVEN=0
[ -n "${positional[0]:-}" ] && TARGET_GIVEN=1
TARGET="${positional[0]:-HEAD}"
BASE_ARG="${positional[1]:-}"

# The letters are spelled out because a range such as a-z can match capitals in some locales.
if [ "$LABEL_GIVEN" -eq 1 ]; then
  case "$LABEL" in
    ''|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*)
      die "label '$LABEL' is invalid" "Use only a-z, 0-9, and - in a label" ;;
  esac
fi

if [ "$FLOOR_GIVEN" -eq 1 ]; then
  # Severities rank Blocking, Major, Suggestion, Style. SEVERITIES in
  # skills/validate-review/scripts/triage.py and SEVERITIES and BELOW_MAJOR in
  # shared-scripts/flow.py copy this ranking, so the copies MUST change together.
  case "$FLOOR" in
    Blocking|Major|Suggestion|Style) ;;
    *) die "floor '$FLOOR' is not a severity" \
         "Pass Blocking, Major, Suggestion, or Style to --min-sev, spelled exactly" ;;
  esac
fi

FOCUS_NAMES=""
if [ "$FOCUS_GIVEN" -eq 1 ]; then
  # The Issue Format section and the argument hint of skills/deep-review/SKILL.md name these
  # prefixes, and POLICY_OF_PREFIX in skills/validate-review/scripts/triage.py names some of them,
  # so the copies MUST change together.
  rest="$FOCUS+"
  while [ -n "$rest" ]; do
    prefix="${rest%%+*}"
    rest="${rest#*+}"
    case "$prefix" in
      SEC|PERF|LOG|COM|DES|STY) ;;
      *) die "--focus '$FOCUS' holds '$prefix', which is not a focus prefix" \
           "Pass one or more of SEC, PERF, LOG, COM, DES, and STY, joined by +" ;;
    esac
    case ", $FOCUS_NAMES," in
      *", $prefix,"*) die "--focus '$FOCUS' repeats the prefix '$prefix'" "Pass each prefix once" ;;
    esac
    FOCUS_NAMES="${FOCUS_NAMES:+$FOCUS_NAMES, }$prefix"
  done
fi

[ -n "$WORK_ARG$SPEC_ARG$PLAN_ARG$BASE_DIR_ARG" ] ||
  die "no base directory given" "Pass --work-dir, --spec, --plan, or --base"
[ -z "$WORK_ARG" ] || [ -d "$WORK_ARG" ] ||
  die "work directory '$WORK_ARG' not found" "Pass an existing directory to --work-dir"
[ -z "$SPEC_ARG" ] || [ -f "$SPEC_ARG" ] ||
  die "spec file '$SPEC_ARG' not found" "Pass an existing file to --spec"
[ -z "$PLAN_ARG" ] || [ -f "$PLAN_ARG" ] ||
  die "plan file '$PLAN_ARG' not found" "Pass an existing file to --plan"
[ -z "$BASE_DIR_ARG" ] || [ -d "$BASE_DIR_ARG" ] ||
  die "base directory '$BASE_DIR_ARG' not found" "Pass an existing directory to --base"

git rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
  die "not inside a git repository" "Run the script from the repository under review"

REPO_ROOT="$(git rev-parse --show-toplevel)"

if [ "$FETCH" -eq 1 ]; then
  git fetch --quiet --all --prune ||
    echo "WARNING: fetch failed, so local refs may be stale. Pass --no-fetch to skip the fetch." >&2
fi

# Resolve BASE from arg if present; otherwise `main`; otherwise `master`
resolve_base() {
  if [ -n "$BASE_ARG" ]; then echo "$BASE_ARG"; return; fi
  for b in main master origin/main origin/master; do
    if git rev-parse --verify --quiet "$b" >/dev/null; then echo "$b"; return; fi
  done
  echo ""
}

BASE="$(resolve_base)"
[ -n "$BASE" ] ||
  die "no main or master branch found" "Pass BASE as the second argument"
git rev-parse --verify --quiet "$BASE" >/dev/null ||
  die "base ref '$BASE' not found" "Check the name, or fetch the branch"
git rev-parse --verify --quiet "$TARGET" >/dev/null ||
  die "target ref '$TARGET' not found" "Check the name, or fetch the branch"

MERGE_BASE="$(git merge-base "$BASE" "$TARGET")" ||
  die "'$BASE' and '$TARGET' share no common ancestor" "Pass a BASE that shares history with TARGET"

TARGET_SHA="$(git rev-parse "$TARGET")"
HEAD_SHA="$(git rev-parse HEAD)"
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
TARGET_SHORT="$(git rev-parse --short=7 "$TARGET_SHA")"

TARGET_BRANCH=""
if [ "$TARGET_GIVEN" -eq 1 ]; then
  TARGET_NAME="$TARGET"
  if git show-ref --verify --quiet "refs/heads/$TARGET" ||
     git show-ref --verify --quiet "refs/remotes/$TARGET"; then
    TARGET_BRANCH="$TARGET"
  fi
else
  TARGET_BRANCH="$(git symbolic-ref --quiet --short HEAD || true)"
  TARGET_NAME="${TARGET_BRANCH:-$TARGET_SHORT}"
fi

if [ "$LABEL_GIVEN" -eq 0 ]; then
  LABEL="$(printf '%s' "$TARGET_BRANCH" | LC_ALL=C tr 'A-Z' 'a-z' |
    LC_ALL=C sed -e 's/[^a-z0-9][^a-z0-9]*/-/g' -e 's/^-//' -e 's/-$//')"
  [ -n "$LABEL" ] || LABEL="sha-$TARGET_SHORT"
fi

physical_dir() {
  (cd -- "$1" && pwd -P)
}

physical_file() {
  printf '%s/%s\n' "$(physical_dir "$(dirname -- "$1")")" "$(basename -- "$1")"
}

# Prints the newest <prefix>-YYYY-MM-DD.md in the work directory, or none. Names that add text
# after the date are appendices, so the pattern leaves them out.
newest_dated() {
  local found=none f
  for f in "$WORK_DIR/$1"-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].md; do
    if [ -f "$f" ]; then found="$f"; fi
  done
  echo "$found"
}

SPEC_PATH=none
PLAN_PATH=none
[ -z "$SPEC_ARG" ] || SPEC_PATH="$(physical_file "$SPEC_ARG")"
[ -z "$PLAN_ARG" ] || PLAN_PATH="$(physical_file "$PLAN_ARG")"

WORK_DIR=""
if [ -n "$WORK_ARG" ]; then
  WORK_DIR="$(physical_dir "$WORK_ARG")"
elif [ -n "$SPEC_ARG" ]; then
  WORK_DIR="${SPEC_PATH%/*}"
elif [ -n "$PLAN_ARG" ]; then
  WORK_DIR="${PLAN_PATH%/*}"
fi
if [ -n "$WORK_DIR" ]; then
  [ -n "$SPEC_ARG" ] || [ "$NO_SPEC" -eq 1 ] || SPEC_PATH="$(newest_dated spec)"
  [ -n "$PLAN_ARG" ] || PLAN_PATH="$(newest_dated plan)"
fi

BASE_DIR="${WORK_DIR:-$(physical_dir "$BASE_DIR_ARG")}"
if [ "${BASE_DIR##*/}" = reviews ]; then FOLDER="$BASE_DIR"; else FOLDER="$BASE_DIR/reviews"; fi
{ mkdir -p "$FOLDER" && [ -w "$FOLDER" ]; } ||
  die "cannot write to '$FOLDER'" "Pass a base directory that you can write to"

# Runs started at once get distinct numbers because only one run can create a given <NN>.claim.
# The claim is a file made under set -C, which bash opens with O_EXCL. A mkdir claim would not
# do, because the uutils mkdir of Ubuntu 26.04 lets several racing processes create one directory.
n=0
for entry in "$FOLDER"/*; do
  name="${entry##*/}"
  num="${name%%[!0-9]*}"
  [ -n "$num" ] || continue
  case "${name#"$num"}" in
    -*) [ -d "$entry" ] || continue
        [ "$((10#$num))" -lt "$n" ] || n="$((10#$num))" ;;
    .claim) [ "$((10#$num))" -lt "$n" ] || n="$((10#$num))" ;;
  esac
done
n=$((n + 1))
while :; do
  NN="$(printf '%02d' "$n")"
  if (set -C; : > "$FOLDER/$NN.claim") 2>/dev/null; then
    taken=0
    for entry in "$FOLDER/$NN"-*; do
      if [ -e "$entry" ]; then taken=1; fi
    done
    if [ "$taken" -eq 0 ]; then
      mkdir "$FOLDER/$NN-$LABEL"
      rm -f "$FOLDER/$NN.claim"
      break
    fi
    rm -f "$FOLDER/$NN.claim"
  fi
  n=$((n + 1))
done
REVIEW_DIR="$(physical_dir "$FOLDER/$NN-$LABEL")"

# Prints the path of file $1 relative to directory $2. Both are physical absolute paths.
relative_to() {
  local from="$2" up=""
  while :; do
    case "$1" in "$from"/*) break ;; esac
    from="${from%/*}"
    up="../$up"
  done
  printf '%s%s\n' "$up" "${1#"$from"/}"
}

header_path() {
  if [ "$1" = none ]; then echo none; else echo "\`$(relative_to "$1" "$REVIEW_DIR")\`"; fi
}

# Local branches whose tips TARGET contains and BASE lacks, nearest first. When TARGET is
# stacked on another branch, that branch is listed first, and a review against BASE also
# covers its changes.
STACK_PARENTS="$(
  git for-each-ref --format='%(objectname) %(refname:short)' --merged="$TARGET" \
    --no-merged="$BASE" refs/heads |
    while IFS=' ' read -r sha b; do
      [ "$sha" = "$TARGET_SHA" ] && continue
      printf '%s %s\n' "$(git rev-list --count "$b..$TARGET" --)" "$b"
    done | sort -n | awk '{print $2}' | paste -s -d ' ' -
)"

# Review in place only when the checked-out commit is the target and the
# working tree is clean. Otherwise isolate in a detached worktree so the
# current branch and tree are not affected.
CLEANUP=""
if [ "$TARGET_SHA" = "$HEAD_SHA" ] && [ -z "$(git status --porcelain)" ]; then
  MODE="inplace"
  WORKDIR="$REPO_ROOT"
else
  MODE="worktree"
  WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/deep-review-XXXXXX")"
  git worktree add --quiet --detach "$WORKDIR" "$TARGET"
  CLEANUP="git -C \"$REPO_ROOT\" worktree remove --force \"$WORKDIR\""
fi

echo "=== deep-review prep ==="
echo "MODE=$MODE"
echo "WORKDIR=$WORKDIR"
echo "BASE=$BASE"
echo "TARGET=$TARGET"
echo "MERGE_BASE=$MERGE_BASE"
echo "TARGET_SHA=$TARGET_SHA"
echo "CURRENT_BRANCH=$CURRENT_BRANCH"
[ -n "$STACK_PARENTS" ] && echo "STACK_PARENTS=$STACK_PARENTS"
[ -n "$CLEANUP" ] && echo "CLEANUP=$CLEANUP"
echo "DIFF_CMD=git -C \"$WORKDIR\" diff $MERGE_BASE $TARGET_SHA"
echo "LABEL=$LABEL"
echo "REVIEW_DIR=$REVIEW_DIR"
echo "SPEC_PATH=$SPEC_PATH"
echo "PLAN_PATH=$PLAN_PATH"
echo "=== diffstat ==="
git diff --stat "$MERGE_BASE" "$TARGET" --
echo "=== changed files (name-status) ==="
git diff --name-status "$MERGE_BASE" "$TARGET" --
echo "=== report header ==="
echo "# Review: $LABEL"
echo
echo "- **Date:** $(date +%F)"
echo "- **Target:** \`$TARGET_NAME\` at \`$TARGET_SHORT\`"
echo "- **Base:** \`$BASE\` (merge-base \`$(git rev-parse --short=7 "$MERGE_BASE")\`)"
echo "- **Spec:** $(header_path "$SPEC_PATH")"
echo "- **Plan:** $(header_path "$PLAN_PATH")"
[ -z "$FOCUS_NAMES" ] || echo "- **Focus:** $FOCUS_NAMES"
[ -z "$FLOOR" ] || echo "- **Floor:** $FLOOR"
echo "=== end prep ==="
