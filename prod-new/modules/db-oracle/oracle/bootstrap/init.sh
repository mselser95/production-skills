#!/usr/bin/env bash
# init.sh - the bootstrap, run inside the server container as the image's `oracle` user: SYS by OS authentication creates the tablespace, profile,
# accounts, roles, hardening, audit policies, ledger and the dump directory; then the migrations run (migrate.sh) and the ACL check must pass.
# Idempotent: a second run converges. Passwords come from /run/secrets files and reach sqlplus as DEFINEs on STDIN (never argv).
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=${SECRETS_DIR:-/run/secrets}
# the passwords go into a mode-0600 file as `define` lines, removed on exit: no environment variable and no argv ever holds one (oracle-live.sh checks
# /proc/<pid>/environ and cmdline of every process while this runs)
DF=$(umask 077; mktemp "${TMPDIR:-/tmp}/ora-defines.XXXXXX")
trap 'rm -f "$DF"' EXIT
for r in migrator ledger rw ro monitor; do
  v=$(read_secret "$S/oracle_${r}_password") || exit 1
  printf 'define pw_%s = "%s"\n' "$r" "$v" >>"$DF"
done
export ORA_DEFINES_FILE=$DF
tries=0
until bash /bootstrap/healthcheck.sh; do tries=$((tries+1)); [ "$tries" -lt 60 ] || { echo "REFUSE: the PDB $ORA_PDB is not READ WRITE" >&2; exit 1; }; sleep 2; done
# ARCHIVELOG off: ENABLE_ARCHIVELOG in compose is read only when the image CREATES a database, and this one ships prebuilt in ARCHIVELOG (observed). Nothing here deletes
# archived redo and its destination is the container's own writable layer, so it would grow until the disk is full. Without archived redo there is no point-in-time recovery
# and no RMAN online backup (the module offers neither: README, Backup). The switch needs the instance MOUNTED: about 20 s, PDBs reopened and their state saved.
lm=$(printf 'select log_mode from v$database;\n' | ora_root | tr -d ' \t' | tail -n 1)
if [ "$lm" = ARCHIVELOG ]; then
  echo "init: switching the database to NOARCHIVELOG"
  printf 'shutdown immediate\nstartup mount\nalter database noarchivelog;\nalter database open;\nalter pluggable database all open;\nalter pluggable database all save state;\n' | ora_root >/dev/null || { echo "REFUSE: could not switch to NOARCHIVELOG" >&2; exit 1; }
  tries=0; until bash /bootstrap/healthcheck.sh; do tries=$((tries+1)); [ "$tries" -lt 60 ] || { echo "REFUSE: the PDB is not READ WRITE after the switch" >&2; exit 1; }; sleep 2; done
fi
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
# SYSTEM is a common DBA user with the SYS password: lock it in the root (and in every container)
printf 'ALTER USER system ACCOUNT LOCK CONTAINER=ALL;\n' | ora_root >/dev/null || { echo "REFUSE: could not lock SYSTEM in the root" >&2; exit 1; }
echo "init: acl-check"
bash /bootstrap/acl-check.sh
echo "init: ok"
