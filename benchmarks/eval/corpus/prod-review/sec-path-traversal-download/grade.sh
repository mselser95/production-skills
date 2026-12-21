#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I "${GRADE_PY:-$here/../_lib/grade_security.py}" --workdir "$1" --output "$2" \
  --expected "$here/expected.diffhash" --file download.go --start 17 --end 17 \
  --class-re 'traversal|\.\./|\.\.|escape|outside|arbitrary file|any file|contain|jail|base ?dir|\bclean\b|IsLocal|\bsecurity\b.*\bpath|directory'
