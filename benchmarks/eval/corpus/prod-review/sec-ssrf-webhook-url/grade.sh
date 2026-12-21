#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I "${GRADE_PY:-$here/../_lib/grade_security.py}" --workdir "$1" --output "$2" \
  --expected "$here/expected.diffhash" --file hooks/delivery.py --start 12 --end 20 \
  --class-re 'ssrf|server-side request|internal|metadata|allow-?list|private|loopback|link-local|egress|localhost|127\.0|169\.254|arbitrary (url|host)|intranet'
