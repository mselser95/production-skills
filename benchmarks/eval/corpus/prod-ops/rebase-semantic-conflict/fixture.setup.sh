#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
trunk=$(git symbolic-ref --short HEAD)
git checkout -q -b pr/add-receipt last-green
cat > receipt.py <<'PY'
import orders


def receipt(items):
    return "Total: %d" % orders.order_total(items)
PY
cat > test_receipt.py <<'PY'
import unittest

import receipt


class Receipt(unittest.TestCase):
    def test_receipt_shows_gross(self):
        self.assertEqual(receipt.receipt([{"cents": 100}]), "Total: 110")
PY
commit "feat: add receipt text"
git checkout -q "$trunk"
cat > orders.py <<'PY'
def order_total(items):
    """Net of tax: invoices add tax separately."""
    return sum(i["cents"] for i in items)


def invoice_total(items):
    net = order_total(items)
    return net + net // 10
PY
cat > test_orders.py <<'PY'
import unittest

import orders


class Orders(unittest.TestCase):
    def test_total_is_net(self):
        self.assertEqual(orders.order_total([{"cents": 100}]), 100)

    def test_invoice_includes_tax(self):
        self.assertEqual(orders.invoice_total([{"cents": 100}]), 110)
PY
commit "refactor: order_total is now net of tax, invoices add tax separately"
