#!/usr/bin/env bash
# db-outbox-selftest.sh - hermetic selftest of the transactional outbox overlay (no Docker, no network, no database).
#
# What it proves is listed in db_outbox_selftest.py: the static check on the real tree, one mutation per rule with the
# edit asserted applied and an unmutated control, honest variants that must stay green, the relay's behaviour mutants,
# the shared SQL reader, the runner's refusals, the psql session wrapper, the relay's hermetic model tests, promtool when
# it is on PATH. The behaviours that need a real server are proven by scripts/db-outbox-live.sh (a manual lane).
# Needs python3 with PyYAML. Final line `N ok, M failed[, K skipped]`; exit 1 if any failed.
set -uo pipefail
here="${BASH_SOURCE[0]%/*}"; [[ $here == "${BASH_SOURCE[0]}" ]] && here="."
command -v python3 >/dev/null 2>&1 || { echo "FAIL prerequisite: python3 is required"; echo "0 ok, 1 failed"; exit 1; }
if ! python3 -B -c 'import yaml' 2>/dev/null; then
  echo "FAIL prerequisite: python3 with PyYAML is required (pip install PyYAML)"
  echo "0 ok, 1 failed"; exit 1
fi
exec python3 -B -I "$here/db_outbox_selftest.py"
