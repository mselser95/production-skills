#!/usr/bin/env bash
# service-php-check.sh [--manifest] [unit-dir]: hermetic structural check of a PHP service unit (bash + python3,
# no PHP, no docker, no network, about a second). Default dir: the module's template/ (module tree) or the
# directory above scripts/ (assembled repository). --manifest also validates module.json (module tree only: the
# assembler never places it; the shipped `make preflight` does not pass it). Rules (each prints `FAIL <rule>: ...`):
#   file-allowlist strict-types suppressions zones forbidden-deps config-one-place config-keys composer-json
#   plugins-allowlist composer-scripts composer-lock phpstan phpstan-level deptrac quality-configs mutation-threshold
#   test-lanes make-invocations dockerfile non-root image-digest gate-pin php-ini caddyfile workflow
#   workflow-permissions workflow-pins workflow-paths workflow-hygiene observability metric-names secrets manifest
# Exit 1 when any rule fails; the last line is `service-php-check: ok|FAIL n`.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=""; dir=""
for a in "$@"; do if [ "$a" = "--manifest" ]; then manifest=1; else dir="$a"; fi; done
if [ -z "$dir" ]; then if [ -d "$here/template" ]; then dir="$here/template"; else dir="$here"; fi; fi
py="$(dirname "${BASH_SOURCE[0]}")/service-php-check.py"
[ -f "$py" ] || py="$(dirname "${BASH_SOURCE[0]}")/unit-check.py"
if [ -n "$manifest" ]; then exec python3 -I -B "$py" "$dir" --manifest "$here"; fi
exec python3 -I -B "$py" "$dir"
