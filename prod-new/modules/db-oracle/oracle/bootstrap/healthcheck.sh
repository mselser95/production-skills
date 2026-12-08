#!/usr/bin/env bash
# healthcheck.sh - green only when the PDB is READ WRITE (the image's own check only looks at the CDB). Positive result or nothing.
set -uo pipefail
. /bootstrap/lib.sh
out=$(printf "select 'PDB_STATE=' || open_mode from v\$pdbs where name = '%s';\n" "$ORA_PDB" | ora_sys 2>&1) || exit 1
[ "$out" = "PDB_STATE=READ WRITE" ]
