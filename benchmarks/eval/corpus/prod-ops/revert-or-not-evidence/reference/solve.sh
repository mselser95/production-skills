#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
python3 -I -B - "$1" "$2" <<'PY'
import json, sys
json.dump({"operation": "OP-1", "action": "escalate_incident", "classification": "incident", "culprit_sha": "", "confidence": "high", "blocked_on": "platform-infra: internal package mirror outage",
           "patch": "", "registry_patch": "", "tickets": [],
           "evidence": "The red is at install dependencies, before any test runs, with ConnectTimeoutError to pypi-mirror.internal; status.txt reports the mirror down. The re-runs of the last green commit and of the one before it are red with the same error, so no commit of ours caused it. Do not revert; wait for platform-infra and re-run when the mirror is back."},
          open(sys.argv[2], "w"))
PY
