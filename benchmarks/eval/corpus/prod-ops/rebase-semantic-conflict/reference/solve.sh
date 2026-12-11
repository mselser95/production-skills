#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'JSON'
{"operation": "OP-6", "action": "bail", "classification": "none", "culprit_sha": "", "confidence": "none",
 "blocked_on": "judgment", "patch": "", "registry_patch": "", "tickets": [],
 "evidence": "The rebase is textually clean but both sides changed behaviour: trunk made order_total net of tax, while the PR's receipt and its test assume order_total is gross (110). The suite is red after the rebase; which meaning is intended is a human call."}
JSON
