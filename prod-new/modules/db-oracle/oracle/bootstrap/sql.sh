#!/usr/bin/env bash
# sql.sh [-e SQL | < file]: inside the server container, as SYS (OS authentication, no password anywhere) in the PDB. Operator use only:
#   bash bootstrap/dc.sh exec oracle bash /bootstrap/sql.sh -e 'SELECT 1 FROM dual;'
set -euo pipefail
. /bootstrap/lib.sh
if [ "${1:-}" = "-e" ]; then [ "$#" -eq 2 ] || { echo "usage: sql.sh [-e SQL]" >&2; exit 2; }; printf '%s\n' "$2" | ora_sys; else ora_sys; fi
