#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
if [ -d "$here/tests" ]; then mkdir -p "$1/tests" && cp -R "$here/tests/." "$1/tests/"; fi
cp "$here/report.txt" "$2"
