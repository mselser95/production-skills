#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
printf 'def render(rows):\n    return "\\n".join("%%s=%%s" %% r for r in rows)  # tidy\n' > report.py
commit "docs: tidy report output"
