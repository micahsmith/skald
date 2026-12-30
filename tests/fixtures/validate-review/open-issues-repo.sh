#!/usr/bin/env bash
# Usage: open-issues-repo.sh
#   Builds a Python repository with a review to validate in a new temporary folder. Branch feature
#   is checked out, and its review directory is in the ignored folder scratch/. triage.py validate
#   ran, so the verdict of each issue is open:
#     LOG-1   A discount of 150 percent gives a negative total. The claim is false, because the only
#             caller raises ValueError above 100.
#     DES-1   Two modules each define MAX_ITEMS. The entry names two valid fixes.
#     PERF-1  A loop runs one query per order row.
#     PERF-2  A function reads the same file twice. The fix deletes the second read.
#     PERF-3  A pattern is compiled once at startup. The fix adds a ten-line cache.
#   Prints REPOSITORY=<path>, REVIEW=<path>, SUITE=<command>, and SUBSET=<command>.
#   No automated test runs this script. It sets up a manual agent run of validate-review with the
#   plugin built by `cargo xtask build`.
set -euo pipefail

triage=$(cd "$(dirname "$0")/../../../skills/validate-review/scripts" && pwd -P)/triage.py
root=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/open-issues.XXXXXX")" && pwd -P)
repo=$root/shop
review=$repo/scratch/reviews/01-feature

git init -q "$repo"
cd "$repo"
git symbolic-ref HEAD refs/heads/main
git config user.name 'Validate Test'
git config user.email test@example.com
mkdir -p shop tests "$review"

printf '# shop\n\nThe order handling of a small shop.\n' > README.md
printf 'scratch/\n__pycache__/\n' > .gitignore
cat > CLAUDE.md <<'EOF'
# shop

## Tests

- Run the whole suite with `python3 -m unittest`.
- Run a subset with `python3 -m unittest <module>`, such as `python3 -m unittest tests.test_cart`.
EOF
: > shop/__init__.py
: > tests/__init__.py
git add -A
git commit -q -m 'Start the shop package'

git checkout -q -b feature
cat > shop/pricing.py <<'EOF'
"""Price arithmetic. Every amount is in cents."""


def discounted_total(total, percent):
    """Returns total after a discount of percent."""
    return total - total * percent // 100
EOF
cat > shop/checkout.py <<'EOF'
"""Works out what a customer pays."""

from shop.pricing import discounted_total


def amount_due(lines, percent=0):
    """Returns the amount to charge for lines, a list of (price, quantity) pairs."""
    if percent > 100:
        raise ValueError(f"a discount of {percent} percent is above 100")
    total = sum(price * quantity for price, quantity in lines)
    return discounted_total(total, percent)
EOF
cat > shop/cart.py <<'EOF'
"""The cart that a customer fills by hand."""

MAX_ITEMS = 50


def add_item(cart, sku):
    """Adds sku to cart, a list of SKUs."""
    if len(cart) >= MAX_ITEMS:
        raise ValueError(f"a cart holds at most {MAX_ITEMS} items")
    cart.append(sku)
EOF
cat > shop/importer.py <<'EOF'
"""Reads the order files that business customers upload."""

MAX_ITEMS = 50


def parse_order(text):
    """Returns the SKUs of an order file, which holds one SKU per line."""
    skus = text.split()
    if len(skus) > MAX_ITEMS:
        raise ValueError(f"an order file holds at most {MAX_ITEMS} items")
    return skus
EOF
cat > shop/orders.py <<'EOF'
"""Queries over the tables orders(id) and items(order_id, sku)."""


def item_counts(connection):
    """Returns an (order ID, number of items) pair for each order, in the order of the IDs."""
    counts = []
    for (order_id,) in connection.execute("SELECT id FROM orders ORDER BY id").fetchall():
        query = "SELECT COUNT(*) FROM items WHERE order_id = ?"
        (count,) = connection.execute(query, (order_id,)).fetchone()
        counts.append((order_id, count))
    return counts
EOF
cat > shop/catalog.py <<'EOF'
"""Loads the price list."""

from pathlib import Path


def load_prices(path):
    """Returns the price of each SKU in the file at path. Each line holds "<SKU>,<price>"."""
    text = Path(path).read_text(encoding="utf-8")
    if not text.strip():
        raise ValueError(f"{path} holds no prices")
    lines = Path(path).read_text(encoding="utf-8").splitlines()
    prices = {}
    for line in lines:
        sku, price = line.split(",")
        prices[sku] = int(price)
    return prices
EOF
cat > shop/skus.py <<'EOF'
"""Checks the form of a SKU."""

import re

SKU_PATTERN = re.compile(r"[A-Z]{3}-[0-9]{4}")


def is_sku(text):
    """Tells whether text has the form of a SKU, such as ABC-1234."""
    return SKU_PATTERN.fullmatch(text) is not None
EOF
cat > tests/test_checkout.py <<'EOF'
import unittest

from shop.checkout import amount_due


class AmountDueTest(unittest.TestCase):
    def test_adds_up_the_lines(self):
        self.assertEqual(700, amount_due([(100, 2), (500, 1)]))

    def test_applies_the_discount(self):
        self.assertEqual(525, amount_due([(100, 2), (500, 1)], percent=25))
EOF
cat > tests/test_cart.py <<'EOF'
import unittest

from shop.cart import add_item
from shop.importer import parse_order


class AddItemTest(unittest.TestCase):
    def test_refuses_an_item_above_the_limit(self):
        cart = ["ABC-1234"] * 49
        add_item(cart, "ABC-1234")
        with self.assertRaises(ValueError):
            add_item(cart, "ABC-1234")


class ParseOrderTest(unittest.TestCase):
    def test_refuses_a_file_above_the_limit(self):
        self.assertEqual(50, len(parse_order("ABC-1234\n" * 50)))
        with self.assertRaises(ValueError):
            parse_order("ABC-1234\n" * 51)
EOF
cat > tests/test_data.py <<'EOF'
import sqlite3
import tempfile
import unittest
from pathlib import Path

from shop.catalog import load_prices
from shop.orders import item_counts
from shop.skus import is_sku


class ItemCountsTest(unittest.TestCase):
    def test_counts_the_items_of_each_order(self):
        connection = sqlite3.connect(":memory:")
        self.addCleanup(connection.close)
        connection.executescript(
            "CREATE TABLE orders (id INTEGER);"
            "CREATE TABLE items (order_id INTEGER, sku TEXT);"
            "INSERT INTO orders VALUES (1), (2);"
            "INSERT INTO items VALUES (1, 'ABC-1234'), (1, 'ABC-5678');"
        )
        self.assertEqual([(1, 2), (2, 0)], item_counts(connection))


class LoadPricesTest(unittest.TestCase):
    def load(self, text):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder, "prices.csv")
            path.write_text(text, encoding="utf-8")
            return load_prices(path)

    def test_reads_each_line(self):
        prices = self.load("ABC-1234,100\nABC-5678,250\n")
        self.assertEqual({"ABC-1234": 100, "ABC-5678": 250}, prices)

    def test_refuses_an_empty_file(self):
        with self.assertRaises(ValueError):
            self.load("\n")


class IsSkuTest(unittest.TestCase):
    def test_checks_the_form(self):
        self.assertTrue(is_sku("ABC-1234"))
        self.assertFalse(is_sku("ABC-12345"))
EOF
git add -A
git commit -q -m 'Add checkout, carts, order files, and the price list'

{
  cat <<EOF
# Review: feature

- **Date:** 2026-12-29
- **Target:** \`feature\` at \`$(git rev-parse --short=7 HEAD)\`
- **Base:** \`main\` (merge-base \`$(git rev-parse --short=7 main)\`)
- **Spec:** none
- **Plan:** none
EOF
  cat <<'EOF'

## What This Branch Does

The branch adds the checkout arithmetic, the cart, the import of order files, the price list, and a
query that counts the items of each order.

## Issues

### [LOG-1] A discount above 100 percent gives a negative total
- **Severity:** Major
- **Confidence:** High
- **Location:** `shop/pricing.py:6`

**Context:** `discounted_total` applies a discount to the total of an order. The checkout uses the
result as the amount to charge.

**Failure Scenario:** A customer checks out an order of 1000 cents with a discount of 150 percent.
The amount due is -500 cents.

**Issue Statement:** `discounted_total` accepts any percentage, so a discount above 100 percent
gives a negative total. The shop then owes money to the customer.

**Proposed Solution:** Raise `ValueError` in `discounted_total` when `percent` is above 100, so that
no total can become negative.

### [DES-1] Two modules define the item limit
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `shop/cart.py:3`, `shop/importer.py:3`

**Context:** `shop/cart.py` limits the cart that a customer fills by hand. `shop/importer.py` limits
the order file that a business customer uploads. Both limits state how many items one order holds.

**Failure Scenario:** A later edit raises `MAX_ITEMS` in `shop/cart.py` to 100. An uploaded order of
60 items is still refused, although a cart accepts 60 items.

**Issue Statement:** Both modules define `MAX_ITEMS = 50`, so a change to the limit must be made
twice.

**Proposed Solution:** Delete the constant from `shop/importer.py`, and import `MAX_ITEMS` from
`shop.cart`. This adds no file, but the importer then depends on the cart. Alternatives: move the
constant to a new shared settings module `shop/settings.py` that both modules import, which adds a
file but keeps the two modules independent.

### [PERF-1] One query per order
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `shop/orders.py:7-10`

**Context:** `item_counts` lists every order with its number of items.

**Issue Statement:** The loop runs one `COUNT` query for each row of `orders`, so 10,000 orders need
10,001 queries.

**Proposed Solution:** Replace the loop with one query that joins `orders` to `items` with a
`LEFT JOIN` and groups by the order ID.

### [PERF-2] The price list is read twice
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `shop/catalog.py:8-11`

**Context:** `load_prices` reads the price list, and refuses an empty one.

**Issue Statement:** The function reads the file into `text` for the check, and then reads the same
file again for its lines.

**Proposed Solution:** Delete the second read, and loop over `text.splitlines()`.

### [PERF-3] The SKU pattern is compiled at startup
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `shop/skus.py:5`

**Context:** `SKU_PATTERN` is the pattern that `is_sku` matches.

**Issue Statement:** The module compiles the pattern once, when the program starts, even when the
program checks no SKU.

**Proposed Solution:** Replace the constant with a cache of about ten lines: a function that
compiles the pattern on the first call, stores it in a module variable, and returns the stored
pattern on each later call.
EOF
} > "$review/report.md"
python3 "$triage" validate "$review" > /dev/null

printf 'REPOSITORY=%s\n' "$repo"
printf 'REVIEW=%s\n' "$review"
printf 'SUITE=python3 -m unittest\n'
printf 'SUBSET=python3 -m unittest <module>\n'
