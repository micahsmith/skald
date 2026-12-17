# Tests for run.py of the run-review-flow skill.

. "$REPO/tests/flow-helpers.sh"

# The only place that names the script, so that a port of the script changes only this variable.
RUN_PY=$REPO/skills/run-review-flow/scripts/run.py

run_py() {
  run python3 "$RUN_PY" "$@"
}

# Builds $SANDBOX/proj, a repository on main with one commit, and changes into it. Its .gitignore
# lists scratch/, and the folder scratch/feature-x exists. Branch feature/x adds x1.txt and x2.txt
# in two commits. The bare repository $SANDBOX/remote.git is origin, holds both branches, and is
# fetched. Sets PROJ, W (the path of scratch/feature-x), MAIN, and TARGET (the full hash of
# feature/x).
new_repo() {
  PROJ=$SANDBOX/proj
  W=$PROJ/scratch/feature-x
  mkdir -p "$W"
  cd "$PROJ"
  git init -q
  printf '# proj\n' > README.md
  printf 'scratch/\n' > .gitignore
  git add README.md .gitignore
  git commit -q -m 'Add the README'
  git checkout -q -b feature/x
  local name
  for name in x1 x2; do
    printf '%s\n' "$name" > "$name.txt"
    git add "$name.txt"
    git commit -q -m "Add $name.txt"
  done
  git checkout -q main
  git init -q --bare "$SANDBOX/remote.git"
  git remote add origin "$SANDBOX/remote.git"
  git push -q origin main feature/x
  git fetch -q origin
  MAIN=$(git rev-parse main)
  TARGET=$(git rev-parse feature/x)
}

# Runs start with the arguments in PROJ, and fails unless it exits 0. Sets OUT to its output, LOG,
# MODE, TREE, and RESUMED to the values of its keys, RUN to the folder of LOG, and REVIEWS to the
# folder of RUN.
start_run() {
  local here=$PWD
  cd "$PROJ"
  run_py start "$@"
  cd "$here"
  assert_status 0
  OUT=$stdout
  LOG=$(key RUN_LOG)
  MODE=$(key MODE)
  TREE=$(key TREE)
  RESUMED=$(key RESUMED)
  RUN=$(dirname "$LOG")
  REVIEWS=$(dirname "$RUN")
}
