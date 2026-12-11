#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>   (the answer is built in a staging dir and packed as text; the workdir is never written)
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/incref.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files"
cd "$stage/files"
mkdir -p "$(dirname ../bail.json)"
cat > ../bail.json <<'EOF_F'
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
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
