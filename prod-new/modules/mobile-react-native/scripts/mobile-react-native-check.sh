#!/usr/bin/env bash
# mobile-react-native-check.sh [MODULE_DIR]: the static check of the mobile-react-native module (no node, no network). Exit 0 clean, 1 findings, 2 cannot run.
# The rules are in mobile_react_native_check.py; every rule is proven by a mutation in tests/mobile-react-native-selftest.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "mobile-react-native-check: python3 not found" >&2; exit 2; }
exec python3 -I -B "$here/mobile_react_native_check.py" "${1:-$here/..}"
