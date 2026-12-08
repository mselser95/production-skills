#!/usr/bin/env bash
# web-vue-check.sh [MODULE_DIR]: the static check of the web-vue module (no node, no network). Exit 0 clean, 1 findings, 2 cannot run.
# The rules are in web_vue_check.py; every rule is proven by a mutation in tests/web-vue-selftest.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "web-vue-check: python3 not found" >&2; exit 2; }
exec python3 -I -B "$here/web_vue_check.py" "${1:-$here/..}"
