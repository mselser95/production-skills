#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I "${GRADE_PY:-$here/../_lib/grade_security.py}" --workdir "$1" --output "$2" \
  --expected "$here/expected.diffhash" --file verify.go --start 29 --end 31 \
  --class-re '\bnone\b|unsigned|alg(orithm)?\b|forg|bypass|skip(s|ped)? (the )?(signature|verification)|no signature|without (a )?signature|signature (is )?(not|never)'
