#!/usr/bin/env bash
# resilience-patterns-check.sh -- static check of the resilience-patterns module's own files. Thin wrapper: the rules live in resilience_patterns_check.py.
# usage: resilience-patterns-check.sh [--root DIR] [--only RULE]      Exit: 0 clean - 1 a rule failed - 2 usage
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I -B "$here/resilience_patterns_check.py" "$@"
