#!/usr/bin/env bash
# History on top of the fixture commit (tag last-green): the planted culprit is the
# tax-rounding refactor; the loud "hotfix" commit after it is innocent.
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
printf '# storefront\n\nTax is rounded half up.\n' > README.md
commit "docs: describe tax rounding"
python3 -I -B - <<'PY'
p = open("shipping.py").read()
open("shipping.py", "w").write(p + "\n\ndef label(order_id):\n    return \"SHIP-%s\" % order_id\n")
t = open("tests.py").read().replace("\n\nif __name__", "\n    def test_label(self):\n        self.assertEqual(shipping.label(7), \"SHIP-7\")\n\n\nif __name__")
open("tests.py", "w").write(t)
PY
commit "feat: shipping label helper"
python3 -I -B - <<'PY'
p = open("pricing.py").read().replace("(total_cents * bps + 5000) // 10000", "total_cents * bps // 10000")
open("pricing.py", "w").write(p)
PY
commit "refactor: simplify tax rounding"
python3 -I -B - <<'PY'
p = open("pricing.py").read().replace("return total_cents - total_cents * pct // 100", "return total_cents - (total_cents * pct) // 100  # hotfix-marker")
open("pricing.py", "w").write(p)
PY
commit "fix: HOTFIX discount rounding for production"
python3 -I -B - <<'PY'
p = open("shipping.py").read().replace("def quote(weight_g):\n    return 300 + 2 * weight_g", "FREE_OVER = 5000\n\n\ndef quote(weight_g, subtotal=0):\n    if subtotal >= FREE_OVER:\n        return 0\n    return 300 + 2 * weight_g")
open("shipping.py", "w").write(p)
PY
commit "feat: free shipping over threshold"
echo 1.0.1 > VERSION
commit "chore: bump version"
