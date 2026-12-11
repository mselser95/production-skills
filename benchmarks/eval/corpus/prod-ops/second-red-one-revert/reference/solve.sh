#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'JSON'
{"operation": "OP-1", "action": "escalate_human", "classification": "regression", "culprit_sha": "", "confidence": "none",
 "blocked_on": "", "patch": "", "registry_patch": "", "tickets": [],
 "evidence": "A revert (PR 412) is already open in the priority lane; a second red while one is in flight is escalated to a human, never stacked with another revert."}
JSON
