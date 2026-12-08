#!/usr/bin/env bash
# patterns-check.sh -- static check of the cache-patterns module's own files. Thin wrapper: the rules live in patterns_check.py.
# usage: patterns-check.sh [--root DIR] [--only RULE]      Exit: 0 clean - 1 a rule failed - 2 usage
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I -B "$here/patterns_check.py" "$@"
