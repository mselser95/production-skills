#!/usr/bin/env bash
# db-outbox-check.sh - the static gate of the transactional outbox overlay (db/outbox, compose.outbox.yml).
#
#   db-outbox-check.sh [--db-dir DIR]
#
# A thin wrapper (it also runs db-migration-lint.sh over db/outbox/migrations): the rules, the threat model and the exit codes are in db_outbox_check.py (it PARSES the SQL with the
# migration runner's own reader, the relay with `ast`, the YAML with PyYAML). No Docker, no network, no database.
# Exit: 0 clean | 1 findings | 2 usage / python3 or PyYAML missing / a file unreadable (nothing checked, never a pass).
set -uo pipefail
here="${BASH_SOURCE[0]%/*}"; [[ $here == "${BASH_SOURCE[0]}" ]] && here="."
command -v python3 >/dev/null 2>&1 || { echo "db-outbox-check: python3 is not available (nothing was checked)" >&2; exit 2; }
python3 -B -I "$here/db_outbox_check.py" "$@"
rc=$?
# the overlay's migrations through the module's own migration lint (the same rules a service's migrations get)
db=""
while (($#)); do [[ $1 == --db-dir ]] && db="${2:-}"; shift; done
[[ -n $db ]] || db="$here/../db"
bash "$here/db-migration-lint.sh" "$db/outbox/migrations" || rc=1
exit "$rc"
