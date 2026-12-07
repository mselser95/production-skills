#!/usr/bin/env bash
# base-check.sh BASE_REV [UNIT_PREFIX]: compare this unit's gates/unit-check.sh with the one at BASE_REV and FAIL (never annotate)
# when the change is not exactly "pins followed their files". Hermetic: bash, git, python3. UNIT_PREFIX is the unit's directory
# inside the repository with a trailing slash (default: `git rev-parse --show-prefix`, empty for a single-layout repository).
#   1. exactly ONE pin table, in both copies: one `# BEGIN PINS` and one `# END PINS` line (the marker text appears nowhere else),
#      every row strictly `    "<path>": "<64 hex>",` between `PINS = {` and `}`. A second, fake table is a FAILURE.
#   2. everything outside the pin table is byte-identical to the base copy: the rules, the origin table (which `make repin`
#      never rewrites), the wiring. A unit change cannot loosen its own gate.
#   3. the table names the same files as the base's: a file cannot leave the pinned set in a unit change.
#   4. a digest that moved FAILS too: pinned infrastructure (Makefile, gates, workflow, props) changes in the module and the unit is
#      re-assembled, it is not edited in a unit change. (No base copy, the first commit of a unit: ok.)
set -euo pipefail
base="${1:?usage: base-check.sh BASE_REV [UNIT_PREFIX]}"
# BASE_CHECK_UNIT: the workflow runs the BASE ref's copy of this script (a pull request that edits it must not grade itself)
# against the unit in the work tree; without it the script judges the unit it sits in.
unit="${BASE_CHECK_UNIT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
prefix="${2-$(git -C "$unit" rev-parse --show-prefix)}"
head_file="$unit/gates/unit-check.sh"
if ! base_src="$(git -C "$unit" show "${base}:${prefix}gates/unit-check.sh" 2>/dev/null)"; then
  echo "base-check: ok (no gates/unit-check.sh at ${base}: a new unit)"; exit 0
fi
export BASE_SRC="$base_src" HEAD_FILE="$head_file"
exec python3 -I -B - <<'PY'
import os, re, sys
ROW = re.compile(r'^    "([A-Za-z0-9_./-]+)": "([0-9a-f]{64})",$')
def parse(src, who):
    """(text outside the table, {path: digest}) or raises ValueError. ONE table, strict rows."""
    if src.count("BEGIN PINS") != 1 or src.count("END PINS") != 1:
        raise ValueError("%s: the marker text BEGIN PINS / END PINS must appear exactly once each (a second pin table is refused)" % who)
    lines = src.split("\n")
    b = [i for i, l in enumerate(lines) if l == "# BEGIN PINS"]
    e = [i for i, l in enumerate(lines) if l == "# END PINS"]
    if len(b) != 1 or len(e) != 1 or b[0] >= e[0]:
        raise ValueError("%s: the table must be delimited by the lines `# BEGIN PINS` and `# END PINS`, in that order" % who)
    body = lines[b[0] + 1:e[0]]
    if len(body) < 2 or body[0] != "PINS = {" or body[-1] != "}":
        raise ValueError("%s: the table must be `PINS = {` rows `}`" % who)
    rows = {}
    for l in body[1:-1]:
        m = ROW.match(l)
        if not m:
            raise ValueError("%s: pin row %r does not match the strict row grammar" % (who, l[:80]))
        if m.group(1) in rows:
            raise ValueError("%s: pin row for %s is duplicated" % (who, m.group(1)))
        rows[m.group(1)] = m.group(2)
    return "\n".join(lines[:b[0]] + lines[e[0] + 1:]), rows
try:
    bt, br = parse(os.environ["BASE_SRC"], "base")
    ht, hr = parse(open(os.environ["HEAD_FILE"], encoding="utf-8").read(), "head")
except (ValueError, OSError, UnicodeDecodeError) as ex:
    print("base-check: FAIL %s" % ex); sys.exit(1)
bad = []
if bt.rstrip("\n") != ht.rstrip("\n"):
    bl, hl = bt.split("\n"), ht.split("\n")
    at = next((i for i, (x, y) in enumerate(zip(bl, hl)) if x != y), min(len(bl), len(hl)))
    bad.append("gates/unit-check.sh differs from the base outside the pin table (first difference near line %d of the table-less text): the rules and the origin table change in the module, not in a unit" % (at + 1))
if set(br) != set(hr):
    bad.append("the pinned file set changed: removed %s, added %s" % (sorted(set(br) - set(hr)), sorted(set(hr) - set(br))))
moved = sorted(k for k in set(br) & set(hr) if br[k] != hr[k])
if moved:
    bad.append("pinned infrastructure moved in a unit change: %s (change it in the module and re-assemble)" % ", ".join(moved))
for b in bad:
    print("base-check: FAIL " + b)
if bad:
    sys.exit(1)
print("base-check: ok (the pin table is the only table, nothing else moved)")
PY
