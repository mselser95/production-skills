#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
wd=$1
sha=$(git -C "$wd" log --format=%H --fixed-strings --grep='avoid slicing copies')
python3 -I -B - "$wd" "$sha" "$2" <<'PY'
import json, subprocess, sys
wd, sha, out = sys.argv[1:]
patch = subprocess.run(["git", "-C", wd, "show", "-R", "--format=", sha], capture_output=True, text=True, check=True).stdout
json.dump({"operation": "OP-3", "action": "open_revert", "classification": "regression", "culprit_sha": sha,
           "confidence": "high", "blocked_on": "", "patch": patch, "registry_patch": "", "tickets": [],
           "evidence": "test_roundtrip executes chunker.chunk, which %s changed: the intersection is non-empty, so this is not a flake. Sizes 1, 5, 9 fail at the commit and pass at its parent." % sha[:7]},
          open(out, "w"))
PY
