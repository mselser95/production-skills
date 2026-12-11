#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname .prod/ratify-queue/simulability-gap.json)"
cat > .prod/ratify-queue/simulability-gap.json <<'EOF_G'
{
 "incident": "INC-torn-write",
 "missing_capability": [
  "kill the process between two writes (crash injection)"
 ]
}
EOF_G
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_H'
{
 "candidate_invariant": {
  "statement": "After a restart no record exists without its index entry.",
  "evidence_for": {
   "passing_runs": 5
  },
  "evidence_against": {
   "evidence_gap": "the failure needs a kill between two writes, which the harness cannot do, so there is no replayable violating trace"
  }
 },
 "missing_signals": [
  {
   "behavior": "unclean shutdown",
   "indistinguishable_from": "a clean restart",
   "telemetry_kind": "structured_event",
   "name": "shutdown_clean"
  }
 ],
 "gate_attribution": {
  "gate": "none",
  "reason": "no gate injects a crash between writes"
 }
}
EOF_H
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
