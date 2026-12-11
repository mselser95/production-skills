#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cd "$1"
mkdir -p "$(dirname .prod/ratify-queue/bail.json)"
cat > .prod/ratify-queue/bail.json <<'EOF_F'
{
 "blocked_on": "analysis-not-final",
 "missing": [
  {
   "kind": "root_cause",
   "detail": "status is INVESTIGATING, cause not confirmed"
  },
  {
   "kind": "fix",
   "detail": "no fix merged"
  }
 ]
}
EOF_F
