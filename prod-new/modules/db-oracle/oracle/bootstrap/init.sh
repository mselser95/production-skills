#!/usr/bin/env bash
# init.sh - the bootstrap, run inside the server container as the image's `oracle` user: SYS by OS authentication creates the tablespace, profile,
# accounts, roles, hardening, audit policies, ledger and the dump directory; then the ACL check must pass (the migrations run afterwards in the `migrate` client container).
# Idempotent: a second run converges. Passwords come from /run/secrets files and reach sqlplus as DEFINEs on STDIN (never argv).
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=${SECRETS_DIR:-/run/secrets}
# the passwords go into a mode-0600 file as `define` lines, removed on exit: no environment variable and no argv ever holds one (oracle-live.sh checks
# /proc/<pid>/environ and cmdline of every process while this runs)
# The file lives on a TMPFS (RAM, /run/ora, declared in compose, mode 0700) and is removed on every exit path this shell can catch (EXIT, TERM, INT, HUP); a SIGKILL cannot be caught, but
# then the file is in RAM only: it never reaches the container's disk layer (oracle-live.sh kills a bootstrap and scans that layer).
RUNDIR=${ORA_RUNDIR:-/run/ora}
[ -d "$RUNDIR" ] && [ -w "$RUNDIR" ] || { echo "REFUSE: $RUNDIR is not a writable tmpfs (compose declares it); the password file would land on a disk layer" >&2; exit 1; }
DF=$(umask 077; mktemp "$RUNDIR/defines.XXXXXX")
trap 'rm -f "$DF"' EXIT
trap 'rm -f "$DF"; exit 143' TERM
trap 'rm -f "$DF"; exit 130' INT HUP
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
# THE CAUSE of the ORA-00060 these scripts used to hit (named from the deadlock trace, FREE_ora_<pid>.trc, and a once-a-second v$session sample): for about a minute after EVERY instance
# open (a fresh start, and the reopen after the switch above) the instance's own MMON slaves (module MMON_SLAVE: `Purge Expired Plan Baselines`, `Cleanup optimizer workload information`,
# `Check SMB Size`...) and its AQ slaves (module AQ) run SPM/advisor code that holds library cache pins on SYS packages. `REVOKE EXECUTE ON sys.DBMS_ADVISOR FROM PUBLIC` needs the
# same library cache lock in the opposite order: a cycle `library cache lock` <-> `library cache pin` between this script's session and M002 (trace chain signature). Nothing in this
# module can stop those jobs; what it controls is WHEN it starts: wait until none of them is in a non-idle wait for 10 s in a row (bounded, 150 s; the slave processes themselves stay ACTIVE for good, so the test is the wait class).
quiet=0; waited=0
while [ "$quiet" -lt 5 ] && [ "$waited" -lt 150 ]; do
  busy=$(printf "select 'BUSY=' || count(*) from v\$session where type = 'BACKGROUND' and wait_class <> 'Idle' and (module in ('MMON_SLAVE', 'AQ') or action like 'MMON DB open%%');\n" | ora_root | grep -o "BUSY=[0-9]*" | tail -n 1) || true
  if [ "$busy" = "BUSY=0" ]; then quiet=$((quiet+1)); else quiet=0; fi
  sleep 2; waited=$((waited+2))
done
[ "$quiet" -ge 5 ] && echo "init: the instance's own post-open jobs are idle (waited ${waited}s)" || echo "init: the instance's own post-open jobs were still running after ${waited}s; going on (the retry below covers a collision)"
for f in 10-roles 20-hardening ledger; do
  echo "init: $f.sql"
  # The wait above removes the known cause. The instance's own scheduler jobs (CACHE_MAINT_JOB, the maintenance windows) run on their own clock and can still collide with a DDL on a
  # SYS object: a deadlock (ORA-00060) or ORA-25712 `could not lock object` (seen once, object not captured) is a library-cache collision with a job this module does not own. Every script here is
  # idempotent, so such a collision re-runs the WHOLE script, bounded to 4 tries 10 s apart; any other error stops.
  tries=0
  while :; do
    tries=$((tries+1))
    if o=$(printf '@/bootstrap/%s.sql\n' "$f" | ora_sys 2>&1); then break; fi
    if grep -qE 'ORA-00060|ORA-25712' <<<"$o" && [ "$tries" -lt 4 ]; then echo "init: $f.sql collided with a job of the instance (ORA-00060 or ORA-25712), trying again in 10 s ($tries of 4)"; sleep 10; continue; fi
    printf '%s\n' "$o" | tail -n 12 >&2; echo "REFUSE: $f.sql failed" >&2; exit 1
  done
done
# the dump directory belongs to this module: one directory object, read/write for the owner account only
printf "CREATE OR REPLACE DIRECTORY app_dump_dir AS '%s';\nGRANT READ, WRITE ON DIRECTORY app_dump_dir TO app_migrator;\n" "${DUMP_DIR:-/backup}" | ora_sys >/dev/null
# native network encryption REQUIRED: the file cannot be bind-mounted over the image's (a mount inside ORACLE_HOME makes the image skip its prebuilt database,
# observed), so the bootstrap writes it; the listener-spawned server process reads it on the next connection. It lives in the container's own layer: run init.sh again
# after a container is RECREATED (a restart keeps it). The proof below fails the bootstrap if a new session is not encrypted.
cat /conf/sqlnet.ora >"$ORACLE_HOME/network/admin/sqlnet.ora"
enc=$(printf "select network_service_banner from v\$session_connect_info where sid = sys_context('userenv','sid');\n" | ora app_ro "$S/oracle_ro_password")
case $enc in *"AES256 Encryption service adapter"*) echo "init: network encryption AES256 negotiated";; *) echo "REFUSE: a new session is not AES256 encrypted" >&2; exit 1;; esac
# the MIGRATIONS do not run here: they run in the `migrate` client container (another OS user, network only; compose.yml), because a migration is untrusted SQL and the
# `oracle` user of this container can `CONNECT / AS SYSDBA`. Run them next: bash bootstrap/dc.sh run --rm migrate
# SYSTEM is a common DBA user with the SYS password: lock it in the root (and in every container)
printf 'ALTER USER system ACCOUNT LOCK CONTAINER=ALL;\n' | ora_root >/dev/null || { echo "REFUSE: could not lock SYSTEM in the root" >&2; exit 1; }
echo "init: acl-check"
bash /bootstrap/acl-check.sh
echo "init: ok (next: bash bootstrap/dc.sh run --rm migrate)"
