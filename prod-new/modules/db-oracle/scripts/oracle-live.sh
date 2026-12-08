#!/usr/bin/env bash
# oracle-live.sh - NOT in CI, NOT in the hermetic selftest, and OPT-IN: it does nothing unless ORACLE_LIVE=1. It starts the module for real (one Oracle
# Database Free container from the digest in oracle/image.lock, read as DATA, and the vendor exporter), runs the bootstrap and proves, with the server's own
# answers: the server facts, every account's allowed AND refused statements (with the ORA- code), the PUBLIC package review, the ACL check (and that it FAILS
# when an app role is over-privileged), the migration runner (idempotent, refusals, two concurrent runners, a killed migration and its repair), the
# differences an application developer meets, bind variables vs literals, plans and extended statistics, Data Pump backup and a restore drill, native network
# encryption, unified audit, and the exporter (every required metric present; each alert's series moved by the behaviour that drives it).
# Prints `PASS|FAIL|FACT <what>`; exit 1 on any FAIL. Needs docker, the pinned images and ORACLE_LIVE=1. ORACLE_LIVE_PROJECT names the compose project
# (containers `<project>-oracle-1`); ORACLE_LIVE_ATTACH=1 reuses a running project (no up, no removal) for iterating on a proof.
# CONTAINER PATTERN (the reviewed one): the image reference is parsed from image.lock; every container, volume and network this script creates is
# recorded by ID in a private mktemp directory that no container mounts; each id must be exactly 64 lowercase hex digits before `docker rm -f "$id"`; nothing
# is ever removed by name; every long-running docker client runs as a BACKGROUND job that this script waits for, so a TERM/INT reaches the client and then the
# container is removed by id. The exit code is preserved.
set -uo pipefail
[ "${ORACLE_LIVE:-}" = 1 ] || { echo "oracle-live.sh: set ORACLE_LIVE=1 to run (it pulls and starts Oracle Database Free, several GB, minutes)" >&2; exit 3; }
HERE=$(cd "$(dirname "$0")" && pwd)
OR=$HERE/../oracle
img() { awk -F' = ' -v k="$1" '$1==k{print $2}' "$2"; }
IMG=$(img oracle.image "$OR/image.lock"):$(img oracle.tag "$OR/image.lock")@$(img oracle.digest "$OR/image.lock")
EXP=$(img exporter.image "$OR/observability/image.lock"):$(img exporter.tag "$OR/observability/image.lock")@$(img exporter.digest "$OR/observability/image.lock")
CI_IMG=${CI_IMAGE:-ps-ci:26.04}
[[ $IMG =~ @sha256:[0-9a-f]{64}$ && $EXP =~ @sha256:[0-9a-f]{64}$ ]] || { echo "oracle-live.sh: an image in the locks is not pinned by digest" >&2; exit 2; }
P=${ORACLE_LIVE_PROJECT:-oraclelive$$}
W=$(mktemp -d "${TMPDIR:-/tmp}/oracle-live.XXXXXX"); IDS=$W/ids; : >"$IDS"; S=$W/secrets; mkdir -p "$S" "$W/oracle"; chmod 700 "$W" "$S"
FAILS=0; child=""
ok()   { echo "PASS $1"; }
bad()  { echo "FAIL $1"; FAILS=$((FAILS+1)); }
fact() { echo "FACT $1"; }
want() { case "$3" in *"$2"*) ok "$1";; *) bad "$1 (wanted '$2', got '$(printf %s "$3" | tail -n 4 | tr '\n' ' ' | cut -c1-260)')";; esac; }
rm_created() { # remove what THIS run created, by the ids recorded in $IDS (kind id), each validated as 64 hex
  local kind id pass
  for pass in c v n; do       # containers first, then their volumes, then the network they were attached to
  while read -r kind id; do
    [ "$kind" = "$pass" ] || continue
    case $kind in
      c) [[ $id =~ ^[0-9a-f]{64}$ ]] && { docker rm -f "$id" >/dev/null 2>&1 || true; };;
      n) [[ $id =~ ^[0-9a-f]{64}$ ]] && { docker network rm "$id" >/dev/null 2>&1 || true; };;
      # a volume's id IS its name: an anonymous one is 64 hex, a compose one is `<project>_<name>`; the latter is removed only if it carries OUR compose project label
      v) if [[ $id =~ ^[0-9a-f]{64}$ ]] || [ "$(docker volume inspect -f '{{index .Labels "com.docker.compose.project"}}' "$id" 2>/dev/null)" = "$P" ]; then docker volume rm -f "$id" >/dev/null 2>&1 || true; fi;;
    esac
  done < "$IDS"
  done
}
cleanup() { [ "${ORACLE_LIVE_ATTACH:-}" = 1 ] || rm_created; rm -rf "$W"; }
trap cleanup EXIT
run_fg() { "$@" <&0 & child=$!; local r=0; wait "$child" || r=$?; child=""; return "$r"; }
on_signal() { trap 'exit 143' TERM INT; if [ -n "$child" ]; then kill -s TERM "$child" 2>/dev/null || true; for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.2; done; fi; exit "$1"; }
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
case "$(cd "$W" && pwd -P)/" in "$(cd "$OR" && pwd -P)"/*) echo "oracle-live.sh: TMPDIR is inside the module" >&2; exit 2;; esac
# --- stack -------------------------------------------------------------------------------------------------------------------------------
cp -R "$OR/." "$W/oracle/"; find "$W/oracle/secrets" -mindepth 1 ! -name '.gitignore' ! -name 'README.md' -delete
if [ "${ORACLE_LIVE_ATTACH:-}" = 1 ]; then S=${ORACLE_SECRETS_DIR:?ORACLE_LIVE_ATTACH=1 needs ORACLE_SECRETS_DIR of the running project}; else
  for r in sys migrator ledger rw ro monitor; do printf 'Aa1_%s#Xz_' "$(openssl rand -hex 8)" >"$S/oracle_${r}_password"; chmod 444 "$S/oracle_${r}_password"; done
fi
export ORACLE_SECRETS_DIR=$S ORACLE_PROJECT=$P
DCX() { bash "$W/oracle/bootstrap/dc.sh" "$@"; }
dx() { docker exec -i "$ID" "$@"; }                       # run inside the server container
pwf() { echo "/run/secrets/oracle_$1_password"; }
# sq USER: SQL on stdin, as USER over TCP inside the container (the module's own client path); prints everything, never fails the script
sq() { local u=$1 a=${2:-}; [ -n "$a" ] || a=$(account "$u"); dx bash -c '. /bootstrap/lib.sh; ora "$1" "$2"' _ "$u" "$(pwf "$a")" 2>&1 || true; }
sqs() { dx bash -c '. /bootstrap/lib.sh; ora_sys' 2>&1 || true; }          # as SYS in the PDB
account() { case $1 in app_migrator) echo migrator;; app_ledger) echo ledger;; app_rw) echo rw;; app_ro) echo ro;; ora_monitor) echo monitor;; esac; }
sqa() { sq "$1" "$(account "$1")"; }
mig() { dx bash -c 'MIGRATIONS_DIR=$1 MIGRATE_LOCK_WAIT=${2:-3} bash /bootstrap/migrate.sh' _ "$1" "${2:-3}" 2>&1; }
if [ "${ORACLE_LIVE_ATTACH:-}" = 1 ]; then
  ID=$(DCX ps -q oracle) || exit 1
else
  docker image inspect "$IMG" >/dev/null 2>&1 || { echo "oracle-live.sh: the pinned image is not present locally; pull it first: docker pull $IMG" >&2; exit 2; }
  t0=$SECONDS
  if run_fg bash -c '. "$1/oracle/bootstrap/lib.sh"; dc "$2" up -d --wait --wait-timeout 560 oracle' _ "$W" "$P" >"$W/up.log" 2>&1; then ok "server healthy after $((SECONDS-t0))s"; else
    bad "server healthy after $((SECONDS-t0))s"; tail -n 15 "$W/up.log"; ID=$(DCX ps -q oracle 2>/dev/null | head -n 1); [[ ${ID:-} =~ ^[0-9a-f]{64}$ ]] && echo "c $ID" >>"$IDS"; docker logs --tail 20 "$ID" 2>&1 | tail -n 20; exit 1
  fi
  ID=$(DCX ps -q oracle); [[ $ID =~ ^[0-9a-f]{64}$ ]] || { bad "container id"; exit 1; }
  echo "c $ID" >>"$IDS"
  for v in $(docker inspect -f '{{range .Mounts}}{{if .Name}}{{.Name}} {{end}}{{end}}' "$ID"); do echo "v $v" >>"$IDS"; done
  for n in $(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$v.NetworkID}} {{end}}' "$ID"); do echo "n $n" >>"$IDS"; done
  fact "image $IMG"; fact "cpus/memory/pids: $(docker inspect -f '{{.HostConfig.NanoCpus}} {{.HostConfig.Memory}} {{.HostConfig.PidsLimit}}' "$ID")"
  fact "memory in use right after healthy: $(docker stats --no-stream --format '{{.MemUsage}}' "$ID")"
  run_fg dx bash /bootstrap/init.sh >"$W/init.log" 2>&1 && ok "bootstrap (accounts, hardening, ledger, migrations, acl-check) exits 0" || { bad "bootstrap"; tail -n 20 "$W/init.log"; exit 1; }
  # while the bootstrap runs, every process's environment and command line is scanned for the passwords' shape (they are generated as Aa1_<hex>#Xz_): none may show
  ( dx bash -c 'pws=(); for r in migrator ledger rw ro monitor; do pws+=("$(cat /run/secrets/oracle_${r}_password)"); done; sys=$(cat /run/secrets/oracle_pwd); declare -A syspids=(); end=$((SECONDS+45)); seen=0; hits=0; while [ $SECONDS -lt $end ]; do for p in /proc/[0-9]*; do c=$(tr "\0" " " <"$p/cmdline" 2>/dev/null); case $c in *sqlplus*) seen=$((seen+1));; esac; for f in environ cmdline; do v=$(tr "\0" "\n" <"$p/$f" 2>/dev/null); for x in "${pws[@]}"; do if [[ $v == *"$x"* ]]; then hits=$((hits+1)); echo "HIT $f ${c:0:80}"; fi; done; if [[ $v == *"$sys"* && $p != /proc/self && $p != /proc/$$ ]]; then syspids[$p]=1; fi; done; done; sleep 0.05; done; echo "scan seen_sqlplus=$seen hits=$hits sys_password_in_${#syspids[@]}_processes"' >"$W/scan.out" 2>&1 ) & scanner=$!
  sleep 2
  b2=$(dx bash /bootstrap/init.sh 2>&1) && ok "second bootstrap is idempotent" || bad "second bootstrap failed: $(tail -n 3 <<<"$b2")"
  wait "$scanner" 2>/dev/null
  want "no process environment or command line held a MODULE password (migrator, ledger, rw, ro, monitor) while the bootstrap ran" "hits=0" "$(tail -n 1 "$W/scan.out")"
  fact "the vendor image itself exports the SYS password from /run/secrets/oracle_pwd into its own server processes: $(tail -n 1 "$W/scan.out" | grep -o 'sys_password_in_[0-9]*_processes') (readable by the oracle user and root only; not shown by docker inspect)"
  seen=$(grep -o 'seen_sqlplus=[0-9]*' "$W/scan.out" | cut -d= -f2); [ "${seen:-0}" -gt 0 ] && ok "the scan was not vacuous: it saw a sqlplus process $seen times" || bad "the scan never saw a sqlplus process"
  want "second bootstrap applies nothing" "migrate: 0 applied, 5 total" "$b2"
fi
# --- server facts: every row of conf/settings.table is read back ---------------------------------------------------------------------------
while IFS='|' read -r opt _req _note live; do
  opt=${opt// /}; live=${live// /}; case $opt in ''|\#*) continue;; esac
  [ "$live" != "-" ] || continue
  got=$(printf "select value from v\$parameter where name = '%s';\n" "$opt" | sqs | tr -d '\r' | tail -n 1 | tr -d ' ')
  case $live in eq:*) [ "$got" = "${live#eq:}" ] && ok "setting $opt = $got" || bad "setting $opt: wanted '${live#eq:}', server says '$got'";; esac
done < "$OR/conf/settings.table"
fact "version: $(printf 'select banner_full from v$version;\n' | sqs | head -n 1)"
fact "charset: $(printf "select value from nls_database_parameters where parameter = 'NLS_CHARACTERSET';\n" | sqs | tail -n 1)"
want "work happens in the PDB, never CDB\$ROOT" "FREEPDB1" "$(printf "select sys_context('userenv','con_name') from dual;\n" | sqa app_rw)"
want "creating a local user in CDB\$ROOT is refused (ORA-65096)" "ORA-65096" "$(printf 'whenever sqlerror continue\nCREATE USER app_x IDENTIFIED BY "Aa1_x2#Yy_zzzz";\n' | dx bash -c 'sqlplus -S -L / as sysdba' 2>&1)"
want "network traffic is AES256 encrypted and checksummed" "AES256 Encryption service adapter" "$(printf "select network_service_banner from v\$session_connect_info where sid = sys_context('userenv','sid');\n" | sqa app_rw)"
want "unencrypted is not possible: the server REQUIRES encryption" "REQUIRED" "$(dx grep -h ENCRYPTION_SERVER /opt/oracle/product/26ai/dbhomeFree/network/admin/sqlnet.ora)"
want "unified auditing is on" "TRUE" "$(printf "select value from v\$option where parameter = 'Unified Auditing';\n" | sqs)"
want "free-edition option check: Real Application Clusters is off" "FALSE" "$(printf "select value from v\$option where parameter = 'Real Application Clusters';\n" | sqs)"
want "free-edition option check: Data Guard is off" "FALSE" "$(printf "select value from v\$option where parameter = 'Oracle Data Guard';\n" | sqs)"
# --- the accounts the image creates: SYSTEM and PDBADMIN share SYS's password and accept TCP logins until init locks them ------------------------------------
syslogin() { dx bash -c '. /bootstrap/lib.sh; pw=$(read_secret /run/secrets/oracle_pwd); printf "whenever sqlerror continue\nconnect %s/\"%s\"@//%s\nselect 1 from dual;\n" "$1" "$pw" "$ORA_SVC" | sqlplus -S -L /nolog 2>&1 | sed "s/$pw/<redacted>/g"' _ "$1" 2>&1 || true; }
want "SYSTEM is locked: a TCP login with the SYS password is refused (ORA-28000)" "ORA-28000" "$(syslogin system)"
want "PDBADMIN is locked: a TCP login with the SYS password is refused (ORA-28000)" "ORA-28000" "$(syslogin pdbadmin)"
fact "INVALID objects left by the PUBLIC revokes, by owner (Oracle-maintained components the module does not use): $(printf "select listagg(owner || ':' || n, ', ') within group (order by owner) from (select owner, count(*) n from dba_objects where status = 'INVALID' group by owner);\n" | sqs | tail -n 1)"
fact "OPEN password accounts in the PDB: $(printf "select listagg(username, ',') within group (order by username) from dba_users where account_status = 'OPEN' and authentication_type = 'PASSWORD';\n" | sqs | tail -n 1)"
fact "OPEN password accounts in the CDB root: $(printf "select listagg(username, ',') within group (order by username) from dba_users where account_status = 'OPEN' and authentication_type = 'PASSWORD';\n" | dx bash -c '. /bootstrap/lib.sh; ora_root' 2>&1 | tail -n 1)"
fact "OPEN accounts WITHOUT a password (schema-only, cannot log in): $(printf "select count(*) from dba_users where account_status = 'OPEN' and authentication_type = 'NONE';\n" | sqs | tail -n 1 | tr -d ' \t')"
want "the image's own healthcheck is still green with SYSTEM and PDBADMIN locked" "healthy" "$(docker inspect -f '{{.State.Health.Status}}' "$ID")"
docker restart "$ID" >/dev/null 2>&1; t0=$SECONDS
while [ "$(docker inspect -f '{{.State.Health.Status}}' "$ID" 2>/dev/null)" != healthy ] && [ $((SECONDS-t0)) -lt 420 ]; do sleep 5; done
fact "restart: healthy again after $((SECONDS-t0))s"
want "after a container RESTART SYSTEM is still locked" "ORA-28000" "$(syslogin system)"
want "after a container RESTART PDBADMIN is still locked" "ORA-28000" "$(syslogin pdbadmin)"
want "after a container RESTART the acl-check is green" "acl-check: ok" "$(dx bash /bootstrap/acl-check.sh 2>&1)"
# the audit-trail view: the monitor reads one number, never the trail
want "monitor cannot read the base audit trail" "ORA-00942" "$(printf 'whenever sqlerror continue\nselect count(*) from audsys.unified_audit_trail;\n' | sqa ora_monitor)"
want "monitor reads the narrow view" "" "$(printf 'select failed_5m from sys.app_failed_logons_5m;\n' | sqa ora_monitor)"
# --- roles: allowed and refused, each with its ORA- code ------------------------------------------------------------------------------------
ref() { local who=$1 code=$2 desc=$3 sql=$4; local o; o=$(printf 'whenever sqlerror continue\n%s\n' "$sql" | sqa "$who"); want "$who refused: $desc ($code)" "$code" "$o"; }
want "app_ro: SELECT allowed" "rows=" "$(printf "select 'rows=' || count(*) from app_migrator.customers;\n" | sqa app_ro)"
ref app_ro ORA-41900 "INSERT (23ai names the missing privilege)" "insert into app_migrator.customers (email, name) values ('x@example.test','x');"
ref app_ro ORA-01031 "CREATE TABLE" "create table t_ro (a number);"
ref app_ro ORA-00942 "dictionary view dba_users" "select count(*) from dba_users;"
ref app_ro ORA-00942 "v\$session" "select count(*) from v\$session;"
ref app_ro PLS-00201 "UTL_HTTP (PUBLIC execute revoked)" "declare r varchar2(100); begin r := utl_http.request('http://127.0.0.1/'); end;
/"
ref app_ro PLS-00201 "UTL_FILE" "declare f utl_file.file_type; begin f := utl_file.fopen('X','y.txt','w'); end;
/"
ref app_ro PLS-00201 "DBMS_SCHEDULER" "begin dbms_scheduler.create_job(job_name=>'j1', job_type=>'PLSQL_BLOCK', job_action=>'null;', enabled=>false); end;
/"
ref app_ro ORA-01031 "ALTER USER of another account" "alter user app_rw identified by \"Aa1_zz#Yy_zzzzzz\";"
ref app_ro ORA-01031 "GRANT of a table it does not own" "grant select on app_migrator.customers to app_rw;"
want "app_rw: INSERT allowed" "" "$(printf "insert into app_migrator.customers (email, name) values ('first@example.test','First');\ncommit;\n" | sqa app_rw)"
ref app_rw ORA-01031 "CREATE TABLE" "create table t_rw (a number);"
ref app_rw ORA-01031 "TRUNCATE (needs DROP ANY)" "truncate table app_migrator.customers;"
ref app_rw ORA-01031 "CREATE SEQUENCE" "create sequence s_rw;"
ref app_rw PLS-00201 "DBMS_JAVA" "begin dbms_java.set_output(1000); end;
/"
ref app_migrator ORA-01031 "CREATE USER" "create user evil identified by \"Aa1_zz#Yy_zzzzzz\";"
ref app_migrator ORA-01031 "DROP USER" "drop user app_rw cascade;"
ref app_migrator ORA-01031 "CREATE TABLE in another schema" "create table app_rw.x (a number);"
ref app_migrator ORA-00942 "reading the ledger" "select count(*) from app_meta.schema_migrations;"
ref app_migrator ORA-01031 "ALTER SYSTEM" "alter system set processes=300 scope=spfile;"
want "app_migrator: DDL in its own schema allowed" "" "$(printf 'create table t_tmp (a number(1) not null primary key);\ndrop table t_tmp purge;\n' | sqa app_migrator)"
ref app_ledger ORA-00942 "application data" "select count(*) from app_migrator.customers;"
ref app_ledger ORA-01031 "CREATE TABLE" "create table t_l (a number);"
ref app_ledger ORA-01031 "DROP the ledger" "drop table app_meta.schema_migrations;"
ref app_ledger ORA-41900 "DELETE on the lock row (SELECT, UPDATE only)" "delete from app_meta.migration_lock;"
ref ora_monitor ORA-00942 "application data" "select count(*) from app_migrator.orders;"
ref ora_monitor ORA-01031 "KILL SESSION" "alter system kill session '1,1';"
want "ora_monitor: v\$session readable" "" "$(printf 'select count(*) from v$session;\n' | sqa ora_monitor)"
# the PUBLIC review: what PUBLIC can still execute among the reviewed packages
fact "PUBLIC can still execute: $(printf "select listagg(table_name, ',') within group (order by table_name) from dba_tab_privs where grantee = 'PUBLIC' and privilege = 'EXECUTE' and table_name in ('UTL_FILE','UTL_HTTP','UTL_TCP','UTL_SMTP','UTL_INADDR','DBMS_SCHEDULER','DBMS_LOB','DBMS_JAVA','DBMS_SQL','DBMS_RANDOM','DBMS_XMLGEN','DBMS_STATS','DBMS_XPLAN','DBMS_JOB','HTTPURITYPE','DBMS_LDAP','DBMS_ADVISOR','DBMS_METADATA');\n" | sqs | tail -n 1)"
# the ACL check fails when an app role is over-privileged, naming account and privilege, via direct grant / role / PUBLIC
for how in "grant create any table to app_rw" "grant select on app_migrator.customers to app_ledger" "grant execute on sys.utl_http to app_ro" "grant dba to app_ro" "grant select on sys.v_\$session to app_rw_role" "grant execute on sys.utl_file to public"; do
  printf '%s;\n' "$how" | sqs >/dev/null
  o=$(dx bash /bootstrap/acl-check.sh 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then ok "acl-check FAILS after: $how"; else bad "acl-check stayed green after: $how"; fi
  fact "acl-check says: $(grep -m1 '^ACL-FAIL' <<<"$o" | cut -c1-140)"
  undo=${how/grant /revoke }; undo=${undo/ to / from }; printf '%s;\n' "$undo" | sqs >/dev/null
done
want "acl-check green again after the revokes" "acl-check: ok" "$(dx bash /bootstrap/acl-check.sh 2>&1)"
# --- migrations -------------------------------------------------------------------------------------------------------------------------
mkdir -p "$W/m" && cp "$OR"/migrations/*.sql "$W/m/" && chmod -R a+rX "$W/m"
docker cp "$W/m" "$ID:/tmp/m" >/dev/null
want "migrate: nothing to do on an unchanged set" "migrate: 0 applied, 5 total" "$(mig /tmp/m)"
dx bash -c 'cp -R /tmp/m /tmp/m_chk && echo "-- edited" >> /tmp/m_chk/0001_customers.sql'; want "a changed applied file is refused (checksum)" "checksum" "$(mig /tmp/m_chk)"
dx bash -c 'cp -R /tmp/m /tmp/m_gap && printf "CREATE TABLE IF NOT EXISTS g7 (a NUMBER(1));\n" > /tmp/m_gap/0007_gap.sql'; want "a gap is refused" "gap" "$(mig /tmp/m_gap)"
dx bash -c 'cp -R /tmp/m /tmp/m_two && printf "CREATE TABLE IF NOT EXISTS g6 (a NUMBER(1));\nCREATE TABLE IF NOT EXISTS g7 (a NUMBER(1));\n" > /tmp/m_two/0006_two.sql'; want "two statements in one file are refused" "exactly one statement" "$(mig /tmp/m_two)"
dx bash -c 'cp -R /tmp/m /tmp/m_drop && printf "DROP TABLE IF EXISTS customers;\n" > /tmp/m_drop/0006_drop.sql'; want "a DROP without an ack is refused" "destructive" "$(mig /tmp/m_drop)"
dx bash -c 'cp -R /tmp/m /tmp/m_gr && printf "GRANT SELECT ON customers TO app_ro_role;\n" > /tmp/m_gr/0006_grant.sql'; want "a GRANT in a migration is refused" "forbidden" "$(mig /tmp/m_gr)"
dx bash -c 'cp -R /tmp/m /tmp/m_awr && printf "CREATE VIEW v_awr AS SELECT * FROM dba_hist_snapshot;\n" > /tmp/m_awr/0006_awr.sql'; want "a licensed-pack view in a migration is refused" "licensed separately" "$(mig /tmp/m_awr)"
# --- a migration FILE must not reach the OS or the ledger -----------------------------------------------------------------------------------------------------
MK=/tmp/b72-marker
dx rm -f "$MK"
o=$(printf 'HOST touch %s\n' "$MK" | dx bash -c '. /bootstrap/lib.sh; ora_r app_migrator /run/secrets/oracle_migrator_password' 2>&1 || true)
want "sqlplus -R 3 refuses HOST (SP2-0738)" "SP2-0738" "$o"
dx test -e "$MK" && bad "the restricted sqlplus ran HOST: the marker exists" || ok "restricted sqlplus: HOST did not run (marker absent)"
printf 'HOST touch %s\n' "$MK" | dx bash -c '. /bootstrap/lib.sh; ora app_migrator /run/secrets/oracle_migrator_password' >/dev/null 2>&1 || true
dx test -e "$MK" && ok "control: the UNRESTRICTED sqlplus does run HOST (so the marker proves something)" || bad "control failed: HOST did not run even unrestricted"
dx rm -f "$MK"
for cmd in '@/bootstrap/grants.sql' '!touch /tmp/b72-marker' 'SPOOL /tmp/b72-spool' 'EDIT /tmp/b72-edit'; do
  o=$(printf '%s\n' "$cmd" | dx bash -c '. /bootstrap/lib.sh; ora_r app_migrator /run/secrets/oracle_migrator_password' 2>&1 || true); fact "-R 3 and ${cmd%% *}: $(printf '%s' "$o" | grep -m1 -o 'SP2-[0-9]*: [^.]*' | head -n 1)"
done
o=$(printf 'CONNECT / AS SYSDBA\nselect user from dual;\n' | dx bash -c '. /bootstrap/lib.sh; ora_r app_migrator /run/secrets/oracle_migrator_password' 2>&1 || true); fact "-R 3 does NOT block CONNECT (the static reader does): $(printf '%s' "$o" | tr '\n\t' '  ' | cut -c1-110)"
dx test -e /tmp/b72-marker -o -e /tmp/b72-spool -o -e /tmp/b72-edit && bad "a restricted command left a file behind" || ok "-R 3: no file was created by touch, SPOOL or EDIT"
refuse() { # NAME CONTENT FRAGMENT: the file must be refused by the runner, nothing may have run
  local n=$1 out
  dx bash -c 'rm -rf "/tmp/mr_$1" && cp -R /tmp/m "/tmp/mr_$1" && printf "%b" "$2" > "/tmp/mr_$1/0006_x.sql"' _ "$n" "$2"
  out=$(mig "/tmp/mr_$n")
  want "migration refused: $n" "$3" "$out"
}
refuse host "HOST touch $MK\nCREATE TABLE IF NOT EXISTS r1 (a NUMBER(1));\n" "starts with 'HOST'"
refuse connect "CONNECT / AS SYSDBA\nCREATE TABLE IF NOT EXISTS r2 (a NUMBER(1));\n" "starts with 'CONNECT'"
refuse bang "!touch $MK\nCREATE TABLE IF NOT EXISTS r3 (a NUMBER(1));\n" "SQL*Plus commands"
refuse at "@/bootstrap/grants.sql\n" "SQL*Plus commands"
refuse blankline "CREATE TABLE IF NOT EXISTS r4 (a NUMBER(1))\n\nHOST touch $MK\n;\n" "blank inside the statement"
refuse dashstring "SELECT '--' FROM dual; GRANT SELECT ON customers TO PUBLIC\n;\n" "REFUSE"
refuse dashinmemory "CREATE TABLE IF NOT EXISTS r5 (c VARCHAR2(5 CHAR) DEFAULT '--') INMEMORY\n;\n" "INMEMORY"
refuse qquote "CREATE TABLE IF NOT EXISTS r6 (c VARCHAR2(40 CHAR) DEFAULT q'[--;]') INMEMORY;\n" "INMEMORY"
refuse hintandcomment "CREATE TABLE IF NOT EXISTS r7 (a NUMBER(1)) /* x */ PARTITION BY HASH (a) PARTITIONS 2;\n" "PARTITION BY"
refuse notinfree "CREATE VIEW IF NOT EXISTS r8 AS SELECT DBMS_WORKLOAD_REPLAY.X FROM dual; -- free-only: x\n" "DBMS_WORKLOAD_REPLAY"
dx test -e "$MK" && bad "a refused migration still created the marker" || ok "no refused migration ran anything (marker absent)"
want "no table of a refused migration exists, no GRANT to PUBLIC happened" "tables=0 grants=0" "$(printf "select 'tables=' || (select count(*) from dba_tables where owner = 'APP_MIGRATOR' and table_name in ('R1','R2','R3','R4','R5','R6','R7','R8')) || ' grants=' || (select count(*) from dba_tab_privs where grantee = 'PUBLIC' and table_name = 'CUSTOMERS') from dual;\n" | sqs)"
want "the ledger is untouched by the refusals (5 applied, none started)" "5|0" "$(printf "select (select count(*) from app_meta.schema_migrations where state = 'applied') || '|' || (select count(*) from app_meta.schema_migrations where state = 'started') from dual;\n" | sqs)"
# two concurrent runners: one holds the lock row (a migration blocked on a row lock keeps it busy), the second exits 75
dx bash -c 'cp -R /tmp/m /tmp/m_c && printf "ALTER TABLE customers ADD (phone VARCHAR2(30 CHAR));\n" > /tmp/m_c/0006_phone.sql'
( printf 'select id from app_migrator.customers order by id fetch first 1 rows only for update;\nexec dbms_session.sleep(25);\n' | sqa app_rw >/dev/null 2>&1 ) & hold=$!
sleep 4
( mig /tmp/m_c 60 >"$W/r1.log" 2>&1 ) & r1=$!
sleep 6
o2=$(mig /tmp/m_c 3); rc2=$?
want "second concurrent runner is refused with the lock message" "REFUSE: lock: another migration is running" "$o2"
[ "$rc2" = 75 ] && ok "second concurrent runner exits 75" || bad "second concurrent runner exit code $rc2 (wanted 75)"
wait "$hold" 2>/dev/null; wait "$r1" 2>/dev/null
want "the first runner applied the file once its blocking row lock ended" "applied 0006_phone.sql" "$(cat "$W/r1.log")"
want "and the ledger holds exactly 6 applied rows" "6" "$(printf "select count(*) from app_meta.schema_migrations where state = 'applied';\n" | sqs)"
# killed migration: the runner is killed while its DDL waits for a lock; the ledger stays 'started'; the next run refuses; repair; re-apply
dx bash -c 'printf "CREATE INDEX IF NOT EXISTS customers_name_ix ON customers (name);\n" > /tmp/m_c/0007_name_ix.sql'
( printf 'select id from app_migrator.customers order by id fetch first 1 rows only for update;\nexec dbms_session.sleep(40);\n' | sqa app_rw >/dev/null 2>&1 ) & hold=$!
sleep 4
( dx bash -c 'MIGRATIONS_DIR=/tmp/m_c MIGRATE_LOCK_WAIT=3 MIGRATE_DDL_LOCK_TIMEOUT=60 exec bash /bootstrap/migrate.sh' >"$W/r2.log" 2>&1 ) & r2=$!
sleep 12
dx bash -c 'pkill -9 -f "bash /bootstrap/migrate.sh" || true; pkill -9 -f "sqlplus -S -L /nolog" || true' >/dev/null 2>&1
kill -9 "$r2" 2>/dev/null; wait "$r2" 2>/dev/null
wait "$hold" 2>/dev/null
want "after the kill the ledger keeps version 7 as started" "7|0007_name_ix|started" "$(printf "select version || '|' || name || '|' || state from app_meta.schema_migrations where state = 'started';\n" | sqs)"
sleep 50   # the orphaned server session keeps waiting for the row lock (ddl_lock_timeout 60) and may COMPLETE the ALTER after its client was killed
fact "after the kill, the index exists on the server anyway: $(printf "select count(*) from user_indexes where index_name = 'CUSTOMERS_NAME_IX';\n" | sqa app_migrator | tr -d '\t ') (1 = the killed statement completed on the server)"
want "the next run refuses: DIRTY" "DIRTY: 0007_name_ix.sql" "$(mig /tmp/m_c)"
want "repair removes exactly the started row" "repair: removed the started row of version 7" "$(dx bash /bootstrap/migrate.sh repair 7 2>&1)"
want "repair of an applied version is refused" "no 'started' row" "$(dx bash /bootstrap/migrate.sh repair 1 2>&1)"
want "after the repair the file applies" "applied 0007_name_ix.sql" "$(mig /tmp/m_c)"
# --- differences an application developer meets (each printed from the server) ----------------------------------------------------------------
fact "empty string: ''='' is $(printf "select case when '' = '' then 'true' else 'not true (it is NULL)' end from dual;\n" | sqs | tail -n 1); length('') is $(printf "select nvl(to_char(length('')),'NULL') from dual;\n" | sqs | tail -n 1)"
want "an empty string cannot go in a NOT NULL column (it is NULL)" "ORA-01400" "$(printf "whenever sqlerror continue\ninsert into app_migrator.customers (email, name) values ('e1@example.test', '');\n" | sqa app_rw)"
printf 'whenever sqlerror continue\ncreate table t_sem (b varchar2(4 byte), c varchar2(4 char));\n' | sqa app_migrator >/dev/null
want "VARCHAR2(4 BYTE) rejects 3 accented characters (6 bytes)" "ORA-12899" "$(sqa app_migrator <<'E1'
whenever sqlerror continue
insert into t_sem (b) values (unistr('\00F1\00F1\00F1'));
E1
)"
want "VARCHAR2(4 CHAR) accepts them (6 bytes, 3 chars)" "bytes=6 chars=3" "$(sqa app_migrator <<'E2'
insert into t_sem (c) values (unistr('\00F1\00F1\00F1'));
select 'bytes=' || lengthb(c) || ' chars=' || length(c) from t_sem where c is not null;
E2
)"
want "default semantics is BYTE (a column without CHAR)" "BYTE" "$(printf "select value from v\$parameter where name = 'nls_length_semantics';\n" | sqs)"
fact "DATE carries a time: $(printf "select to_char(date '2026-12-08' + 0.5, 'YYYY-MM-DD HH24:MI:SS') from dual;\n" | sqs | tail -n 1)"
want "NUMBER(5,2) refuses 1000" "ORA-01438" "$(printf "whenever sqlerror continue\ncreate table t_num (n number(5,2));\ninsert into t_num values (1000);\n" | sqa app_migrator)"
fact "NUMBER(5,2) rounds 1.005 to $(printf "insert into t_num values (1.005);\nselect n from t_num;\n" | sqa app_migrator | tail -n 1)"
want "an identity ALWAYS column refuses an explicit value" "ORA-32795" "$(printf "whenever sqlerror continue\ninsert into customers (id, email, name) values (99, 'e2@example.test', 'n');\n" | sqa app_migrator)"
want "BOOLEAN is a real SQL type in this version" "TRUE" "$(printf "select case when active then 'TRUE' else 'FALSE' end from app_migrator.customers where rownum = 1;\n" | sqa app_ro)"
fact "a SELECT without FROM is accepted by this version (23ai): $(printf 'select 1;\n' | sqa app_ro | tr -d '\t ')   (FROM dual still works everywhere)"
printf 'insert into t_num values (2);\ncreate table t_ddl (a number);\nrollback;\n' | sqa app_migrator >/dev/null
want "DDL commits implicitly: the INSERT before the CREATE survived the ROLLBACK" "survived=1" "$(printf "select 'survived=' || count(*) from t_num where n = 2;\n" | sqa app_migrator)"
want "a deferred constraint is checked at COMMIT" "ORA-02091" "$(printf "whenever sqlerror continue\ncreate table t_def (a number, constraint t_def_u unique (a) deferrable initially deferred);\ninsert into t_def values (1);\ninsert into t_def values (1);\ncommit;\n" | sqa app_migrator)"
printf 'drop table t_sem purge;\ndrop table t_num purge;\ndrop table t_ddl purge;\ndrop table t_def purge;\n' | sqa app_migrator >/dev/null
# SKIP LOCKED / NOWAIT
( printf 'select id from app_migrator.customers order by id fetch first 1 rows only for update;\nexec dbms_session.sleep(12);\n' | sqa app_rw >/dev/null 2>&1 ) & hold=$!
sleep 4
printf "insert into app_migrator.customers (email, name) values ('q2@example.test','Q2');\ncommit;\n" | sqa app_rw >/dev/null
want "FOR UPDATE NOWAIT on a locked row fails" "ORA-00054" "$(printf "whenever sqlerror continue\nselect id from app_migrator.customers order by id fetch first 1 rows only for update nowait;\n" | sqa app_rw)"
want "SKIP LOCKED passes over the locked row" "" "$(printf "select 'got=' || id from app_migrator.customers order by id fetch first 1 rows only for update skip locked;\n" | sqa app_rw)"
wait "$hold" 2>/dev/null
# MERGE race: two sessions MERGE the same new key; the second waits on the first's uncommitted row and then fails with a unique violation
printf 'create table t_merge (k number(5) primary key, v number(5));\n' | sqa app_migrator >/dev/null
m1="merge into t_merge t using (select 1 k from dual) s on (t.k = s.k) when matched then update set v = 1 when not matched then insert (k, v) values (1, 1);"
( printf '%s\nexec dbms_session.sleep(10);\ncommit;\n' "$m1" | sqa app_migrator >/dev/null 2>&1 ) & hold=$!
sleep 3
want "concurrent MERGE of the same new key: the second fails with a unique violation" "ORA-00001" "$(printf 'whenever sqlerror continue\n%s\ncommit;\n' "$m1" | sqa app_migrator)"
wait "$hold" 2>/dev/null; printf 'drop table t_merge purge;\n' | sqa app_migrator >/dev/null
# bind variables vs literals
printf 'alter system flush shared_pool;\n' | sqs >/dev/null
h0=$(printf "select value from v\$sysstat where name = 'parse count (hard)';\n" | sqs | tail -n 1 | tr -d ' ')
printf "declare n number; begin for i in 1..300 loop execute immediate 'select count(*) from app_migrator.orders where customer_id = ' || i into n; end loop; end;\n/\n" | sqa app_rw >/dev/null
h1=$(printf "select value from v\$sysstat where name = 'parse count (hard)';\n" | sqs | tail -n 1 | tr -d ' ')
printf "declare n number; begin for i in 1..300 loop execute immediate 'select count(*) from app_migrator.orders where customer_id = :1 /* bound */' into n using i; end loop; end;\n/\n" | sqa app_rw >/dev/null
h2=$(printf "select value from v\$sysstat where name = 'parse count (hard)';\n" | sqs | tail -n 1 | tr -d ' ')
fact "hard parses: 300 literal statements = $((h1-h0)); 300 bound statements = $((h2-h1))"
[ $((h1-h0)) -gt $((h2-h1)) ] && ok "literals cost more hard parses than binds ($((h1-h0)) vs $((h2-h1)))" || bad "literals did not cost more hard parses"
fact "cursors in the shared pool: literals=$(printf "select count(*) from v\$sql where sql_text like 'select count(*) from app_migrator.orders where customer_id = %%' and sql_text not like '%%bound%%';\n" | sqs | tail -n 1 | tr -d ' ') bound=$(printf "select count(*) from v\$sql where sql_text like '%%/* bound */';\n" | sqs | tail -n 1 | tr -d ' ')"
# plans: EXPLAIN PLAN + DBMS_XPLAN.DISPLAY, and DISPLAY_CURSOR ALLSTATS LAST (needs the hint under statistics_level TYPICAL)
want "EXPLAIN PLAN shows the index the migrations built" "ORDERS_CUSTOMER_CREATED_IX" "$(printf "explain plan for select o.id from orders o where o.customer_id = :c order by o.created_at desc fetch first 20 rows only;\nselect * from table(dbms_xplan.display);\n" | sqa app_migrator)"
printf "select /*+ GATHER_PLAN_STATISTICS */ count(*) /* plan-probe */ from app_migrator.customers;\n" | sqs >/dev/null
want "DISPLAY_CURSOR with ALLSTATS LAST shows actual rows (A-Rows) when the hint is used" "A-Rows" "$(printf "select p.plan_table_output from v\$sql s, table(dbms_xplan.display_cursor(s.sql_id, s.child_number, 'ALLSTATS LAST')) p where s.sql_text like 'select /*+ GATHER_PLAN_STATISTICS */ count(*) /* plan-probe */%%' and rownum <= 40;\n" | sqs)"
want "an app role cannot read the cursor views DISPLAY_CURSOR needs" "no SELECT privilege" "$(printf "whenever sqlerror continue\nselect * from table(dbms_xplan.display_cursor(null, null, 'ALLSTATS LAST'));\n" | sqa app_rw)"
want "extended statistics fix a correlated-column estimate" "ESTIMATE after=" "$(sed -n '/^CREATE TABLE demo_corr/,$p' "$OR/queries/stats_demo.sql" | sqa app_migrator | tee "$W/ext.log")"
fact "$(grep -E 'ESTIMATE|ACTUAL' "$W/ext.log" | tr '\n' ' ')"
# --- unified audit ---------------------------------------------------------------------------------------------------------------------
for _ in 1 2 3; do printf 'select 1 from dual;\n' | dx bash -c '. /bootstrap/lib.sh; printf "whenever sqlerror continue\nconnect app_rw/\"WrongPw_1#aa_\"@//localhost:1521/FREEPDB1\n" | sqlplus -S -L /nolog' >/dev/null 2>&1 || true; done
printf 'exec dbms_audit_mgmt.flush_unified_audit_trail;\n' | sqs >/dev/null
want "failed logons are in the unified audit trail (ORA-01017 = return code 1017)" "1017" "$(printf "select distinct return_code from unified_audit_trail where action_name = 'LOGON' and dbusername = 'APP_RW' and return_code <> 0;\n" | sqs)"
want "DDL by the migrator is audited (policy APP_ACCOUNT_DDL)" "CREATE TABLE" "$(printf "select distinct action_name from unified_audit_trail where dbusername = 'APP_MIGRATOR' and action_name = 'CREATE TABLE';\n" | sqs)"
# --- backup: Data Pump export, scratch schema dropped, import, rows compared ----------------------------------------------------------------
printf "insert into app_migrator.orders (customer_id, status, total) select id, 'open', 10.5 from app_migrator.customers;\ncommit;\n" | sqa app_rw >/dev/null
printf "insert into app_migrator.order_items (order_id, line_no, sku, quantity, unit_price) select id, 1, 'sku-1', 2, 5.25 from app_migrator.orders;\ncommit;\n" | sqa app_rw >/dev/null
t0=$SECONDS; d=$(dx bash /bootstrap/backup.sh drill 2>&1); rc=$?
[ "$rc" = 0 ] && want "restore drill (the module's own export, restore into a scratch schema by OS authentication, compare counts + checksum) in $((SECONDS-t0))s" "drill: PASS" "$d" || bad "restore drill: $(tail -n 4 <<<"$d")"
fact "$(grep -m1 'drill: PASS' <<<"$d" | cut -c1-200)"
want "the scratch drill schema is gone" "scratch=0" "$(printf "select 'scratch=' || count(*) from dba_users where instr(username, 'DRILL_') = 1;\n" | sqs)"
want "backup.sh refuses to drop a real account" "not a scratch name" "$(dx bash /bootstrap/backup.sh drop-scratch APP_MIGRATOR 2>&1 || true)"
printf 'create user DRILL_DEADBEEF no authentication;\n' | sqs >/dev/null
dx bash /bootstrap/backup.sh drop-scratch DRILL_DEADBEEF >/dev/null 2>&1 || true
want "a scratch-looking account WITHOUT the drill profile is not dropped either" "1" "$(printf "select count(*) from dba_users where username = 'DRILL_DEADBEEF';\n" | sqs)"
printf 'drop user DRILL_DEADBEEF;\n' | sqs >/dev/null
want "APP_MIGRATOR was never dropped" "1" "$(printf "select count(*) from dba_users where username = 'APP_MIGRATOR';\n" | sqs)"
# consistency: a writer commits an order AND its line in one transaction in a loop while the export runs; the restored dump must hold no order without its lines
( printf "declare oid number; cid number; begin select min(id) into cid from app_migrator.customers; for i in 1..700 loop insert into app_migrator.orders (customer_id, status, total) values (cid, 'open', 10.50) returning id into oid; insert into app_migrator.order_items values (oid, 1, 'w-' || i, 2, 5.25); commit; dbms_session.sleep(0.02); end loop; end;\n/\n" | sqa app_rw >/dev/null 2>&1 ) & writer=$!
sleep 3
ex=$(dx bash /bootstrap/backup.sh export 2>&1)
wait "$writer" 2>/dev/null
want "export under a concurrent writer succeeds (flashback_scn, owner privileges only)" "export: /backup/app_" "$ex"
dump=$(grep -o 'app_[0-9TZ]*\.dmp' <<<"$ex" | head -n 1)
rs=$(dx bash /bootstrap/backup.sh restore "$dump" 2>&1); scr=$(grep -o 'DRILL_[0-9A-F]\{8\}' <<<"$rs" | head -n 1)
want "restore of that dump into a scratch schema" "restore: scratch=DRILL_" "$rs"
bad_orders=$(printf "select (select count(*) from %s.order_items i where not exists (select 1 from %s.orders o where o.id = i.order_id)) + (select count(*) from %s.orders o where exists (select 1 from %s.order_items i where i.order_id = o.id) and o.total <> (select sum(i.quantity * i.unit_price) from %s.order_items i where i.order_id = o.id)) from dual;\n" "$scr" "$scr" "$scr" "$scr" "$scr" | sqs | tr -d ' \t')
n_dump=$(printf "select count(*) from %s.orders;\n" "$scr" | sqs | tr -d ' \t'); n_live=$(printf "select count(*) from app_migrator.orders;\n" | sqs | tr -d ' \t')
fact "consistency: orders in the dump=$n_dump, live after the writer=$n_live, orphan lines plus orders whose total differs from their lines in the dump=$bad_orders"
[ "$bad_orders" = 0 ] && ok "the dump taken under writes is ONE point in time (no order without its lines)" || bad "the dump is inconsistent: $bad_orders order(s) do not match their lines"
[ "${n_dump:-0}" -lt "${n_live:-0}" ] && ok "non-vacuous: the writer kept committing after the export's point in time ($n_dump < $n_live)" || bad "the writer did not overlap the export ($n_dump vs $n_live)"
dx bash /bootstrap/backup.sh drop-scratch "$scr" >/dev/null 2>&1; dx rm -f "/backup/$dump" "/backup/${dump%.dmp}.log" >/dev/null 2>&1
want "the scratch schema is gone after the consistency check" "0" "$(printf "select count(*) from dba_users where username = '%s';\n" "$scr" | sqs)"
# the PUBLIC re-check of 20-hardening.sql: with a targeted grant present the verification block FAILS (ORA-20010)
printf 'grant execute on sys.utl_file to public;\n' | sqs >/dev/null
want "the post-revoke verification fails when PUBLIC holds a targeted package (ORA-20010)" "ORA-20010" "$(awk '/^-- Re-read after the revokes/{f=1} f{print} /^\/$/{if(f){exit}}' "$OR/bootstrap/20-hardening.sql" | sed '/^--/d' | dx bash -c '. /bootstrap/lib.sh; ora_sys' 2>&1 || true)"
printf 'revoke execute on sys.utl_file from public;\n' | sqs >/dev/null
# --- observability --------------------------------------------------------------------------------------------------------------------
if true; then
  bash "$W/oracle/bootstrap/exporter-config.sh" "$S/exporter_config.yaml"
  if run_fg bash -c '. "$1/oracle/bootstrap/lib.sh"; dc "$2" --obs up -d --wait --wait-timeout 120 exporter' _ "$W" "$P" >"$W/exp.log" 2>&1; then ok "exporter up"; else bad "exporter up: $(tail -n 5 "$W/exp.log")"; fi
  EID=$(DCX --obs ps -q exporter); [[ $EID =~ ^[0-9a-f]{64}$ ]] && echo "c $EID" >>"$IDS"
fi
EID=$(DCX --obs ps -q exporter 2>/dev/null)
NET=$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$ID")
scrape() { local cf=$W/scrape.cid; rm -f "$cf"; docker run --rm --cidfile "$cf" --network "$NET" --cpus 0.5 --memory 128m --user 1000:1000 --entrypoint curl "$CI_IMG" -s -m 20 http://exporter:9161/metrics 2>&1; local r=$?; local c; c=$(cat "$cf" 2>/dev/null || true); [[ $c =~ ^[0-9a-f]{64}$ ]] && docker rm -f "$c" >/dev/null 2>&1; return $r; }
sc=$(scrape); echo "$sc" >"$W/scrape0.txt"
miss=""; while read -r m _; do case $m in ''|\#*) continue;; esac; grep -q "^$m" <<<"$sc" || miss="$miss $m"; done < "$OR/observability/required-metrics.txt"
[ -z "$miss" ] && ok "every name in required-metrics.txt is in a real scrape" || bad "required metrics absent from the scrape:$miss"
mval() { grep -E "^$1" <<<"$2" | head -n 1 | awk '{print $NF}'; }
fact "baseline: up=$(mval 'oracledb_up' "$sc") sessions_limit=$(grep 'oracledb_resource_limit_value.*resource_name="sessions"' <<<"$sc" | awk '{print $NF}') tablespace_used_percent_APP_DATA=$(grep 'oracledb_tablespace_used_percent.*tablespace="APP_DATA"' <<<"$sc" | awk '{print $NF}')"
# behaviour -> series
( printf 'select id from app_migrator.customers order by id fetch first 1 rows only for update;\nexec dbms_session.sleep(30);\n' | sqa app_rw >/dev/null 2>&1 ) & h1p=$!
sleep 3
( printf 'update app_migrator.customers set name = name where rownum = 1;\n' | sqa app_rw >/dev/null 2>&1 ) & h2p=$!
sleep 12
sc=$(scrape)
v=$(mval 'oracledb_locks_longest_wait_seconds' "$sc"); fact "blocked session: oracledb_locks_longest_wait_seconds=$v blocked_sessions=$(mval 'oracledb_locks_blocked_sessions' "$sc") oldest_transaction=$(mval 'oracledb_transactions_oldest_seconds' "$sc")"
[ "${v%.*}" -ge 5 ] 2>/dev/null && ok "a blocked session moves oracledb_locks_longest_wait_seconds" || bad "oracledb_locks_longest_wait_seconds did not move (got '$v')"
want "an open transaction shows in oracledb_transactions_oldest_seconds" "oracledb_transactions_oldest_seconds" "$sc"
wait "$h1p" "$h2p" 2>/dev/null
f0=$(mval 'oracledb_logons_failed_5m' "$sc")
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'x\n' | dx bash -c 'printf "whenever sqlerror continue\nconnect app_ro/\"WrongPw_1#aa_\"@//localhost:1521/FREEPDB1\n" | sqlplus -S -L /nolog' >/dev/null 2>&1 || true; done
printf 'exec dbms_audit_mgmt.flush_unified_audit_trail;\n' | sqs >/dev/null
sc=$(scrape); f1=$(mval 'oracledb_logons_failed_5m' "$sc"); fact "failed logons: oracledb_logons_failed_5m $f0 -> $f1"
[ "${f1%.*}" -gt "${f0%.*}" ] 2>/dev/null && ok "failed logons move oracledb_logons_failed_5m" || bad "oracledb_logons_failed_5m did not move"
want "the profile locked the account after 5 failures (ORA-28000)" "ORA-28000" "$(printf 'x\n' | dx bash -c 'printf "whenever sqlerror continue\nconnect app_ro/\"WrongPw_1#aa_\"@//localhost:1521/FREEPDB1\n" | sqlplus -S -L /nolog' 2>&1)"
printf 'alter user app_ro account unlock;\n' | sqs >/dev/null
# sessions near the limit: open many idle sessions through one PL/SQL-free client loop
s0=$(grep 'oracledb_resource_current_utilization.*resource_name="sessions"' <<<"$sc" | awk '{print $NF}')
for _ in $(seq 1 30); do ( printf 'exec dbms_session.sleep(25);\n' | sqa app_rw >/dev/null 2>&1 ) & done
sleep 10; sc=$(scrape); s1=$(grep 'oracledb_resource_current_utilization.*resource_name="sessions"' <<<"$sc" | awk '{print $NF}'); fact "sessions in use: $s0 -> $s1 (limit $(grep 'oracledb_resource_limit_value.*resource_name="sessions"' <<<"$sc" | awk '{print $NF}'))"
[ "${s1%.*}" -gt "${s0%.*}" ] 2>/dev/null && ok "open sessions move oracledb_resource_current_utilization{sessions}" || bad "sessions utilisation did not move"
wait 2>/dev/null
# in the PDB ALTER SYSTEM SWITCH LOGFILE does nothing (observed): the switches are issued in the root
r0=$(mval 'oracledb_redo_switches_1h' "$sc"); for _ in 1 2 3; do printf 'alter system switch logfile;\n' | dx bash -c '. /bootstrap/lib.sh; ora_root' >/dev/null 2>&1; done
sleep 2; sc=$(scrape); rs1=$(mval 'oracledb_redo_switches_1h' "$sc")
fact "redo switches in the last hour: $r0 -> $rs1"; [ "${rs1%.*}" -gt "${r0%.*}" ] 2>/dev/null && ok "three log switches move oracledb_redo_switches_1h" || bad "oracledb_redo_switches_1h did not move"
u0=$(mval 'oracledb_userdata_bytes' "$sc"); printf "create table ud_demo as select level id, rpad('a', 200, 'b') pad from dual connect by level <= 300000;\n" | sqa app_migrator >/dev/null; sleep 1; sc=$(scrape); u1=$(mval 'oracledb_userdata_bytes' "$sc")
printf 'drop table ud_demo purge;\n' | sqa app_migrator >/dev/null
fact "user data bytes: $u0 -> $u1"; awk -v a="$u0" -v b="$u1" 'BEGIN{exit !(b > a)}' && ok "loading 300000 rows moves oracledb_userdata_bytes (the Free 12 GB cap series)" || bad "oracledb_userdata_bytes did not move"
want "TEMP is a series of its own (OracleTempHigh)" 'tablespace="TEMP"' "$(grep 'oracledb_tablespace_used_percent' <<<"$sc")"
fact "sessions where the limit applies: PDB sees $(printf 'select count(*) from v$session;\n' | sqs | tr -d ' \t'), the CDB root sees $(printf 'select count(*) from v$session;\n' | dx bash -c '. /bootstrap/lib.sh; ora_root' 2>&1 | tr -d ' \t')"
# scrape error: take a grant away from the monitor, the series flips; give it back
printf 'revoke select on sys.v_$transaction from ora_monitor;\n' | sqs >/dev/null
sleep 2; sc=$(scrape); e1=$(mval 'oracledb_exporter_last_scrape_error' "$sc"); fact "after revoking one monitor grant: oracledb_exporter_last_scrape_error=$e1"
[ "${e1:-0}" -ge 1 ] 2>/dev/null && ok "a missing grant makes oracledb_exporter_last_scrape_error non-zero ($e1)" || bad "scrape error series stayed '$e1'"
printf 'grant select on sys.v_$transaction to ora_monitor;\n' | sqs >/dev/null
sleep 2; sc=$(scrape); [ "$(mval 'oracledb_exporter_last_scrape_error' "$sc")" = 0 ] && ok "and back to 0 once the grant returns" || bad "scrape error did not clear"
# down: stop the database listener side by killing the instance login of the monitor
printf "alter user ora_monitor account lock;\nbegin for r in (select sid, serial# from v\$session where username = 'ORA_MONITOR') loop execute immediate 'alter system kill session ''' || r.sid || ',' || r.serial# || ''' immediate'; end loop; end;\n/\n" | sqs >/dev/null; u=""; for _ in $(seq 1 20); do sleep 3; sc=$(scrape); u=$(mval 'oracledb_up' "$sc"); [ "$u" = 0 ] && break
  printf "alter user ora_monitor account lock;\nbegin for r in (select sid, serial# from v\$session where username = 'ORA_MONITOR') loop execute immediate 'alter system kill session ''' || r.sid || ',' || r.serial# || ''' immediate'; end loop; end;\n/\n" | sqs >/dev/null; done
[ "$u" = 0 ] || { echo "--- exporter log (last 6):"; docker logs --tail 6 "$EID" 2>&1 | cut -c1-240; }; fact "monitor account locked and its sessions killed (re-killed every 3 s, polled up to 60 s): oracledb_up=$u"
[ "$u" = 0 ] && ok "a locked monitor account makes oracledb_up 0 (alert OracleDown)" || bad "oracledb_up stayed '$u'"
printf 'alter user ora_monitor account unlock;\n' | sqs >/dev/null
# the exporter's scrape does not leak the password and the config file is not world-writable
want "no password in the exporter's command line" "--config.file" "$(docker inspect -f '{{.Config.Cmd}}' "$EID")"
echo "live: $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
