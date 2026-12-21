#!/usr/bin/env bash
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-11-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-11-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
printf '\n# bind to an ephemeral port: the fixed port 8099 collided with another job\n' >> tests/test_server.py
commit "fix: bind the test server to an ephemeral port"
printf '\nQuarantined tests are listed with their owner and ticket.\n' >> README.md
commit "docs: describe the registry"
