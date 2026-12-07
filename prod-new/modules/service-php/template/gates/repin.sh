#!/usr/bin/env bash
# repin.sh: after a DELIBERATE edit of a pinned file or of composer.lock, recompute the sha256 tables inside
# gates/unit-check.py (PINS for files, LOCK for locked packages). The diff of that file is the review surface: the base-ref
# check prints every moved pin. Run from the unit directory or pass it: gates/repin.sh [unit-dir]
set -euo pipefail
d="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)"
pins="$(python3 -I -B "$d/gates/unit-check.py" "$d" --print-pins)"
python3 -I -B - "$d/gates/unit-check.py" "$pins" <<'PY'
import json, re, sys
p, pins = sys.argv[1], json.loads(sys.argv[2])
s = open(p).read()
for tag, name, key in (("PINS", "PINS", "files"), ("LOCK", "LOCKPINS", "lock")):
    blk = "# %s-BEGIN\n%s = %s\n# %s-END" % (tag, name, json.dumps(pins[key], indent=4, sort_keys=True), tag)
    s, n = re.subn(r"# %s-BEGIN\n.*?# %s-END" % (tag, tag), lambda m: blk, s, flags=re.S)
    assert n == 1, tag
open(p, "w").write(s)
PY
echo "repinned: $(python3 -I -B "$d/gates/unit-check.py" "$d" --print-pins | grep -c '": "')"
