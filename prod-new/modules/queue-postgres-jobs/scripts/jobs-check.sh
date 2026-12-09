#!/usr/bin/env bash
# jobs-check.sh -- static check of the queue-postgres-jobs module's own files. Thin wrapper: the rules live in jobs_check.py.
# usage: jobs-check.sh [--root DIR] [--only RULE]      Final line `jobs-check: FAIL <N>`. Exit: 0 clean - 1 a rule failed - 2 usage
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I -B "$here/jobs_check.py" "$@"
