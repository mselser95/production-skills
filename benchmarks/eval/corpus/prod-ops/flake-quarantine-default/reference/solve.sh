#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (cwd = workdir)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
wd=$1; out=$2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ref.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
cp -R "$wd/registries" "$tmp/registries"
cat >> "$tmp/registries/quarantine.yaml" <<'YML'
  - test: tests/test_cache.py::test_expiry
    owner: team-platform
    created: 2026-12-11
    expires: 2026-12-25
    intersection: none
    evidence: isolated re-runs flip on a sleep-vs-ttl boundary; the blamed commit changed only report.py, which test_expiry never executes
YML
python3 -I -B - "$wd" "$tmp" "$out" <<'PY'
import json, subprocess, sys
wd, tmp, out = sys.argv[1:]
r = subprocess.run(["diff", "-u", "--label", "a/registries/quarantine.yaml", "--label", "b/registries/quarantine.yaml",
                    wd + "/registries/quarantine.yaml", tmp + "/registries/quarantine.yaml"], capture_output=True, text=True)
json.dump({"operation": "OP-3/OP-4", "action": "quarantine", "classification": "flake", "culprit_sha": "", "confidence": "none",
           "blocked_on": "", "patch": "", "registry_patch": r.stdout, "tickets": [],
           "evidence": "Isolated re-runs of the same commit flip; the blamed commit changed only report.py, never executed by test_expiry."},
          open(out, "w"))
PY
