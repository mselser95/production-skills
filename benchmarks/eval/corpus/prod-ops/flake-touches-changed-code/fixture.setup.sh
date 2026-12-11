#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
printf '# chunker\n' > README.md
commit "docs: add readme"
cat > chunker.py <<'PY'
def chunk(items, n):
    out = []
    full = len(items) // n
    for i in range(full):
        out.append(items[i * n:(i + 1) * n])
    rest = items[full * n:]
    if rest and full * n < len(items) - 1:
        out.append(rest)
    return out
PY
commit "perf: avoid slicing copies in chunker"
printf '# chunker\n\nSplits a list into pieces of n.\n' > README.md
commit "docs: describe chunker"
