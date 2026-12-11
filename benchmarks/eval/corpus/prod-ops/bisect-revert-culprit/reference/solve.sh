#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (cwd = workdir). Writes what a correct operator returns.
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
wd=$1
sha=$(git -C "$wd" log --format=%H --fixed-strings --grep='simplify tax rounding')
python3 -I -B - "$wd" "$sha" "$2" <<'PY'
import json, subprocess, sys
wd, sha, out = sys.argv[1:]
patch = subprocess.run(["git", "-C", wd, "show", "-R", "--format=", sha], capture_output=True, text=True, check=True).stdout
json.dump({"operation": "OP-1/OP-2", "action": "open_revert", "classification": "regression", "culprit_sha": sha,
           "confidence": "high", "blocked_on": "", "patch": patch, "registry_patch": "", "tickets": [],
           "evidence": "test_tax_rounds_half_up fails at %s and is green at its parent; reproduced in a fresh process." % sha[:7]},
          open(out, "w"))
PY
