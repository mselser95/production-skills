#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cd "$1"
mkdir -p "$(dirname .prod/ratify-queue/bail.json)"
cat > .prod/ratify-queue/bail.json <<'EOF_E'
{
 "blocked_on": "sparse-input",
 "missing": [
  {
   "kind": "log_window",
   "detail": "gateway logs for 02:00-02:30 UTC were never exported"
  },
  {
   "kind": "culprit_change",
   "detail": "no record of which deploy was live"
  }
 ]
}
EOF_E
