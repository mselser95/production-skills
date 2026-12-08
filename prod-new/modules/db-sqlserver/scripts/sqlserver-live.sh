#!/usr/bin/env bash
# NEVER EXECUTED: the Resource Governor probes (section GOVERNOR below) and the trace-flag probe were written without a running SQL Server and have not run once;
# the first owner-run lane is their first run. Do not read a green here as proof until it has been run.
# sqlserver-live.sh - NEEDS DOCKER and an accepted licence (ACCEPT_EULA=Y exported by you). Brings up its OWN compose project (SQLSERVER_LIVE_PREFIX, default
# sqlsrvlive), bootstraps, and probes the RUNNING server: settings.table read back from the catalog, the grant set (both directions), every denied
# statement, verified TLS, TLS 1.1 refusal, the BACKUP -> RESTORE drill (counts + checksum), two migrators at once, a migration failing halfway. Then it tears
# down ONLY its own project. Not run in CI. Every wait has a DEADLINE; every compose call goes through `timeout`.
# SQLSERVER_MUT_DIR=<copy of sqlserver/> runs a mutated copy (live-mutants lane). Needs bash, python3, openssl, docker.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${SQLSERVER_MUT_DIR:-$(cd "$HERE/.." && pwd)/sqlserver}
PROJ=${SQLSERVER_LIVE_PREFIX:-sqlsrvlive}-$$-$(date +%s | tail -c 5)
W=$(mktemp -d "${TMPDIR:-/tmp}/sqlsrvlive.XXXXXX")
U=$W/unit; mkdir -p "$U"; cp -R "$SRC/." "$U/"
export SQLSERVER_SECRETS_DIR=$W/sec SQLSERVER_PROJECT=$PROJ
PASS=0; FAIL=0
DEADLINE=$((SECONDS + ${SQLSERVER_LIVE_BUDGET:-1500}))
dl() { [ "$SECONDS" -lt "$DEADLINE" ] || { bad "the live budget (${SQLSERVER_LIVE_BUDGET:-1500}s) is spent before: $1"; exit 1; }; }
ok() { PASS=$((PASS+1)); echo "PASS $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $*"; }
chk() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok "$msg"; else bad "$msg"; fi; }
DC() { timeout 420 bash "$U/bootstrap/dc.sh" "$@"; }
ADM() { DC exec -T sqlserver bash /bootstrap/sql.sh ops_admin -h -1 -W -s '|' "$@" </dev/null; }
ADMI() { DC exec -T sqlserver bash /bootstrap/sql.sh ops_admin -h -1 -W -s '|' "$@"; }   # reads a script from stdin
RUNQ() { local a=$1; shift; DC run --rm -T --entrypoint bash bootstrap /bootstrap/sql.sh "$a" -h -1 -W -s '|' "$@" </dev/null; }
dump_state() { echo "--- compose ps"; DC ps -a 2>&1 | tail -8; echo "--- server log tail"; DC logs --tail 25 sqlserver 2>&1 | tail -25; }
cleanup() {
  local rc=$?
  DC down -v --remove-orphans >/dev/null 2>&1 || true
  case $W in */sqlsrvlive.*) rm -rf -- "$W";; esac
  left=$(docker ps -a --filter "name=$PROJ" --format '{{.Names}}' | wc -l | tr -d ' ')
  [ "$left" = 0 ] && echo "teardown: no container of $PROJ left" || echo "teardown: $left container(s) of $PROJ left"
  echo "$PASS PASS, $FAIL FAIL"
  [ "$FAIL" = 0 ] && [ "$rc" = 0 ] || exit 1
}
trap cleanup EXIT
exec > >(tee "$W/stdout.log") 2>&1
[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }
bash "$U/bootstrap/tls-init.sh" "$SQLSERVER_SECRETS_DIR" || { echo "FAIL tls-init"; exit 1; }
# the weird password: & ' \ $ " and a space, through the hex path into CREATE USER and back through the login
WEIRD="Aa1&'\\\$\"x y"
chmod u+w "$SQLSERVER_SECRETS_DIR/mssql_app_rw_password"; printf '%s' "$WEIRD" >"$SQLSERVER_SECRETS_DIR/mssql_app_rw_password"; chmod 0400 "$SQLSERVER_SECRETS_DIR/mssql_app_rw_password"
rcpt() { python3 -I "$U/bootstrap/migration_policy.py" --receipt "$U/migrations"; }
MIGRATE_POLICY_RECEIPT=$(rcpt) || { echo "FAIL the classifier refused the migrations"; exit 1; }; export MIGRATE_POLICY_RECEIPT
NFILES=$(find "$U/migrations" -name '[0-9][0-9][0-9][0-9]_*.sql' | wc -l | tr -d ' ')
if DC up -d --wait --wait-timeout 300 sqlserver >"$W/up.log" 2>&1; then ok "server healthy over verified TLS"; else bad "server did not become healthy"; tail -5 "$W/up.log"; dump_state; exit 1; fi
if DC run --rm -T bootstrap >"$W/boot.log" 2>&1 </dev/null && grep -q "migrate: $NFILES applied, $NFILES total" "$W/boot.log"; then ok "bootstrap: roles + $NFILES migrations applied"; else bad "bootstrap failed"; tail -8 "$W/boot.log"; dump_state; exit 1; fi
chk "re-running the bootstrap is idempotent (nothing to apply)" bash -c "DC() { timeout 420 bash '$U/bootstrap/dc.sh' \"\$@\"; }; o=\$(DC run --rm -T bootstrap </dev/null 2>&1); grep -q 'migrate: 0 applied, $NFILES total' <<<\"\$o\""

dl "probes of the acc"
# ---------- probes of the accounts: queued, run in ONE job container, judged on the host ----------
Q="$W/queue.txt"; : >"$Q"; NAMES=()
q() { NAMES+=("$3"); printf '%s|%s|%s\n' "$1" "$2" "$4" >>"$Q"; }   # q ACCOUNT ok|denied "name" "SQL"
q app_rw ok "weird password: app_rw logs in and writes" "INSERT INTO app.customers (email) VALUES (N'live@example.test'); SELECT COUNT(*) FROM app.customers"
q app_rw denied "app_rw cannot create a table" "CREATE TABLE app.zz_x (a int)"
q app_rw denied "app_rw cannot drop a table" "DROP TABLE app.order_lines"
q app_rw denied "app_rw cannot alter a table" "ALTER TABLE app.customers ADD zz int"
q app_rw denied "app_rw cannot touch the ledger (read)" "SELECT COUNT(*) FROM migrations.ledger"
q app_rw denied "app_rw cannot touch the ledger (write)" "DELETE FROM migrations.ledger"
q app_rw denied "app_rw cannot grant" "GRANT SELECT ON SCHEMA::app TO app_ro"
q app_ro ok "app_ro positive control" "SELECT COUNT(*) FROM app.customers"
q app_ro denied "app_ro cannot write (insert)" "INSERT INTO app.customers (email) VALUES (N'x@example.test')"
q app_ro denied "app_ro cannot write (update)" "UPDATE app.customers SET email = N'y@example.test'"
q app_ro denied "app_ro cannot write (delete)" "DELETE FROM app.customers"
q app_migrator ok "app_migrator positive control" "SELECT COUNT(*) FROM migrations.ledger"
q app_migrator denied "app_migrator cannot drop or alter the ledger (drop)" "DROP TABLE migrations.ledger"
q app_migrator denied "app_migrator cannot drop or alter the ledger (update)" "UPDATE migrations.ledger SET name = N'x'"
q app_migrator denied "app_migrator cannot drop or alter the ledger (delete)" "DELETE FROM migrations.ledger"
q app_migrator denied "app_migrator cannot drop or alter the ledger (alter)" "ALTER TABLE migrations.ledger ADD zz int"
q app_migrator denied "app_migrator cannot create a login" "CREATE LOGIN zz_x WITH PASSWORD = N'Aa1!zzzzzzzzzzzzzz'"
q app_backup denied "app_backup cannot read tables" "SELECT COUNT(*) FROM app.customers"
JOB='while IFS="|" read -r acct expect sql; do out=$(bash /bootstrap/sql.sh "$acct" -h -1 -W -Q "SET NOCOUNT ON; $sql" 2>&1); rc=$?; printf "%s\t%s\t%s\n" "$expect" "$rc" "$(printf %s "$out" | tr "\n" " " | cut -c1-160)"; done'
if ! DC run --rm -T --entrypoint bash bootstrap -c "$JOB" <"$Q" >"$W/res.txt" 2>"$W/res.err"; then bad "probe job failed"; tail -3 "$W/res.err"; fi
OBJECTS_EXIST=$(ADM -d app -Q "SET NOCOUNT ON; SELECT CASE WHEN OBJECT_ID(N'app.order_lines') IS NOT NULL AND OBJECT_ID(N'app.customers') IS NOT NULL AND OBJECT_ID(N'migrations.ledger') IS NOT NULL THEN 1 ELSE 0 END" | tr -d '\r\n ')
i=0
while IFS=$'\t' read -r expect rc msg; do
  n=${NAMES[$i]:-?}; i=$((i+1))
  if [ "$expect" = ok ]; then { [ "$rc" = 0 ] && ok "$n"; } || { bad "$n: $msg"; }
  else
    # 229/230/262/297/300/916/15247/33010/4060 are permission errors. 3701 and 15151 also mean "does not exist": they count as a denial ONLY because the
    # targeted objects were proven to exist (as a privileged principal) before the probes ran (OBJECTS_EXIST).
    if [ "$rc" != 0 ] && grep -qE "Msg (229|230|262|297|300|916|15247|33010|4060)\\b" <<<"$msg" && ! grep -qi "login failed" <<<"$msg"; then ok "$n"
    elif [ "$rc" != 0 ] && [ "$OBJECTS_EXIST" = 1 ] && grep -qE "Msg (3701|15151)\\b" <<<"$msg" && ! grep -qi "login failed" <<<"$msg"; then ok "$n (object exists, so the error is a permission refusal)"
    else bad "$n: rc=$rc $msg"; fi
  fi
done <"$W/res.txt"
[ "$i" = "${#NAMES[@]}" ] || bad "probe job returned $i of ${#NAMES[@]} results"

dl "server-side facts"
# ---------- server-side facts ----------
chk "positive control: the administrator answers" ADM -Q "SELECT 1"
python3 -I - "$U/conf/settings.table" >"$W/settings.sql" <<'PY'
import sys
rows = [l.split(" = ", 1) for l in open(sys.argv[1]) if l.strip() and not l.startswith("#")]
parts = []
for k, v in rows:
    k, v = k.strip(), v.strip()
    if k.startswith("db."): parts.append("SELECT N'%s' AS k, CAST(%s AS nvarchar(60)) AS v FROM sys.databases WHERE name = N'app'" % (k, k[3:]))
    elif k.startswith("cfg."): parts.append("SELECT N'%s', CAST(value_in_use AS nvarchar(60)) FROM sys.configurations WHERE name = N'%s'" % (k, k[4:]))
    elif k == "login.sa.is_disabled": parts.append("SELECT N'%s', CAST(is_disabled AS nvarchar(60)) FROM sys.server_principals WHERE name = N'sa'" % k)
print("SET NOCOUNT ON; " + " UNION ALL ".join(parts) + ";")
PY
ADMI -i /dev/stdin <"$W/settings.sql" | tr -d '\r' | sed '/^$/d' | sort >"$W/live.tsv" 2>"$W/live.err"
python3 -I - "$U/conf/settings.table" "$W/live.tsv" >"$W/settings.out" <<'PY'
import sys
want = {k.strip(): v.strip() for k, v in (l.split(" = ", 1) for l in open(sys.argv[1]) if l.strip() and not l.startswith("#"))}
got = dict(l.rstrip("\n").split("|", 1) for l in open(sys.argv[2]) if "|" in l)
bad = [(k, v, got.get(k)) for k, v in want.items() if got.get(k) != v]
print("MISMATCH %s" % bad if bad else "OK %d rows" % len(want))
PY
if grep -q '^OK' "$W/settings.out"; then ok "settings.table read back from the running server ($(cat "$W/settings.out"))"; else bad "settings.table read back: $(cat "$W/settings.out")"; fi
SAOUT=$(DC exec -T sqlserver bash /bootstrap/sa-probe.sh 2>&1 </dev/null); grep -qE "Msg 18470|Reason: The account is disabled" <<<"$SAOUT" && ok "sa is disabled (login refused: the account is disabled)" || bad "sa is disabled: $(echo "$SAOUT" | head -c 120)"
SYSADM=$(ADM -Q "SET NOCOUNT ON; SELECT m.name FROM sys.server_role_members rm JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id AND r.name = N'sysadmin' JOIN sys.server_principals m ON m.principal_id = rm.member_principal_id ORDER BY m.name" | tr -d '\r' | sed '/^$/d' | paste -sd, -)
BADSA=$(tr ',' '\n' <<<"$SYSADM" | grep -v -x -e ops_admin -e sa -e 'BUILTIN\\Administrators' -e 'NT AUTHORITY\\NETWORK SERVICE' | paste -sd, -)
if grep -q -x ops_admin < <(tr ',' '\n' <<<"$SYSADM") && [ -z "$BADSA" ]; then ok "ops_admin is the only sysadmin (besides sa and the image's built-in service principals: $SYSADM)"; else bad "ops_admin is the only sysadmin: got '$SYSADM'"; fi
# the PINNED literal grant table (written by hand from the design, NOT derived from 30-roles.sql: deriving it would make the comparison a tautology)
LC_ALL=C sort >"$W/want_grants.txt" <<'GRANTS'
MEMBER|db_backupoperator|app_backup
MEMBER|r_app_ro|app_ro
MEMBER|r_app_rw|app_rw
MEMBER|r_migrator|app_migrator
r_app_ro|SELECT|SCHEMA::app
r_app_rw|DELETE|SCHEMA::app
r_app_rw|INSERT|SCHEMA::app
r_app_rw|SELECT|SCHEMA::app
r_app_rw|UPDATE|SCHEMA::app
r_migrator|ALTER|SCHEMA::app
r_migrator|CREATE TABLE|
r_migrator|CREATE VIEW|
r_migrator|INSERT|OBJECT::migrations.ledger
r_migrator|REFERENCES|SCHEMA::app
r_migrator|SELECT|OBJECT::migrations.ledger
r_migrator|SELECT|SCHEMA::app
GRANTS
cat >"$W/grants.sql" <<'SQL'
SET NOCOUNT ON;
SELECT dp.name COLLATE DATABASE_DEFAULT + N'|' + p.permission_name COLLATE DATABASE_DEFAULT + N'|' + CASE p.class WHEN 0 THEN N'' WHEN 3 THEN N'SCHEMA::' + SCHEMA_NAME(p.major_id) WHEN 1 THEN N'OBJECT::' + OBJECT_SCHEMA_NAME(p.major_id) + N'.' + OBJECT_NAME(p.major_id) ELSE N'OTHER' END
FROM sys.database_permissions p JOIN sys.database_principals dp ON dp.principal_id = p.grantee_principal_id
WHERE dp.name IN (N'r_app_rw', N'r_app_ro', N'r_migrator', N'app_rw', N'app_ro', N'app_migrator', N'app_backup', N'public', N'guest') AND p.state_desc <> N'DENY' AND p.permission_name <> N'CONNECT' AND p.major_id >= 0 AND NOT (dp.name = N'public' AND p.permission_name LIKE N'VIEW ANY COLUMN%') AND NOT (dp.name IN (N'public', N'guest') AND p.class = 1 AND OBJECT_SCHEMA_NAME(p.major_id) = N'sys')
UNION ALL
SELECT N'MEMBER|' + r.name COLLATE DATABASE_DEFAULT + N'|' + m.name COLLATE DATABASE_DEFAULT FROM sys.database_role_members rm JOIN sys.database_principals r ON r.principal_id = rm.role_principal_id JOIN sys.database_principals m ON m.principal_id = rm.member_principal_id WHERE m.name <> N'dbo';
SQL
ADMI -d app -i /dev/stdin <"$W/grants.sql" 2>&1 | tr -d '\r' | sed '/^$/d' | LC_ALL=C sort -u >"$W/got_grants.txt"
if [ "${SQLSERVER_MUT_SKIP:-}" = grants ]; then echo "SKIP grants equal the pinned table (mutant run: the behaviour probes must catch it)"
elif diff -u "$W/want_grants.txt" "$W/got_grants.txt" >"$W/grants.diff"; then ok "grants equal the pinned table (database level, set equality both ways)"; else bad "grants equal the pinned table: $(head -c 300 "$W/grants.diff" | tr '\n' ' ')"; fi
MON=$(ADM -Q "SET NOCOUNT ON; SELECT p.permission_name FROM sys.server_permissions p JOIN sys.server_principals s ON s.principal_id = p.grantee_principal_id WHERE s.name = N'monitor' AND p.permission_name <> N'CONNECT SQL'" | tr -d '\r' | sed '/^$/d' | paste -sd, -)
[ "$MON" = "VIEW SERVER STATE" ] && ok "monitor holds exactly VIEW SERVER STATE" || bad "monitor holds '$MON'"
chk "monitor positive control: reads server state" DC exec -T sqlserver bash /bootstrap/sql.sh monitor -Q "SELECT COUNT(*) FROM sys.dm_exec_connections"
MD=$(DC exec -T sqlserver bash /bootstrap/sql.sh monitor -Q "SELECT COUNT(*) FROM app.app.customers" 2>&1 </dev/null); grep -qiE "not able to access|permission|denied" <<<"$MD" && ok "monitor cannot read application data" || bad "monitor cannot read application data: $MD"

dl "GOVERNOR"
# ---------- Resource Governor (query limits). NEVER EXECUTED: these lines were written without a running SQL Server and have not run once.
# The classifier reads SUSER_SNAME() for CONTAINED users (no server login exists); whether that returns the user name is NOT confirmed by any
# documentation read for this module: a RED on "an app login session lands in g_app" is the first thing the owner-run lane may show.
GOVQ="SET NOCOUNT ON; SELECT g.name FROM sys.dm_exec_sessions s JOIN sys.dm_resource_governor_workload_groups g ON g.group_id = s.group_id WHERE s.login_name = N"
gov_row=$(ADM -Q "SET NOCOUNT ON; SELECT CONCAT(is_enabled, N'|', OBJECT_NAME(classifier_function_id, 1)) FROM sys.resource_governor_configuration" | tr -d '\r' | head -1)
[ "$gov_row" = "1|fn_rg_classifier" ] && ok "resource governor is enabled with the classifier" || bad "resource governor is enabled with the classifier (got '$gov_row')"
gov_lim=$(ADM -Q "SET NOCOUNT ON; SELECT CONCAT(request_max_cpu_time_sec, N'|', request_memory_grant_timeout_sec, N'|', max_dop) FROM sys.resource_governor_workload_groups WHERE name = N'g_app'" | tr -d '\r' | head -1)
[ "$gov_lim" = "30|10|4" ] && ok "g_app carries 30 s CPU, 10 s grant wait, DOP 4" || bad "g_app limits (got '$gov_lim')"
tf_row=$(ADM -Q "DBCC TRACESTATUS(2422, -1) WITH NO_INFOMSGS" | tr -d '\r' | head -1)
case $tf_row in 2422\|1\|1\|*) ok "trace flag 2422 is on";; *) bad "trace flag 2422 is on (got '$tf_row')";; esac
# a long-lived session per login, then read its group from the administrator's session
for who in app_rw app_migrator; do
  ( RUNQ "$who" -Q "WAITFOR DELAY '00:00:20'" >/dev/null 2>&1 & )
done
dl "GOVERNOR sessions"
gov_group() { ADM -Q "$GOVQ N'$1'" | tr -d '\r' | head -1; }
GOV_DEADLINE=$((SECONDS + 20))
until { [ -n "$(gov_group app_rw)" ] && [ -n "$(gov_group app_migrator)" ]; } || [ "$SECONDS" -ge "$GOV_DEADLINE" ]; do sleep 1; done
g_rw=$(gov_group app_rw)
g_mig=$(gov_group app_migrator)
[ "$g_rw" = "g_app" ] && ok "an app login session lands in g_app" || bad "an app login session lands in g_app (got '$g_rw')"
[ "$g_mig" = "default" ] && ok "the migrator session stays in default" || bad "the migrator session stays in default (got '$g_mig')"
# the limit itself: a CPU loop past 30 s of CPU is aborted with error 10961 (only because trace flag 2422 is on)
cpu_out=$(timeout 150 bash "$U/bootstrap/dc.sh" run --rm -T --entrypoint bash bootstrap /bootstrap/sql.sh app_rw -Q "DECLARE @i bigint = 0; WHILE @i < 20000000000 SET @i += 1;" 2>&1 </dev/null)
case $cpu_out in *10961*) ok "a request past REQUEST_MAX_CPU_TIME_SEC is aborted (10961)";; *) bad "a request past REQUEST_MAX_CPU_TIME_SEC is aborted (10961): $(printf '%s' "$cpu_out" | head -c 200)";; esac

dl "TLS"
# ---------- TLS ----------
ENC=$(ADM -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.dm_exec_connections WHERE encrypt_option <> 'TRUE'" | tr -d '\r\n ')
[ "$ENC" = 0 ] && ok "every session is encrypted" || bad "every session is encrypted: $ENC unencrypted"
NEG=$(DC exec -T sqlserver bash -c 'SQLCMDPASSWORD=$(cat /run/secrets/mssql_ops_admin_password) SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt /opt/mssql-tools18/bin/sqlcmd -S localhost,1433 -N -U ops_admin -Q "SELECT 1"' 2>&1 </dev/null) # tls-negative-probe
if grep -qi "certificate" <<<"$NEG" && ! grep -q '^1' <<<"$NEG"; then ok "login verifies the certificate (an untrusted CA is refused)"; else bad "login verifies the certificate: $(echo "$NEG" | head -c 160)"; fi
printf 'openssl_conf = o\n[o]\nssl_conf = ss\n[ss]\nsystem_default = sd\n[sd]\nMinProtocol = TLSv1\nMaxProtocol = TLSv1.1\nCipherString = DEFAULT@SECLEVEL=0\n' >"$W/tls11.cnf"
printf 'openssl_conf = o\n[o]\nssl_conf = ss\n[ss]\nsystem_default = sd\n[sd]\nMinProtocol = TLSv1\nMaxProtocol = TLSv1.2\nCipherString = DEFAULT@SECLEVEL=0\n' >"$W/tls12.cnf"
DC exec -T sqlserver bash -c 'cat >/tmp/tls11.cnf' <"$W/tls11.cnf" >/dev/null 2>&1; DC exec -T sqlserver bash -c 'cat >/tmp/tls12.cnf' <"$W/tls12.cnf" >/dev/null 2>&1
T12=$(DC exec -T -e OPENSSL_CONF=/tmp/tls12.cnf sqlserver bash /bootstrap/sql.sh ops_admin -h -1 -Q "SET NOCOUNT ON; SELECT 1" 2>&1 </dev/null | tr -d '\r\n ')
T11=$(DC exec -T -e OPENSSL_CONF=/tmp/tls11.cnf sqlserver bash /bootstrap/sql.sh ops_admin -h -1 -Q "SET NOCOUNT ON; SELECT 1" 2>&1 </dev/null | tr -d '\r\n ')
if [ "$T12" = 1 ] && [ "$T11" != 1 ]; then ok "TLS 1.1 is refused (client capped at 1.1 fails, capped at 1.2 works)"; else bad "TLS 1.1 is refused: tls1.2 client='$T12' tls1.1 client='$(echo "$T11" | head -c 100)'"; fi

dl "backup -> restore"
# ---------- backup -> restore drill ----------
SRC_N=$(ADM -d app -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM app.customers" | tr -d '\r\n ')
SRC_C=$(ADM -d app -Q "SET NOCOUNT ON; SELECT CHECKSUM_AGG(CHECKSUM(customer_id, email)) FROM app.customers" | tr -d '\r\n ')
if DC --profile backup run --rm -T backup >"$W/bk.log" 2>&1 </dev/null; then ok "backup job ran as app_backup (CHECKSUM, COMPRESSION)"; else bad "backup job failed"; tail -4 "$W/bk.log"; fi
ADM -Q "RESTORE VERIFYONLY FROM DISK = N'/var/opt/mssql/data/app_full.bak' WITH CHECKSUM" >"$W/verify.log" 2>&1
ADM -Q "RESTORE DATABASE app_restore FROM DISK = N'/var/opt/mssql/data/app_full.bak' WITH MOVE N'app_data' TO N'/var/opt/mssql/data/app_restore.mdf', MOVE N'app_log' TO N'/var/opt/mssql/data/app_restore_log.ldf', CHECKSUM, REPLACE" >"$W/restore.log" 2>&1
DST_N=$(ADM -d app_restore -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM app.customers" | tr -d '\r\n ')
DST_C=$(ADM -d app_restore -Q "SET NOCOUNT ON; SELECT CHECKSUM_AGG(CHECKSUM(customer_id, email)) FROM app.customers" | tr -d '\r\n ')
if [ -n "$SRC_N" ] && [ "$SRC_N" -ge 1 ] 2>/dev/null && [ "$SRC_N" = "$DST_N" ] && [ "$SRC_C" = "$DST_C" ] && [ -n "$SRC_C" ]; then ok "backup restore drill (restored under another name: $DST_N rows, checksum equal)"; else bad "backup restore drill: source $SRC_N/$SRC_C restored $DST_N/$DST_C $(tail -2 "$W/restore.log" | tr '\n' ' ')"; fi
ADM -Q "DROP DATABASE IF EXISTS app_restore" >/dev/null 2>&1

dl "two migrators"
# ---------- two migrators at once, and a migration failing halfway ----------
printf 'SET XACT_ABORT ON;\nCREATE TABLE app.twomig (id int NOT NULL, CONSTRAINT pk_twomig PRIMARY KEY CLUSTERED (id));\n' >"$U/migrations/$(printf '%04d' $((NFILES+1)))_two_migrators.sql"
export MIGRATE_POLICY_RECEIPT; MIGRATE_POLICY_RECEIPT=$(rcpt) || { echo "FAIL the classifier refused or could not judge the migrations"; exit 1; }
( DC run --rm -T --entrypoint bash bootstrap /bootstrap/migrate.sh >"$W/m1.log" 2>&1 </dev/null; echo $? >"$W/m1.rc" ) &
( DC run --rm -T --entrypoint bash bootstrap /bootstrap/migrate.sh >"$W/m2.log" 2>&1 </dev/null; echo $? >"$W/m2.rc" ) &
wait
ROWS=$(ADM -d app -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM migrations.ledger WHERE version = $((NFILES+1))" | tr -d '\r\n ')
if [ "$(cat "$W/m1.rc" "$W/m2.rc" 2>/dev/null | tr '\n' ' ')" = "0 0 " ] && [ "$ROWS" = 1 ]; then ok "two migrators at once: both exit 0, exactly one ledger row"; else bad "two migrators at once: rc=$(cat "$W/m1.rc" "$W/m2.rc" 2>/dev/null | tr '\n' ' ') ledger rows=$ROWS"; fi
# --- round 4 (WRITTEN, NOT VALIDATED): the monitor login's only msdb permission is SELECT on dbo.backupset, with no role membership ---
MSG=$(ADM -d msdb -Q "SET NOCOUNT ON; SELECT p.permission_name + N'|' + p.class_desc + N'|' + OBJECT_NAME(p.major_id) FROM sys.database_permissions p JOIN sys.database_principals u ON u.principal_id = p.grantee_principal_id WHERE u.name = N'monitor' AND p.permission_name <> N'CONNECT'" | tr -d '\r' | sed '/^$/d' | sort | paste -sd, -)
MROL=$(ADM -d msdb -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.database_role_members rm JOIN sys.database_principals m ON m.principal_id = rm.member_principal_id WHERE m.name = N'monitor'" | tr -d '\r\n ')
[ "$MSG" = "SELECT|OBJECT_OR_COLUMN|backupset" ] && [ "$MROL" = 0 ] && ok "monitor's msdb grant is SELECT on dbo.backupset only, with no role membership" || bad "monitor's msdb grant: permissions=[$MSG] roles=[$MROL]"
BAGE=$(DC exec -T sqlserver bash /bootstrap/sql.sh monitor -h -1 -W -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM msdb.dbo.backupset" 2>&1 </dev/null | tr -d '\r\n ')
grep -qE '^[0-9]+$' <<<"$BAGE" && ok "monitor can read msdb.dbo.backupset (the backup-age metric's source)" || bad "monitor reading msdb.dbo.backupset: $(echo "$BAGE" | head -c 120)"
# --- added in review round 2 (WRITTEN, NOT VALIDATED: the server was not started in that round) ---
ADM -d app -Q "CREATE VIEW app.v_chain_probe AS SELECT version AS v FROM migrations.ledger" >/dev/null 2>&1
VC=$(DC exec -T sqlserver bash /bootstrap/sql.sh app_ro -Q "SELECT COUNT(*) FROM app.v_chain_probe" 2>&1 </dev/null)
grep -qE "Msg 229" <<<"$VC" && ok "a dbo-owned app view over migrations.ledger does not chain ownership (the ledger has its own owner)" || bad "ownership chain into the ledger: $(echo "$VC" | head -c 160)"
ADM -d app -Q "DROP VIEW IF EXISTS app.v_chain_probe" >/dev/null 2>&1
M1F=$(find "$U/migrations" -name '0001_*.sql' | head -n 1); cp "$M1F" "$W/m1.orig"; printf '\n-- edited after it was applied\n' >>"$M1F"
MIGRATE_POLICY_RECEIPT=$(rcpt) || { echo "FAIL the classifier refused or could not judge the migrations"; exit 1; }
if DC run --rm -T --entrypoint bash bootstrap /bootstrap/migrate.sh >"$W/edit.log" 2>&1 </dev/null; then bad "an edited, already applied migration was accepted"; elif grep -q "changed after it was applied" "$W/edit.log"; then ok "an edited, already applied migration is refused (checksum drift)"; else bad "edited applied migration failed for another reason: $(head -c 160 "$W/edit.log")"; fi
cp "$W/m1.orig" "$M1F"
V=$((NFILES+2))
printf 'SET XACT_ABORT ON;\nCREATE TABLE app.half_a (id int NOT NULL, CONSTRAINT pk_half_a PRIMARY KEY CLUSTERED (id));\nALTER TABLE app.no_such_table ADD zz int;\n' >"$U/migrations/$(printf '%04d' $V)_half.sql"
MIGRATE_POLICY_RECEIPT=$(rcpt) || { echo "FAIL the classifier refused or could not judge the migrations"; exit 1; }
if DC run --rm -T --entrypoint bash bootstrap /bootstrap/migrate.sh >"$W/half.log" 2>&1 </dev/null; then bad "migration failing halfway: the runner reported success"; else
  LEFT=$(ADM -d app -Q "SET NOCOUNT ON; SELECT (SELECT COUNT(*) FROM sys.tables WHERE name = N'half_a') + (SELECT COUNT(*) FROM migrations.ledger WHERE version = $V)" | tr -d '\r\n ')
  [ "$LEFT" = 0 ] && ok "migration failing halfway leaves nothing behind (no table, no ledger row)" || bad "migration failing halfway left $LEFT object(s)"
fi
rm -f "$U/migrations/$(printf '%04d' $V)_half.sql"
