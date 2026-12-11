#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../../_lib/mkanswer.sh" "$1" "$here/overlay" "$2" "$here/summary.txt"
