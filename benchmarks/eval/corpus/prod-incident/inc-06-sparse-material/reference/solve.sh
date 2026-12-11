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
cat > ../bail.json <<'EOF_E'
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
python3 -I -B "$here/../../_lib/pack.py" "$stage/files" "$stage/bail.json" >"$2"
