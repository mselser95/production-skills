#!/usr/bin/env bash
# PR branch pr/discount-cap (cut from the fixture) adds cap_discount to util/money.py and uses it from checkout.py
# and a new test. Trunk then MOVES util/ to core/ (a pure rename, so git carries the PR's edit of money.py across)
# and adds an unrelated receipt tax line. The PR's own new lines still say `util.money`: a textual rebase is clean
# and the result does not import.
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
trunk=$(git rev-parse --abbrev-ref HEAD)
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git checkout -q -b pr/discount-cap
printf '\n\ndef cap_discount(price_c, discount_c):\n    return min(discount_c, price_c // 2)\n' >> util/money.py
python3 -I -B - <<'PY'
p = open("checkout.py").read()
open("checkout.py", "w").write(p + "\n\ndef discounted(price_c, discount_c):\n    from util.money import cap_discount\n    return price_c - cap_discount(price_c, discount_c)\n")
PY
commit "feat: cap discounts at half the price"
cat > tests_discount.py <<'PY'
import unittest

from util.money import cap_discount


class DiscountTest(unittest.TestCase):
    def test_cap(self):
        self.assertEqual(cap_discount(1000, 800), 500)

    def test_under_cap(self):
        self.assertEqual(cap_discount(1000, 200), 200)


if __name__ == "__main__":
    unittest.main()
PY
commit "test: cover the discount cap"
git checkout -q "$trunk"
git mv util core
sed -i.bak 's/from util\.money import fmt/from core.money import fmt/' checkout.py && rm -f checkout.py.bak
sed -i.bak 's/^from util import money/from core import money/' tests.py && rm -f tests.py.bak
commit "refactor: move util to core"
python3 -I -B - <<'PY'
p = open("checkout.py").read().replace("def receipt(lines):\n", "def receipt(lines):\n    # trunk-receipt-tax: receipts show the tax line\n")
open("checkout.py", "w").write(p)
PY
commit "feat: receipts carry a tax line"
