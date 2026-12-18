#!/usr/bin/env bash
# Usage: seeded-repo.sh
#   Builds the repository of the end-to-end fix run in a new temporary folder. Branch seeded adds
#   textkit/lines.py to main, with two issues that no test covers: number_lines drops the last line
#   of its input (Major), and collapse_whitespace duplicates normalize_space of textkit/words.py
#   (Suggestion). The bare remote origin holds main and seeded. main is checked out, and the ignored
#   folder scratch/ exists, so that a run puts its reviews in scratch/reviews/.
#   Prints REPOSITORY=<path>, then MAJOR= and SUGGESTION=, each as <file> <function>.
set -euo pipefail

root=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/seeded.XXXXXX")" && pwd -P)
repo=$root/textkit

git init -q "$repo"
cd "$repo"
git symbolic-ref HEAD refs/heads/main
git config user.name 'Seeded Test'
git config user.email test@example.com
mkdir textkit tests scratch

printf '# textkit\n\nSmall helpers for text.\n' > README.md
# git add -A in the run's commit steps would otherwise commit the bytecode that the suite writes.
printf 'scratch/\n__pycache__/\n' > .gitignore
cat > CLAUDE.md <<'EOF'
# textkit

## Tests

- Run the whole suite with `python3 -m unittest`.
- Run a subset with `python3 -m unittest <module>`, such as `python3 -m unittest tests.test_words`.
EOF
: > textkit/__init__.py
: > tests/__init__.py
cat > textkit/words.py <<'EOF'
"""Helpers for the words of a text."""


def normalize_space(text):
    """Returns text with each run of whitespace replaced by one space, and no space at either end."""
    return " ".join(text.split())


def count_words(text):
    """Returns the number of words in text."""
    return len(text.split())
EOF
cat > tests/test_words.py <<'EOF'
import unittest

from textkit.words import count_words, normalize_space


class NormalizeSpaceTest(unittest.TestCase):
    def test_collapses_runs_and_trims(self):
        self.assertEqual("a b c", normalize_space("  a \t b\n\nc  "))

    def test_empty_text(self):
        self.assertEqual("", normalize_space(""))


class CountWordsTest(unittest.TestCase):
    def test_counts_words(self):
        self.assertEqual(3, count_words("one two\nthree"))

    def test_empty_text(self):
        self.assertEqual(0, count_words("   "))
EOF
git add -A
git commit -q -m 'Add textkit with word helpers'

git checkout -q -b seeded
cat > textkit/lines.py <<'EOF'
"""Helpers for the lines of a text."""


def collapse_whitespace(line):
    """Returns line with each run of whitespace replaced by one space, and no space at either end."""
    return " ".join(line.split())


def tidy_lines(text):
    """Returns the lines of text, each with its whitespace collapsed."""
    return [collapse_whitespace(line) for line in text.splitlines()]


def number_lines(text):
    """Returns the lines of text, each prefixed with its number and a tab, counting from 1."""
    lines = text.splitlines()
    return [f"{number}\t{line}" for number, line in enumerate(lines[:-1], start=1)]
EOF
git add -A
git commit -q -m 'Add line helpers'
git checkout -q main

git init -q --bare "$root/origin.git"
git remote add origin "$root/origin.git"
git push -q origin main seeded
git fetch -q origin

printf 'REPOSITORY=%s\n' "$repo"
printf 'MAJOR=textkit/lines.py number_lines\n'
printf 'SUGGESTION=textkit/lines.py collapse_whitespace\n'
