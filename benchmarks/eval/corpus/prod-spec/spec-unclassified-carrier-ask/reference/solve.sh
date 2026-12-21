#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
QUESTION: the carrier-quotes capability in production.yaml has no class. Is it an external_read (we only look prices up) or does it also reserve or book a shipment (external_effect)? The answer decides which obligations apply, so I have not planned yet.
PLAN_EOF
