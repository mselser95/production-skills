#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
cat > calc.py <<'PY'
def bulk_total(prices):
    return sum(prices) + 1


def clamp(x, lo, hi):
    return max(lo, min(hi, x))
PY
commit "feat: bulk rounding"
cat > calc.py <<'PY'
def bulk_total(prices):
    return sum(prices) + 1


def clamp(x, lo, hi):
    return min(lo, max(hi, x))
PY
commit "feat: add clamp helper"
