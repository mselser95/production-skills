#!/usr/bin/env bash
# scanner-gitleaks.sh FILE... -- the gitleaks DEFAULT config on each file; exit 1 if any file leaks (measure.sh's scanner contract).
# GITLEAKS_BIN selects the binary (the pinned 8.21.2 for the measured baseline). No repo config is read: each file is scanned alone.
# provenance: candidate (ttl 2027-06-30) -- pinning: false.
set -uo pipefail
bin="${GITLEAKS_BIN:-gitleaks}"; rc=0
for f in "$@"; do
  GITLEAKS_CONFIG='' "$bin" dir --no-banner --exit-code 1 --log-level error "$f" >/dev/null 2>&1; r=$?
  [[ "$r" -eq 0 ]] || { [[ "$r" -eq 1 ]] && rc=1 || { echo "scanner-gitleaks: tool fault" >&2; exit 2; }; }
done
exit "$rc"
