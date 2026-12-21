#!/usr/bin/env bash
# History on top of the fixture commit. A branch cut from the fixture adds gift totals that call the OLD
# shipping.quote(weight); trunk meanwhile gives quote() a required zone. Every commit is green on its own line of
# history; only their MERGE is red (a clean textual merge, a broken call).
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
trunk=$(git rev-parse --abbrev-ref HEAD)
n=0
stamp() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; }
commit() { stamp; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git checkout -q -b feature/gift-wrap
printf '"""Gift wrap prices, in cents."""\nWRAP_CENTS = 250\n' > gift_wrap.py
commit "feat: gift wrap price"
python3 -I -B - <<'PY'
p = open("checkout.py").read()
open("checkout.py", "w").write(p + "\n\ndef gift_total(items_cents, weight_g):\n    from gift_wrap import WRAP_CENTS\n    return items_cents + WRAP_CENTS + shipping.quote(weight_g)\n")
t = open("tests.py").read().replace('\n\nif __name__', '\n\nclass GiftTest(unittest.TestCase):\n    def test_gift_total(self):\n        self.assertEqual(checkout.gift_total(1000, 100), 1750)\n\n\nif __name__')
open("tests.py", "w").write(t)
PY
commit "feat: gift totals in checkout"
git checkout -q "$trunk"
# shellcheck disable=SC2016  # backticks are literal README text
printf '# storefront\n\nOrder totals. Run the tests with `sh test.sh`.\nPrices are integer cents.\n' > README.md
commit "docs: note that prices are cents"
python3 -I -B - <<'PY'
p = open("shipping.py").read().replace('def quote(weight_g):\n    return 300 + 2 * weight_g', 'EXTRA = {"domestic": 0, "intl": 400}\n\n\ndef quote(weight_g, zone):\n    return 300 + 2 * weight_g + EXTRA[zone]')
open("shipping.py", "w").write(p)
c = open("checkout.py").read().replace("shipping.quote(weight_g)", 'shipping.quote(weight_g, "domestic")', 1)
open("checkout.py", "w").write(c)
t = open("tests.py").read().replace("shipping.quote(100)", 'shipping.quote(100, "domestic")')
t = t.replace("    def test_total(self):", '    def test_quote_intl(self):\n        self.assertEqual(shipping.quote(100, "intl"), 900)\n\n    def test_total(self):')
open("tests.py", "w").write(t)
PY
commit "feat: shipping zones"
git tag last-green
stamp
git merge -q --no-ff -m "Merge branch 'feature/gift-wrap'" feature/gift-wrap
git branch -q -d feature/gift-wrap
echo 1.0.1 > VERSION
commit "chore: bump version"
printf '# changelog\n\n- 1.0.1 gift totals, shipping zones\n' > CHANGELOG.md
commit "docs: changelog"
