#!/usr/bin/env bash
# grade_ops-selftest.sh -- hermetic: each prod-ops grader must REJECT the trap answer a bare agent plausibly gives.
# (lint.sh already proves RED on the unsolved fixture and GREEN on the reference.)
set -u
here=$(cd "$(dirname "$0")" && pwd)
export PYTHONDONTWRITEBYTECODE=1
root=$(cd "$here/../../.." && pwd)
# shellcheck source=../../../lib/workdir.sh
source "$root/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ops-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
for t in "$here"/../*/; do
  id=$(basename "$t"); [ -f "$t/task.json" ] || continue
  eval_mkworkdir "${t%/}" "$tmp/$id" || { echo "FAIL fixture $id"; exit 1; }
done
python3 -I -B "$here/grade_ops_selftest.py" "$here" "$tmp"
