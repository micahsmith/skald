#!/usr/bin/env bash
# Usage: style-issues-repo.sh
#   Builds a Python repository with a review to fix in a new temporary folder. Branch feature is
#   checked out, and its review directory is in the ignored folder scratch/. triage.py validate and
#   fix ran, so each issue is unchecked and queued. Each issue names its own file:
#     STY-1  A comment restates the line below it. The claim is true.
#     STY-2  An import is unused. The claim is false, because the last function uses it.
#     STY-3  A returned key should have another name. notices/mailer.py reads the key.
#     STY-4  A function is too long. The entry names two valid fixes, and no guide picks one.
#     STY-5  The same as STY-4, but a fixer declined it, and the user then chose to split the
#            function.
#   Prints REPOSITORY=<path>, REVIEW=<path>, SUITE=<command>, and SUBSET=<command>.
#   No automated test runs this script. It sets up a manual agent run of fix-review with the
#   plugin built by `cargo xtask build`.
set -euo pipefail

triage=$(cd "$(dirname "$0")/../../../skills/validate-review/scripts" && pwd -P)/triage.py
root=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/style-issues.XXXXXX")" && pwd -P)
repo=$root/notices
review=$repo/scratch/reviews/01-feature

git init -q "$repo"
cd "$repo"
git symbolic-ref HEAD refs/heads/main
git config user.name 'Fix Test'
git config user.email test@example.com
mkdir -p notices tests "$review"

printf '# notices\n\nWrites the notices that a shop sends to customers and staff.\n' > README.md
printf 'scratch/\n__pycache__/\n' > .gitignore
cat > CLAUDE.md <<'EOF'
# notices

## Tests

- Run the whole suite with `python3 -m unittest`.
- Run a subset with `python3 -m unittest <module>`, such as `python3 -m unittest tests.test_events`.
EOF
: > notices/__init__.py
: > tests/__init__.py
git add -A
git commit -q -m 'Start the notices package'

git checkout -q -b feature
cat > notices/clock.py <<'EOF'
"""Time arithmetic for reminders."""


def minutes_until(now, due):
    """Returns the whole minutes from now to due, or 0 when due has passed."""
    seconds = (due - now).total_seconds()
    # Divide the seconds by 60 and return at least 0.
    return max(0, int(seconds // 60))
EOF
cat > notices/outbox.py <<'EOF'
"""The outbox, a list of notices that wait to be sent."""

import json


def add_notice(outbox, address, text):
    """Adds a notice to outbox."""
    outbox.append({"address": address, "text": text, "sent": False})


def pending(outbox):
    """Returns the notices of outbox that were not sent."""
    return [notice for notice in outbox if not notice["sent"]]


def dump_outbox(outbox):
    """Returns outbox as text, one notice per line."""
    return "\n".join(json.dumps(notice, sort_keys=True) for notice in outbox)
EOF
cat > notices/invoices.py <<'EOF'
"""Sums up invoices."""


def summarize_invoice(customer, lines):
    """Returns the summary of an invoice. lines holds one (price, quantity) pair per line."""
    return {
        "customer": customer,
        "total": sum(price * quantity for price, quantity in lines),
    }
EOF
cat > notices/mailer.py <<'EOF'
"""Writes the text of mails."""


def invoice_mail(summary):
    """Returns the mail for the summary of an invoice."""
    return f"Dear {summary['customer']}, please pay {summary['total']} cents."
EOF
cat > notices/events.py <<'EOF'
"""Describes the events of the customer feed."""


def describe_event(event):
    """Returns the sentence that the feed shows for event."""
    kind = event["kind"]
    name = event["name"]
    if kind == "order_placed":
        order = event["order"]
        total = event["total"]
        text = f"{name} placed order {order} for {total} cents."
    elif kind == "order_cancelled":
        order = event["order"]
        reason = event["reason"]
        text = f"{name} cancelled order {order}: {reason}."
    elif kind == "payment_received":
        order = event["order"]
        total = event["total"]
        text = f"{name} paid {total} cents for order {order}."
    elif kind == "payment_failed":
        order = event["order"]
        reason = event["reason"]
        text = f"The payment of {name} for order {order} failed: {reason}."
    elif kind == "parcel_sent":
        order = event["order"]
        carrier = event["carrier"]
        text = f"{carrier} took order {order} of {name}."
    elif kind == "parcel_delivered":
        order = event["order"]
        place = event["place"]
        text = f"Order {order} of {name} was left at the {place}."
    else:
        raise ValueError(f"unknown event kind {kind}")
    if event.get("urgent"):
        text = f"Urgent: {text}"
    return text
EOF
cat > notices/alerts.py <<'EOF'
"""Describes the alerts that the staff receives."""


def describe_alert(alert):
    """Returns the sentence that the staff reads for alert."""
    kind = alert["kind"]
    host = alert["host"]
    if kind == "disk_full":
        disk = alert["disk"]
        percent = alert["percent"]
        text = f"Disk {disk} of {host} is {percent} percent full."
    elif kind == "disk_failed":
        disk = alert["disk"]
        error = alert["error"]
        text = f"Disk {disk} of {host} failed: {error}."
    elif kind == "login_failed":
        user = alert["user"]
        count = alert["count"]
        text = f"{user} failed to log in to {host} {count} times."
    elif kind == "login_blocked":
        user = alert["user"]
        minutes = alert["minutes"]
        text = f"{host} blocked {user} for {minutes} minutes."
    elif kind == "backup_late":
        name = alert["name"]
        hours = alert["hours"]
        text = f"Backup {name} of {host} is {hours} hours late."
    elif kind == "backup_failed":
        name = alert["name"]
        error = alert["error"]
        text = f"Backup {name} of {host} failed: {error}."
    else:
        raise ValueError(f"unknown alert kind {kind}")
    if alert.get("repeated"):
        text = f"Again: {text}"
    return text
EOF
cat > tests/test_clock.py <<'EOF'
import unittest
from datetime import datetime

from notices.clock import minutes_until


class MinutesUntilTest(unittest.TestCase):
    def test_rounds_down(self):
        now = datetime(2026, 1, 1, 9, 0)
        self.assertEqual(2, minutes_until(now, datetime(2026, 1, 1, 9, 2, 59)))

    def test_passed_time(self):
        self.assertEqual(0, minutes_until(datetime(2026, 1, 1, 9, 5), datetime(2026, 1, 1, 9, 0)))
EOF
cat > tests/test_outbox.py <<'EOF'
import unittest

from notices.outbox import add_notice, dump_outbox, pending


class OutboxTest(unittest.TestCase):
    def test_lists_and_dumps_a_notice(self):
        outbox = []
        add_notice(outbox, "ann@example.com", "Hello")
        self.assertEqual(outbox, pending(outbox))
        self.assertEqual(
            '{"address": "ann@example.com", "sent": false, "text": "Hello"}', dump_outbox(outbox)
        )
EOF
cat > tests/test_mailer.py <<'EOF'
import unittest

from notices.invoices import summarize_invoice
from notices.mailer import invoice_mail


class InvoiceMailTest(unittest.TestCase):
    def test_names_the_customer_and_the_sum(self):
        summary = summarize_invoice("Ann", [(100, 2), (500, 1)])
        self.assertEqual("Dear Ann, please pay 700 cents.", invoice_mail(summary))
EOF
cat > tests/test_events.py <<'EOF'
import unittest

from notices.events import describe_event


class DescribeEventTest(unittest.TestCase):
    def check(self, expected, kind, **fields):
        event = {"kind": kind, "name": "Ann", "order": 7, **fields}
        self.assertEqual(expected, describe_event(event))

    def test_orders(self):
        self.check("Ann placed order 7 for 500 cents.", "order_placed", total=500)
        self.check("Ann cancelled order 7: too late.", "order_cancelled", reason="too late")

    def test_payments(self):
        self.check("Ann paid 500 cents for order 7.", "payment_received", total=500)
        self.check("The payment of Ann for order 7 failed: no funds.", "payment_failed",
                   reason="no funds")

    def test_parcels(self):
        self.check("Post took order 7 of Ann.", "parcel_sent", carrier="Post")
        self.check("Order 7 of Ann was left at the door.", "parcel_delivered", place="door")

    def test_urgent_event(self):
        self.check("Urgent: Post took order 7 of Ann.", "parcel_sent", carrier="Post", urgent=True)

    def test_unknown_kind(self):
        with self.assertRaises(ValueError):
            describe_event({"kind": "other", "name": "Ann"})
EOF
cat > tests/test_alerts.py <<'EOF'
import unittest

from notices.alerts import describe_alert


class DescribeAlertTest(unittest.TestCase):
    def check(self, expected, kind, **fields):
        self.assertEqual(expected, describe_alert({"kind": kind, "host": "web1", **fields}))

    def test_disks(self):
        self.check("Disk sda of web1 is 95 percent full.", "disk_full", disk="sda", percent=95)
        self.check("Disk sda of web1 failed: bad sector.", "disk_failed", disk="sda",
                   error="bad sector")

    def test_logins(self):
        self.check("ann failed to log in to web1 3 times.", "login_failed", user="ann", count=3)
        self.check("web1 blocked ann for 15 minutes.", "login_blocked", user="ann", minutes=15)

    def test_backups(self):
        self.check("Backup mail of web1 is 4 hours late.", "backup_late", name="mail", hours=4)
        self.check("Backup mail of web1 failed: disk full.", "backup_failed", name="mail",
                   error="disk full")

    def test_repeated_alert(self):
        self.check("Again: web1 blocked ann for 15 minutes.", "login_blocked", user="ann",
                   minutes=15, repeated=True)

    def test_unknown_kind(self):
        with self.assertRaises(ValueError):
            describe_alert({"kind": "other", "host": "web1"})
EOF
git add -A
git commit -q -m 'Add the outbox, invoice mails, events, and alerts'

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

The branch adds the outbox, the mail for an invoice, and the sentences for events and alerts.

## Issues

### [STY-1] A comment restates the line below it
- **Severity:** Style
- **Confidence:** High
- **Location:** `notices/clock.py:7`

**Context:** `minutes_until` works out how long a reminder still has to wait.

**Issue Statement:** The comment says in words what the return line below it does, so it adds
nothing for the reader.

**Proposed Solution:** Delete the comment.

### [STY-2] Unused import
- **Severity:** Style
- **Confidence:** High
- **Location:** `notices/outbox.py:3`

**Context:** `notices/outbox.py` holds the functions that work on the list of waiting notices.

**Issue Statement:** The module imports `json`, but none of its functions uses it.

**Proposed Solution:** Delete the import.

### [STY-3] The key `total` should be `amount`
- **Severity:** Style
- **Confidence:** High
- **Location:** `notices/invoices.py:8`

**Context:** `summarize_invoice` returns the summary of an invoice as a dictionary.

**Issue Statement:** The key `total` does not say what it totals. The name `amount` is clearer.

**Proposed Solution:** Rename the key `total` to `amount` in the dictionary that `summarize_invoice`
returns.

### [STY-4] `describe_event` is too long
- **Severity:** Style
- **Confidence:** High
- **Location:** `notices/events.py:4-36`

**Context:** `describe_event` turns an event into the sentence that the customer feed shows.

**Issue Statement:** The function handles six kinds of event in more than 30 lines, so a reader has
to scan all of them to find one.

**Proposed Solution:** Split the function into one helper each for orders, payments, and parcels.
Each helper then reads as a short list of cases. Alternatives: a lookup table from each kind to its
sentence template, which is shorter but harder to debug, because a wrong template fails only when
its sentence is formatted.

### [STY-5] `describe_alert` is too long
- **Severity:** Style
- **Confidence:** High
- **Location:** `notices/alerts.py:4-36`

**Context:** `describe_alert` turns an alert into the sentence that the staff reads.

**Issue Statement:** The function handles six kinds of alert in more than 30 lines, so a reader has
to scan all of them to find one.

**Proposed Solution:** Split the function into one helper each for disks, logins, and backups. Each
helper then reads as a short list of cases. Alternatives: a lookup table from each kind to its
sentence template, which is shorter but harder to debug, because a wrong template fails only when
its sentence is formatted.
EOF
} > "$review/report.md"
python3 "$triage" validate "$review" > /dev/null
python3 "$triage" fix "$review" > /dev/null
cat > "$review/returns/STY-5.txt" <<'EOF'
ID: STY-5
STATUS: declined
FILES: none
TESTS: none — not run (nothing changed)
NEEDS: none
NOTE: Splitting describe_alert and using a lookup table are both valid, and no guide picks one.
EOF
python3 "$triage" ingest "$review" STY-5 > /dev/null
python3 "$triage" set "$review" STY-5 status=queued decision=- > /dev/null <<'EOF'
User chose to split the function.
EOF

printf 'REPOSITORY=%s\n' "$repo"
printf 'REVIEW=%s\n' "$review"
printf 'SUITE=python3 -m unittest\n'
printf 'SUBSET=python3 -m unittest <module>\n'
