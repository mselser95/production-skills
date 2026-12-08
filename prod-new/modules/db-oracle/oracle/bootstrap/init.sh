#!/usr/bin/env bash
# init.sh - the bootstrap, run inside the server container as the image's `oracle` user: SYS by OS authentication creates the tablespace, profile,
# accounts, roles, hardening, audit policies, ledger and the dump directory; then the migrations run (migrate.sh) and the ACL check must pass.
# Idempotent: a second run converges. Passwords come from /run/secrets files and reach sqlplus as DEFINEs on STDIN (never argv).
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=${SECRETS_DIR:-/run/secrets}
defs=""; sec=""
for r in migrator ledger rw ro monitor; do
  v=$(read_secret "$S/oracle_${r}_password") || exit 1
  defs+="define pw_$r = \"$v\""$'\n'; sec+="$v "
done
export ORA_DEFINES=$defs ORA_SECRETS=$sec
tries=0
until bash /bootstrap/healthcheck.sh; do tries=$((tries+1)); [ "$tries" -lt 60 ] || { echo "REFUSE: the PDB $ORA_PDB is not READ WRITE" >&2; exit 1; }; sleep 2; done
for f in 10-roles 20-hardening ledger; do
  echo "init: $f.sql"
  if ! o=$(printf '@/bootstrap/%s.sql\n' "$f" | ora_sys 2>&1); then printf '%s\n' "$o" | tail -n 12 >&2; echo "REFUSE: $f.sql failed" >&2; exit 1; fi
done
# the dump directory belongs to this module: one directory object, read/write for the owner account only
printf "CREATE OR REPLACE DIRECTORY app_dump_dir AS '%s';\nGRANT READ, WRITE ON DIRECTORY app_dump_dir TO app_migrator;\n" "${DUMP_DIR:-/backup}" | ora_sys >/dev/null
# native network encryption REQUIRED: the file cannot be bind-mounted over the image's (a mount inside ORACLE_HOME makes the image skip its prebuilt database,
# observed), so the bootstrap writes it; the listener-spawned server process reads it on the next connection. It lives in the container's own layer: run init.sh again
# after a container is RECREATED (a restart keeps it). The proof below fails the bootstrap if a new session is not encrypted.
cat /conf/sqlnet.ora >"$ORACLE_HOME/network/admin/sqlnet.ora"
enc=$(printf "select network_service_banner from v\$session_connect_info where sid = sys_context('userenv','sid');\n" | ora app_ro "$S/oracle_ro_password")
case $enc in *"AES256 Encryption service adapter"*) echo "init: network encryption AES256 negotiated";; *) echo "REFUSE: a new session is not AES256 encrypted" >&2; exit 1;; esac
bash /bootstrap/migrate.sh
echo "init: acl-check"
bash /bootstrap/acl-check.sh
echo "init: ok"
