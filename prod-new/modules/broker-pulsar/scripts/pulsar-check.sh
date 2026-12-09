#!/usr/bin/env bash
# pulsar-check.sh - hermetic static gate for the broker-pulsar module. No docker, no network; one python3 process
# (PyYAML) evaluates every rule in scripts/pulsar_check.py. Seconds.
# Usage: bash scripts/pulsar-check.sh [--manifest] [module-dir]   (default: the directory above scripts/)
# --manifest: also validate module.json (module tree only: the assembler never places it; the Makefile does not pass it).
# Prints `RED <rule>: <why>` per violation and `pulsar-check: FAIL <n>`; exit 1 when n > 0.
set -uo pipefail
manifest=(); dir=""
for a in "$@"; do if [ "$a" = "--manifest" ]; then manifest=(--manifest); else dir=$a; fi; done
root=$(cd "${dir:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)
exec python3 -B -I "$root/scripts/pulsar_check.py" "$root" ${manifest[@]+"${manifest[@]}"}
