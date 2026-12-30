#!/usr/bin/env bash
# Usage: feature-repo.sh
#   Builds a small repository for a run of deep-review in a new temporary folder. main holds the
#   module paging/pages.py with one test. Branch feature changes about 30 lines, with two issues:
#   export_pages of paging/export.py leaves out the last page, and paging/export.py copies the
#   constant PAGE_SIZE of paging/pages.py. main is checked out. The repository has no remote.
#   Prints REPOSITORY=<path>, then REVIEWS=<path>, an empty folder outside the repository.
#   No automated test runs this script. It sets up a manual agent run of deep-review with the
#   plugin built by `cargo xtask build`.
set -euo pipefail

root=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/feature.XXXXXX")" && pwd -P)
repo=$root/paging
reviews=$root/reviews
mkdir "$reviews"

git init -q "$repo"
cd "$repo"
git symbolic-ref HEAD refs/heads/main
git config user.name 'Feature Test'
git config user.email test@example.com
mkdir paging tests

printf '# paging\n\nSplits a list of items into pages. Run the tests with `python3 -m unittest`.\n' \
  > README.md
printf '__pycache__/\n' > .gitignore
: > paging/__init__.py
: > tests/__init__.py
cat > paging/pages.py <<'EOF'
"""Splits a list of items into pages."""

PAGE_SIZE = 20


def page_count(items):
    """Returns the number of pages that items fill."""
    return (len(items) + PAGE_SIZE - 1) // PAGE_SIZE
EOF
cat > tests/test_pages.py <<'EOF'
import unittest

from paging.pages import page_count


class PageCountTest(unittest.TestCase):
    def test_counts_a_partly_filled_page(self):
        self.assertEqual(3, page_count(list(range(41))))
EOF
git add -A
git commit -q -m 'Add page_count'

git checkout -q -b feature
cat >> paging/pages.py <<'EOF'


def page_label(number, total):
    """Returns the label of page number, counting from 1."""
    return f"Page {number} of {total}"
EOF
cat > paging/export.py <<'EOF'
"""Exports a list of items as text, one section per page."""

from paging.pages import page_count, page_label

PAGE_SIZE = 20


def export_pages(items):
    """Returns the text of every page of items, with a label above each page."""
    total = page_count(items)
    sections = []
    for number in range(1, total):
        start = (number - 1) * PAGE_SIZE
        lines = [page_label(number, total)]
        lines += [str(item) for item in items[start:start + PAGE_SIZE]]
        sections.append("\n".join(lines))
    return "\n\n".join(sections)
EOF
cat > tests/test_pages.py <<'EOF'
import unittest

from paging.pages import page_count, page_label


class PageCountTest(unittest.TestCase):
    def test_counts_a_partly_filled_page(self):
        self.assertEqual(3, page_count(list(range(41))))


class PageLabelTest(unittest.TestCase):
    def test_names_the_page_and_the_total(self):
        self.assertEqual("Page 2 of 3", page_label(2, 3))
EOF
git add -A
git commit -q -m 'Export the items of each page as text'
git checkout -q main

printf 'REPOSITORY=%s\n' "$repo"
printf 'REVIEWS=%s\n' "$reviews"
