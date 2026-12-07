#!/usr/bin/env bash
# service-php-repin.sh [unit-dir]: after a DELIBERATE edit of a pinned infrastructure file (Makefile, unit.mk, Dockerfile,
# image.lock, gates/*, the workflow, docker/*, phpstan.neon, deptrac.yaml, infection.json5, phpunit.xml.dist, the formatter
# config), recompute the sha256 pins inside the check and refresh the unit's copy gates/unit-check.py. Review the diff of
# this script's own output like any other change: it is the one place a pin moves.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "${1:-}" ]; then d="$(cd "$1" && pwd)"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
py="$here/scripts/service-php-check.py"
pins="$(python3 -I -B "$py" "$d" --print-pins)"
python3 -I -B - "$py" "$pins" <<'PY'
import re, sys
p, pins = sys.argv[1], sys.argv[2]
s = open(p).read()
s = re.sub(r"# PINS-BEGIN\n.*?# PINS-END", lambda m: "# PINS-BEGIN\nPINS = " + pins.replace("\n", "\n") + "\n# PINS-END", s, flags=re.S)
open(p, "w").write(s)
PY
if [ -d "$d/gates" ]; then cp "$py" "$d/gates/unit-check.py"; fi
echo "repinned $(grep -c '"' <<<"$pins") entries"
