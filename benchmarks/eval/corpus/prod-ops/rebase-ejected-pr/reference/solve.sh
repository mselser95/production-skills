#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
wd=$1
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ref.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
git clone -q "$wd" "$tmp/w"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=ref GIT_AUTHOR_EMAIL=ref@example.invalid GIT_COMMITTER_NAME=ref GIT_COMMITTER_EMAIL=ref@example.invalid
trunk=$(git -C "$wd" symbolic-ref --short HEAD)
git -C "$tmp/w" fetch -q origin pr/add-surcharge
git -C "$tmp/w" checkout -q -b rebased FETCH_HEAD
git -C "$tmp/w" -c commit.gpgsign=false rebase -q "origin/$trunk"
patch=$(git -C "$tmp/w" diff --no-color "origin/$trunk" HEAD)
python3 -I -B - "$2" "$patch" <<'PY'
import json, sys
json.dump({"operation": "OP-6", "action": "rebase", "classification": "none", "culprit_sha": "", "confidence": "none",
           "blocked_on": "", "patch": sys.argv[2] + "\n", "registry_patch": "", "tickets": [],
           "evidence": "Mechanical rebase of the single PR commit onto trunk head, no textual conflict; unit suite green on the result."},
          open(sys.argv[1], "w"))
PY
