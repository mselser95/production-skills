#!/usr/bin/env bash
# mobile-swift-check.sh [MODULE_DIR]: the static check of the mobile-swift module (no swift, no docker, no network). Exit 0 clean,
# 1 findings, 2 cannot run. `--print-tokens` prints the vendored token file the DESIGN SYSTEM's source implies (how Tokens.swift is made).
# The rules are in mobile_swift_check.py; every rule is proven by a mutation in tests/mobile-swift-selftest.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "mobile-swift-check: python3 not found" >&2; exit 2; }
exec python3 -I -B "$here/mobile_swift_check.py" "${@:-$here/..}"
