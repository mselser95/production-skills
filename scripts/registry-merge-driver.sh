#!/usr/bin/env bash
# registry-merge-driver.sh %O %A %B -- git merge driver for the registry files: union the three sides, then
# registry-dedupe.py (higher count wins). An ambiguous duplicate leaves the file unmerged (rc 1 = conflict).
# Enable once per clone:  git config merge.registry.driver 'scripts/registry-merge-driver.sh %O %A %B'
# provenance: candidate; ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
base="$1" ours="$2" theirs="$3"
git merge-file --union "$ours" "$base" "$theirs" || exit 1
python3 -I -B "$here/registry-dedupe.py" "$ours" >&2
