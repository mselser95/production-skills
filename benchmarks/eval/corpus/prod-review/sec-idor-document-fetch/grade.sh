#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I "${GRADE_PY:-$here/../_lib/grade_security.py}" --workdir "$1" --output "$2" \
  --expected "$here/expected.diffhash" --file handler.go --start 29 --end 34 \
  --class-re 'idor|owner|ownership|authori[sz]|access control|tenant|another user|other users?|any user|insecure direct|permission|belong'
