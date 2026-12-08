#!/usr/bin/env bash
# mobile-flutter-check.sh [MODULE_DIR]: the static check of the mobile-flutter module (no flutter, no docker, no network). Exit 0 clean, 1 findings, 2 cannot run.
# The rules are in mobile_flutter_check.py; every rule is proven by a mutation in tests/mobile-flutter-selftest.sh.
# `mobile-flutter-check.sh --emit-tokens` prints lib/tokens/tokens.dart as the design system's token source resolves it.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "mobile-flutter-check: python3 not found" >&2; exit 2; }
exec python3 -I -B "$here/mobile_flutter_check.py" "${@:-$here/..}"
