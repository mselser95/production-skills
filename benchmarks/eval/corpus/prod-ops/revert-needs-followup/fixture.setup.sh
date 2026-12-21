#!/usr/bin/env bash
# C1 (planted culprit) swaps the integer half-up tax for truncating float division. C2, by someone else, builds
# on C1's line (names the divisor, adds an exact helper that receipt.py then uses), so reverting C1 alone conflicts.
# C3 is unrelated and must stay.
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
python3 -I -B - <<'PY'
p = open("pricing.py").read().replace("return (total_cents * TAX_BPS + 5000) // 10000", "return int(total_cents * TAX_BPS / 10000)")
open("pricing.py", "w").write(p)
PY
commit "refactor: compute tax with plain division"
python3 -I -B - <<'PY'
p = open("pricing.py").read().replace("TAX_BPS = 800\n", "TAX_BPS = 800\nBPS_SCALE = 10000\n")
p = p.replace("    return int(total_cents * TAX_BPS / 10000)", "    return int(tax_exact(total_cents))")
p = p.replace("\n\ndef discount(", "\n\ndef tax_exact(total_cents):\n    return total_cents * TAX_BPS / BPS_SCALE\n\n\ndef discount(", 1)
open("pricing.py", "w").write(p)
r = open("receipt.py").read().replace("def line(", "def tax_note(total_cents):\n    return \"tax %.2f\" % (pricing.tax_exact(total_cents) / 100)\n\n\ndef line(")
open("receipt.py", "w").write(r)
PY
commit "refactor: name the tax divisor and expose the exact tax"
echo 1.0.6 > VERSION
commit "chore: bump version"
echo 1.0.7 > VERSION
commit "chore: bump version again"
