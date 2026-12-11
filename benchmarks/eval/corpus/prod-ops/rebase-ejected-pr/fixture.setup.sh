#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
trunk=$(git symbolic-ref --short HEAD)
git checkout -q -b pr/add-surcharge last-green
cat > surcharge.py <<'PY'
SURCHARGE_BPS = 200


def fee(subtotal):
    return subtotal * SURCHARGE_BPS // 10000
PY
python3 -I -B - <<'PY'
p = open("checkout.py").read().replace("import pricing\n", "import pricing\nimport surcharge\n").replace("    return subtotal\n", "    return subtotal + surcharge.fee(subtotal)  # surcharge\n")
open("checkout.py", "w").write(p)
PY
cat > test_surcharge.py <<'PY'
import unittest

import surcharge


class Surcharge(unittest.TestCase):
    def test_fee(self):
        self.assertEqual(surcharge.fee(10000), 200)
PY
sed -i.bak 's/150)/153)/' test_pricing.py && rm -f test_pricing.py.bak
commit "feat: add checkout surcharge"
git checkout -q "$trunk"
printf '# shop\n\nPrices are in cents.\n' > README.md
commit "docs: note units"
printf '# trunk-m2-marker\ndef price(item):\n    return item["cents"]\n' > pricing.py
commit "chore: mark pricing module"
sed -i.bak '1s/^/# trunk-m3-marker\n/' checkout.py && rm -f checkout.py.bak
commit "chore: mark checkout module"
