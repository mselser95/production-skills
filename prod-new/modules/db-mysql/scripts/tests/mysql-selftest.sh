#!/usr/bin/env bash
# mysql-selftest.sh - hermetic: drives scripts/mysql-check.sh over a scratch copy of the real module, one or more
# mutations per rule (including every bypass a reviewer found: other spellings of a grant, a literal password in an
# argv, a duplicate cnf key, flow-style ports, an unhardened extra service...). Each mutation is asserted APPLIED (the
# tree differs afterwards) and must turn exactly its rule RED; the unmutated control must be green. bash, python3 and
# coreutils only; no docker. Mutations run 4 at a time. Prints `N ok, M failed`; exit 1 on any failure.
# shellcheck disable=SC2034,SC2016  # G1..G10, RS, EXTRA are read by the eval-ed mutation strings
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/mysql-check.sh
CHECK_ASM=$CHECK  # the assembled case deliberately runs WITHOUT --manifest
# manifest cases need module.json, which the assembler never ships: they run in the module tree and are skipped in an assembled repository
if [ -f "$MOD/module.json" ]; then MF=(--manifest); echo "manifest cases: run"; else MF=(); echo "manifest cases: skipped (no module.json: assembled repository)"; fi
T=$(mktemp -d "${TMPDIR:-/tmp}/mysql-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
# sub FILE OLD NEW [all]: literal replace; refuses when OLD is absent (a vacuous mutation) or nothing changed.
sub() { local f=$1 old=$2 new=$3 s t; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  if [ -n "${4:-}" ]; then t=${s//"$old"/$new}; else t=${s/"$old"/$new}; fi
  [ "$s" != "$t" ] || { echo "mutation changed nothing in $f" >&2; return 1; }
  printf '%s\n' "$t" > "$f"; }
# stamp_first FILE: move the 3 `prom=`/printf/mv lines of backup.sh ahead of the --prepare line (a stamp written before the backup is prepared)
stamp_first() { python3 -B - "$1" <<'PYE'
import sys
p = sys.argv[1]; L = open(p).read().split("\n")
i = [k for k, l in enumerate(L) if l.startswith("prom=")][0]; blk = L[i:i + 3]; del L[i:i + 3]
j = [k for k, l in enumerate(L) if "--prepare" in l and not l.startswith("#")][0]; L[j:j] = blk
open(p, "w").write("\n".join(L))
PYE
}
# dead_as FILE LINE KIND: replace the one real line LINE by a decoy that keeps its text but can never run: iffalse (then-branch of `if false`), whilefalse (body of
# `while false`), elsedead (else-branch of `if true`), heredoc (body of a printed `cat <<`). Refuses (via sub) when LINE is absent or nothing changed.
dead_as() { local f=$1 l=$2 k=$3 r
  case $k in iffalse) r=$'if false; then\n'"$l"$'\nfi';; whilefalse) r=$'while false; do\n'"$l"$'\ndone';;
    elsedead) r=$'if true; then\n:\nelse\n'"$l"$'\nfi';; heredoc) r=$'cat <<'"'"'ZZ'"'"$'\n'"$l"$'\nZZ';; *) return 1;; esac
  sub "$f" "$l" "$r"; }
BPW='printf '"'"'mysql_backup_last_success_timestamp_seconds %s\n'"'"' "$(date +%s)" > "$prom.tmp"'
appendf() { printf '%s\n' "$2" >> "$1"; }
DG=sha256:4aaf88b3106382c8c18e49f0cec60267be618fc22f858c4503afb2a2555afed3
ZERO="'*0000000000000000000000000000000000000000'"
RS="CREATE USER IF NOT EXISTS 'app_ro'@'%' IDENTIFIED BY PASSWORD $ZERO REQUIRE SSL;"
G1=$'GRANT ALL ON `app`.* TO `app_rw`@`%`;'
G2='GRANT ALL ON *.* TO app_rw;'
G3="grant all privileges on *.* to 'app_rw'@'%';"
G4=$'GRANT SELECT,\n  INSERT\n  ON *.* TO \'app_ro\'@\'%\';'
G5="GRANT SELECT ON \`app\`.* TO 'app_ro'@'%' WITH GRANT OPTION;"
G6='/*!GRANT ALL ON *.* TO app_rw*/;'
G7="GRANT SELECT ON *.* TO 'intruder'@'%';"
G8="CREATE USER 'app_ro'@'%' IDENTIFIED BY 'abc12345' REQUIRE SSL;"
G9="GRANT FILE ON *.* TO 'app_rw'@'%';"
G10="grant select on \`app\`.* to app_rw@'%' with grant option;"
EXTRA=$'  extra:\n    image: mariadb:12.3.3@'$DG$'\n    user: "999:999"\nvolumes:\n  mysql-data: {}'
fresh() { rm -rf "$T/m$1"; mkdir -p "$T/m$1"; cp -R "$MOD/." "$T/m$1/"; }
# add_case FILE LINE: after the first `exp_alerts: []` line add one more case for the SAME alert whose exp_alerts is LINE ('' = key omitted):
# a case whose exp_alerts the rule tool would read as [] but nobody STATED (omitted, bare, null, ~). Fails when no such anchor exists.
add_case() { local f=$1 line=$2 out="" l ind name="" done_=0 re='^([[:space:]]*)exp_alerts:[[:space:]]*\[\][[:space:]]*$' are='^[[:space:]]*alertname:[[:space:]]*([A-Za-z0-9_]+)'
  while IFS= read -r l || [[ -n $l ]]; do
    out+="$l"$'\n'; [[ $l =~ $are ]] && name="${BASH_REMATCH[1]}"
    if ((done_ == 0)) && [[ $l =~ $re ]]; then ind="${BASH_REMATCH[1]}"; done_=1
      out+="${ind%??}- eval_time: 1m"$'\n'"${ind}alertname: $name"$'\n'; [[ -z $line ]] || out+="${ind}${line}"$'\n'; fi
  done <"$f"
  [[ $done_ == 1 && -n $name ]] || { echo "add_case: no quiet case in $f" >&2; return 1; }
  printf '%s' "$out" >"$f"; }
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the number of cases the full run counts as ok, counted by the SAME mut/bmut calls that drive it, with the
# same --manifest gate) and exit before any case executes; the repo-side guard compares it with the assembled run. Unset, nothing here changes.
CNT=${SELFTEST_COUNT_ONLY:-}
if [ -z "$CNT" ]; then
out=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$out"; then : > "$T/r.control.ok"; echo "PASS control: real module is green"; else : > "$T/r.control.bad"; echo "FAIL control: $out" | head -n 8; fi
fi
n=0
# apply_one ID RULE CMD: build the mutated copy (parallel, 4 at a time). The checks of ALL copies then run in two `--batch` processes (one python start-up
# per half instead of one per mutation), with `--only RULE` for each; the unmutated control and the agreement case run the FULL check on their own.
apply_one() {
  local id=$1 rule=$2 cmd=$3
  fresh "$id"; printf '%s' "$cmd" > "$T/cmd.$id"
  if ! (cd "$T/m$id" && eval "$cmd") 2>"$T/err$id"; then echo "FAIL $rule: mutation did not apply: $(head -c 150 "$T/err$id")"; : > "$T/r.$id.bad"; return; fi
  if diff -rq "$MOD" "$T/m$id" >/dev/null 2>&1; then echo "FAIL $rule: mutation left the tree identical"; : > "$T/r.$id.bad"; return; fi
  printf '%s' "$rule" > "$T/job.$id"
}
# every mutation runs the check with `--only RULE` (skips the other rules' subprocess proofs and scans); the unmutated control and the agreement
# case below run the FULL check
mut() { n=$((n+1)); [ -z "$CNT" ] || return 0; apply_one "$n" "$1" "$2" & while [ "$(jobs -rp | wc -l)" -ge 4 ]; do sleep 0.2; done; }   # no `wait -n`: bash 3.2 has none
mutm() { [ "${#MF[@]}" -gt 0 ] || return 0; mut "$@"; }   # manifest mutants: only where module.json exists
# keep 'shell edit': a LEGITIMATE edit; the FULL check must stay green (serial; counted like a mutation: one r.<id>.ok / .bad file)
keep() { n=$((n+1)); [ -z "$CNT" ] || return 0; local id=$n o; fresh "$id"
  if ! (cd "$T/m$id" && eval "$1") 2>"$T/err$id"; then echo "FAIL keep: edit did not apply: $(head -c 150 "$T/err$id")"; : > "$T/r.$id.bad"; return; fi
  o=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/m$id" 2>&1)
  if grep -q '^FAIL 0$' <<<"$o"; then : > "$T/r.$id.ok"; echo "GREEN ok-edit"; else : > "$T/r.$id.bad"; echo "FAIL keep: a legitimate edit went red: $(head -n 2 <<<"$o" | head -c 200)"; fi
}
C=mysql/compose.yml; O=mysql/compose.observability.yml; CNF=mysql/conf/10-hardening.cnf; RL=mysql/bootstrap/10-roles.sql
mutm MODULE-JSON  'sub module.json "\"language\": \"mysql\"" "\"language\": \"sql\""'
mutm MODULE-JSON  'sub module.json "\"mysql/**\": \"root\"," ""'
mut IMAGE-PIN    'sub mysql/image.lock "mariadb.tag = 12.3.3" "mariadb.tag = latest"'
mut IMAGE-PIN    'sub mysql/image.lock "mariadb.digest = sha256:4aaf" "mariadb.digest = sha256:zz"'
mut IMAGE-PIN    'sub $C "mariadb:12.3.3@" "mariadb:12.3.2@" all'
mut IMAGE-PIN    'sub $O "mysqld-exporter:v0.21.0@" "mysqld-exporter:latest@"'
mut IMAGE-PIN    'sub $C "  backup:" "  backup2:" && sub $C "image: mariadb:12.3.3@$DG
    entrypoint: [\"bash\", \"/bootstrap/backup.sh\"]" "image: mariadb:12.3.3@sha256:0000000000000000000000000000000000000000000000000000000000000000
    entrypoint: [\"bash\", \"/bootstrap/backup.sh\"]"'
mut STALE        'sub mysql/image.lock "verified_utc = 2026-12-07" "verified_utc = 2020-01-01"'
mut SECRETS      'sub $C "[\"CMD\", \"sh\", \"/bootstrap/healthcheck.sh\"]" "[\"CMD-SHELL\", \"MYSQL_PWD=hunter22x mariadb -uroot -e x\"]"'
mut SECRETS      'sub $C "[\"CMD\", \"sh\", \"/bootstrap/healthcheck.sh\"]" "[\"CMD-SHELL\", \"mariadb -uroot -phunter22x -e x\"]"'
mut SECRETS      'sub $C "[\"CMD\", \"sh\", \"/bootstrap/healthcheck.sh\"]" "[\"CMD-SHELL\", \"mariadb -uroot --password=hunter22x -e x\"]"'
mut SECRETS      'sub $C "MARIADB_ROOT_PASSWORD_FILE: /run/secrets/mysql_root_password" "MARIADB_ROOT_PASSWORD: hunter22x"'
mut SECRETS      'sub $C "      HOME: /tmp
      MIGRATIONS_DIR" "      HOME: /tmp
      DB_PASSWORD: \${DB_PASSWORD}
      MIGRATIONS_DIR"'
mut SECRETS      'sub $C "entrypoint: [\"bash\", \"/bootstrap/init.sh\"]" "entrypoint: [\"bash\", \"-c\", \"mariadb -pabc12345 -e x\"]"'
mut SECRETS      'printf "%s\n" "-----BEGIN ""PRIVATE KEY-----" > mysql/conf/leak.pem'
mut SECRETS      'sub mysql/secrets/mysql_app_rw_password.example "change-me-app-rw" "Zx81qkd02pLm"'
mut SECRETS      'sub mysql/bootstrap/tls-init.sh "chmod 0400 ./*" "chmod 0444 ./*"'
mut SECRETS      'sub mysql/bootstrap/tls-init.sh "umask 077" "umask 022"'
mut SECRETS      'appendf $CNF "password = abc12345"'
mut SECRETS      'appendf mysql/bootstrap/sql.sh "MYSQL_PWD=\$(cat /run/secrets/mysql_root_password) true"'
mut SECRETS      'appendf scripts/mysql-live.sh "docker exec -e MYSQL_PWD=\$x c mariadb -uroot"'
mut SECRETS      'appendf scripts/mysql-live.sh "docker exec -e DB_PASSWORD=\$x c true"'
mut SECRETS      'appendf mysql/bootstrap/sql.sh "mariadb -uroot -phunter22x -e x"'
mut SECRETS      'appendf mysql/bootstrap/sql.sh "mariadb-dump -uroot --password=hunter22x app"'
mut SECRETS      'appendf mysql/README.md "run: docker exec -e MYSQL_PWD=x c mariadb"'
mut SECRETS      'sub mysql/README.md "tls-init.sh secrets  " "tls-init.sh secrets; chmod 0644 secrets/*  "'
mut TLS          'sub $CNF "require_secure_transport = ON" "require_secure_transport = OFF"'
mut TLS          'sub $CNF "tls_version = TLSv1.2,TLSv1.3" "tls_version = TLSv1.1,TLSv1.2"'
mut TLS          'sub $RL "$RS" "${RS% REQUIRE SSL;};"'
mut TLS          'sub $RL "ALTER USER '"'"'app_rw'"'"'@'"'"'%'"'"' REQUIRE SSL WITH MAX_STATEMENT_TIME 30;" ""'
mut TLS          'sub $CNF "ssl_key = /run/secrets/mysql_server_key" ""'
mut CONF         'appendf $CNF "require_secure_transport = OFF"'
mut ROLE         'appendf $RL "$G1"'
mut ROLE         'appendf $RL "$G2"'
mut ROLE         'appendf $RL "$G3"'
mut ROLE         'appendf $RL "$G4"'
mut ROLE         'appendf $RL "$G5"'
mut ROLE         'appendf $RL "$G6"'
mut ROLE         'appendf $RL "$G7"'
mut ROLE         'appendf $RL "$G8"'
mut ROLE         'appendf $RL "$G9"'
mut ROLE         'appendf $RL "$G10"'
mut ROLE         'printf "%s\n" "$G2" > mysql/migrations/0006_grant.sql'
mut ROLE         'printf "%s\n" "SET GLOBAL require_secure_transport = OFF;" > mysql/migrations/0006_set.sql'
mut ROLE         'sub $RL "GRANT RELOAD, PROCESS, LOCK TABLES, BINLOG MONITOR ON *.*" "GRANT RELOAD, PROCESS, LOCK TABLES, BINLOG MONITOR, SUPER ON *.*"'
mut ROLE         'sub $RL "GRANT SELECT ON \`app\`.* TO '"'"'app_ro'"'"'" "GRANT SELECT, INSERT ON \`app\`.* TO '"'"'app_ro'"'"'"'
mut ROLE         'sub $RL "DROP USER IF EXISTS '"'"'root'"'"'@'"'"'%'"'"';" ""'
mut SECRETS      'sub $C "MARIADB_ROOT_PASSWORD_FILE:" "MARIADB_ROOT_HOST: \"%\"
      MARIADB_ROOT_PASSWORD_FILE:"'
mut ROLE         'sub $RL "CREATE USER IF NOT EXISTS '"'"'monitor'"'"'" "CREATE USER IF NOT EXISTS '"'"'monitorx'"'"'"'
mut ROLE         'sub $RL "REVOKE ALL PRIVILEGES, GRANT OPTION FROM '"'"'app_rw'"'"'@'"'"'%'"'"';" ""'
mut CONF         'sub $CNF "sql_mode = STRICT_ALL_TABLES," "sql_mode = "'
mut CONF         'sub $CNF "local_infile = 0" "local_infile = 1"'
mut CONF         'sub $CNF "skip_name_resolve = ON" ""'
mut CONF         'sub $CNF "log_queries_not_using_indexes = ON" "log_queries_not_using_indexes = OFF"'
mut CONF         'sub $CNF "character_set_server = utf8mb4" "character_set_server = latin1"'
mut CONF         'sub $CNF "sync_binlog = 1" "sync_binlog = 0"'
mut CONF         'sub $CNF "long_query_time = 0.5" "long_query_time = 30"'
mut CONF         'sub $CNF "secure_file_priv = /var/lib/mysql-files" ""'
mut CONF         'sub $CNF "[mysqld]" "[client]"'
mut CONF         'appendf $CNF "sync_binlog = 0"'
mut CONF         'appendf $CNF "!include /etc/mysql/other.cnf"'
mut CONF         'sub $CNF "local_infile = 0" "local-infile = 0
local_infile = 1"'
mut CONF         'sub $C "/var/log/mysql:size=128m," "/var/log/mysql:"'
mut PORTS        'sub $C "127.0.0.1:" "0.0.0.0:" all'
mut PORTS        'sub $C "    ports:
      - \"127.0.0.1:\${MYSQL_PORT:-}:3306\"" "    ports: [\"3306:3306\"]"'
mut PORTS        'sub $C "    ports:
      - \"127.0.0.1:\${MYSQL_PORT:-}:3306\"" "    ports: [3306]"'
mut HARDENING    'sub $C "profiles: [\"backup\"]" "profiles: [\"backup\"]
    network_mode: host"'
mut HARDENING    'sub $C "volumes:
  mysql-data: {}" "$EXTRA"'
mut HARDENING    'sub $C "profiles: [\"backup\"]" "profiles: [\"backup\"]
    privileged: true"'
mut HARDENING    'sub $C "profiles: [\"backup\"]" "profiles: [\"backup\"]
    cap_add: [SYS_ADMIN]"'
mut HARDENING    'sub $C "      - backups:/backup" "      - backups:/backup
      - /var/run/docker.sock:/var/run/docker.sock"'
mut HARDENING    'sub $C "    cap_drop: [ALL]
    security_opt: [\"no-new-privileges:true\"]
    cpus: 1
    mem_limit: 1g
    pids_limit: 200" "    security_opt: [\"no-new-privileges:true\"]
    cpus: 1
    mem_limit: 1g
    pids_limit: 200"'
mut HARDENING    'sub $O "    mem_limit: 256m" ""'
mut HARDENING    'sub $O "    user: \"65534:65534\"" "    user: \"0:0\""'
mut HARDENING    'sub $C "[\"CMD\", \"sh\", \"/bootstrap/healthcheck.sh\"]" "[\"CMD\", \"true\"]"'
mut HARDENING    'sub mysql/bootstrap/healthcheck.sh "--ssl-verify-server-cert" ""'
mut HARDENING    'sub $C "      MARIADB_AUTO_UPGRADE: \"1\"" ""'
mut HARDENING    'sub $C "name: dbmysql" "name: &n dbmysql"'
mut HARDENING    'sub $C "read_only: true" "read_only: false"'
mut SCHEMA       'sub mysql/migrations/0002_orders.sql "total       DECIMAL(14,2)" "total       DOUBLE"'
mut SCHEMA       'sub mysql/migrations/0003_order_items.sql "unit_price DECIMAL(14,2)" "unit_price FLOAT8"'
mut SCHEMA       'sub mysql/migrations/0002_orders.sql "total       DECIMAL(14,2)" "total       BIGINT"'
mut SCHEMA       'sub mysql/migrations/0002_orders.sql "  PRIMARY KEY (id),
  CONSTRAINT fk_orders_customer" "  CONSTRAINT fk_orders_customer"'
mut SCHEMA       'sub mysql/migrations/0001_customers.sql "name       VARCHAR(200)    NOT NULL" "name       VARCHAR(200)"'
mut SCHEMA       'sub mysql/migrations/0002_orders.sql "ENGINE=InnoDB" "engine=myisam"'
mut SCHEMA       'sub mysql/migrations/0003_order_items.sql "COLLATE=utf8mb4_unicode_ci;" ";"'
mut SCHEMA       'sub mysql/migrations/0002_orders.sql "CREATE TABLE IF NOT EXISTS orders" "create table if not exists orders" && sub mysql/migrations/0002_orders.sql "ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;" "DEFAULT CHARSET=latin1;"'
mut MIGRATION    'mv mysql/migrations/0005_idx_orders_status_created.sql mysql/migrations/0006_idx_orders_status_created.sql'
mut MIGRATION    'cp mysql/migrations/0005_idx_orders_status_created.sql mysql/migrations/0005_dup.sql'
mut MIGRATION    'printf -- "-- down\nDROP TABLE orders;\n" >> mysql/migrations/0005_idx_orders_status_created.sql'
mut MIGRATION    'appendf mysql/migrations/0005_idx_orders_status_created.sql "CREATE INDEX IF NOT EXISTS i2 ON orders (currency);"'
mut MIGRATION    'sub mysql/migrations/0001_customers.sql "CREATE TABLE IF NOT EXISTS customers" "CREATE TABLE customers"'
mut MIGRATION    'printf "%s\n" "DROP DATABASE IF EXISTS app;" > mysql/migrations/0006_drop.sql'
mut MIGRATION    'printf "%s\n" "USE app;" > mysql/migrations/0006_use.sql'
mut MIGRATION    'sub mysql/bootstrap/ledger.sql "checksum   CHAR(64)     NOT NULL," ""'
mut MIGRATION    'sub mysql/bootstrap/ledger.sql "state      ENUM('"'"'started'"'"', '"'"'applied'"'"') NOT NULL," ""'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "checksum: " "ignored: "'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "out of order: " "late: "'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "DIRTY: " "NOTE: "'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "GET_LOCK" "GET_LOK" all'
mut EXPLAIN      'rm mysql/gates/expect/order_lines.json'
mut EXPLAIN      'sub mysql/gates/expect/open_orders_queue.json "idx_orders_status_created" "idx_orders_nothing"'
mut EXPLAIN      'sub mysql/migrations/0004_idx_orders_customer_created.sql "idx_orders_customer_created ON" "idx_orders_cust ON"'
mut EXPLAIN      'sub mysql/gates/expect/order_lines.json "\"max_rows\": 20" "\"max_rows\": 99999"'
mut EXPLAIN      'sub mysql/gates/plan_check.py "filesort" "sorting"  all'
mut EXPLAIN      'sub mysql/gates/plan_check.py "for t in ts:" "for t in list(ts)[:1]:"'
mut EXPLAIN      'printf "SELECT 1;\n" > mysql/queries/new_hot.sql'
mut METRICS      'sub mysql/observability/alerts/mysql.rules.yml "mysql_up == 0" "mysql_not_listed == 0"'
mut METRICS      'printf "mysql_global_status_bytes_sent  # nobody uses me\n" >> mysql/observability/required-metrics.txt'
mut METRICS      'sub $O "      - --collect.global_status
" ""'
mut METRICS      'sub $O "      - --collect.binlog_size
" ""'
mut ALERT-TEST   'sub mysql/observability/alerts/mysql.rules.test.yml "alertname: MysqlSlowQueries" "alertname: MysqlSlowQueriesX" all'
mut ALERT-TEST   'sub mysql/observability/alerts/mysql.rules.yml "          summary: \"MariaDB restarted in the last 5 minutes\"" ""'
mut ALERT-TEST   'sub mysql/observability/alerts/mysql.rules.test.yml "alertname: MysqlBinlogSizeHigh" "alertname: MysqlBinlogSizeHighX" all'
mut RUNBOOK      'sub mysql/observability/RUNBOOK.md "## MysqlRowLockWaits" "## Locks"'
mut RUNBOOK      'sub mysql/observability/RUNBOOK.md "## MysqlBackupStale" "## Backups"'
mut ALERT-TEST   'sub mysql/observability/alerts/mysql.rules.test.yml "alertname: MysqlBackupStale" "alertname: MysqlBackupStaleX" all'
# an exp_alerts nobody STATED (omitted, bare, null, ~) is one finding per alert; [ ] and a trailing comment are still a quiet case
mut ALERT-TEST   'add_case mysql/observability/alerts/mysql.rules.test.yml ""'
mut ALERT-TEST   'add_case mysql/observability/alerts/mysql.rules.test.yml "exp_alerts:"'
mut ALERT-TEST   'add_case mysql/observability/alerts/mysql.rules.test.yml "exp_alerts: null"'
mut ALERT-TEST   'add_case mysql/observability/alerts/mysql.rules.test.yml "exp_alerts: ~"'
keep 'sub mysql/observability/alerts/mysql.rules.test.yml "exp_alerts: []" "exp_alerts: [ ]" all'
keep 'sub mysql/observability/alerts/mysql.rules.test.yml "exp_alerts: []" "exp_alerts: []  # quiet" all'
mut ALERT-TEST   'sub mysql/observability/alerts/mysql.rules.test.yml "alertname: MysqlBackupMetricAbsent" "alertname: MysqlBackupMetricAbsentX" all'
mut METRICS      'sub mysql/observability/alerts/mysql.rules.yml "mysql_backup_last_success_timestamp_seconds" "mysql_up" all'
mut METRICS      'sub mysql/bootstrap/backup.sh "mysql_backup_last_success_timestamp_seconds" "mysql_backup_done" all'
mut METRICS      'sub mysql/bootstrap/backup.sh "printf '"'"'mysql_backup_last_success_timestamp_seconds %s\\n'"'"' \"\$(date +%s)\" > \"\$prom.tmp\"" "# printf mysql_backup_last_success_timestamp_seconds"; sub mysql/bootstrap/backup.sh "mv \"\$prom.tmp\" \"\$prom\"" "# mv"'
mut METRICS      'sub mysql/bootstrap/backup.sh "mv \"\$prom.tmp\" \"\$prom\"" ":"'
mut METRICS      'stamp_first mysql/bootstrap/backup.sh'
# decoys before the real prepare (reviewer hole): a quoted --prepare, a fake stamp write and mv near the top, the REAL stamp write deleted
mut METRICS      'sub mysql/bootstrap/backup.sh "set -euo pipefail" "set -euo pipefail
X='"'"'mariadb-backup --prepare'"'"'
printf '"'"'mysql_backup_last_success_timestamp_seconds %s\\n'"'"' 1 > /x.tmp
mv /x.tmp /x.prom" && sub mysql/bootstrap/backup.sh "printf '"'"'mysql_backup_last_success_timestamp_seconds %s\\n'"'"' \"\$(date +%s)\" > \"\$prom.tmp\"" ":"'
# the stamp write inside a dead `if false` block (the live mv stays), and an mv of an unrelated .tmp file
mut METRICS      'sub mysql/bootstrap/backup.sh "printf '"'"'mysql_backup_last_success_timestamp_seconds %s\\n'"'"' \"\$(date +%s)\" > \"\$prom.tmp\"" "if false; then
printf '"'"'mysql_backup_last_success_timestamp_seconds %s\\n'"'"' \"\$(date +%s)\" > \"\$prom.tmp\"
fi"'
mut METRICS      'sub mysql/bootstrap/backup.sh "mv \"\$prom.tmp\" \"\$prom\"" "mv /x/other.tmp /x/y.prom"'
# structural decoys (dead code that only LOOKS like the required statement): the stamp write in `while false`, in the else of `if true`, in a printed heredoc; the mv likewise
mut METRICS      'dead_as mysql/bootstrap/backup.sh "$BPW" whilefalse'
mut METRICS      'dead_as mysql/bootstrap/backup.sh "$BPW" elsedead'
mut METRICS      'dead_as mysql/bootstrap/backup.sh "$BPW" heredoc'
mut METRICS      'dead_as mysql/bootstrap/backup.sh "mv \"\$prom.tmp\" \"\$prom\"" whilefalse'
# order decoy: the REAL stamp write and mv are removed, a live copy of both sits BEFORE the --prepare line (an earlier occurrence must not satisfy the order)
mut METRICS      'sub mysql/bootstrap/backup.sh "$BPW" ":" && sub mysql/bootstrap/backup.sh "mv \"\$prom.tmp\" \"\$prom\"" ":" && sub mysql/bootstrap/backup.sh "mariadb-backup --defaults-extra-file=\"\$cnf\" --prepare" "$BPW
mv \"\$prom.tmp\" \"\$prom\"
mariadb-backup --defaults-extra-file=\"\$cnf\" --prepare"'
# other required statements of a script (what RUNS): migrate.sh option file, tls-init exporter option file
mut TLS          'dead_as mysql/bootstrap/migrate.sh "mk_cnf \"\$CNF_M\" app_migrator /run/secrets/mysql_migrator_password tcp" iffalse'
mut TLS          'dead_as mysql/bootstrap/tls-init.sh "mk_cnf exporter_cnf monitor mysql_monitor_password exporter" whilefalse'
mut TLS          'dead_as mysql/bootstrap/tls-init.sh "mk_cnf exporter_cnf monitor mysql_monitor_password exporter" heredoc'
mut TLS          'dead_as mysql/bootstrap/tls-init.sh "mk_cnf exporter_cnf monitor mysql_monitor_password exporter" elsedead'
mut TLS          'sub mysql/bootstrap/tls-init.sh "mk_cnf exporter_cnf monitor mysql_monitor_password exporter" "if false; then mk_cnf exporter_cnf monitor mysql_monitor_password exporter; else :; fi"'
mut METRICS      'sub mysql/observability/alerts/mysql.rules.yml "time() - mysql_backup_last_success_timestamp_seconds > 90000" "time() - mysql_backup_other_seconds > 90000"'
mut ROLE         'sub $RL "ALTER USER '"'"'app_rw'"'"'@'"'"'%'"'"' REQUIRE SSL WITH MAX_STATEMENT_TIME 30;" "ALTER USER '"'"'app_rw'"'"'@'"'"'%'"'"' REQUIRE SSL;"'
mut ROLE         'sub $RL "ALTER USER '"'"'app_ro'"'"'@'"'"'%'"'"' REQUIRE SSL WITH MAX_STATEMENT_TIME 60;" "ALTER USER '"'"'app_ro'"'"'@'"'"'%'"'"' REQUIRE SSL WITH MAX_STATEMENT_TIME 0;"'
mut ROLE         'sub $RL "REQUIRE SSL WITH MAX_STATEMENT_TIME 3600;" "REQUIRE SSL WITH MAX_STATEMENT_TIME 20;"'
mut ROLE         'sub $RL "MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 10;" "MAX_USER_CONNECTIONS 3;"'
mut ROLE         'sub $RL "ALTER USER '"'"'app_ledger'"'"'@'"'"'%'"'"' REQUIRE SSL;" "ALTER USER '"'"'app_ledger'"'"'@'"'"'%'"'"' REQUIRE SSL WITH MAX_STATEMENT_TIME 10;"'
mut RUNBOOK      'sub mysql/README.md "mariadb-backup" "other-tool" all'
mut RUNBOOK      'sub mysql/README.md "Restore drill" "Restore exercise" all'
mut RUNBOOK      'sub mysql/README.md "MARIADB_AUTO_UPGRADE" "AUTO_UP" all'
mut CLIENT       'sub mysql/CLIENT.md "tls=mysql-ca" "tls=skip-verify"'
mut CLIENT       'sub mysql/CLIENT.md "&readTimeout=5s" ""'
mut CLIENT       'sub mysql/CLIENT.md "1213" "deadlock"  all'
mut CLIENT       'sub mysql/CLIENT.md "1020" "record-changed" all'
# ---- round 3: allowlists that fail closed (each of these passed the previous check) ----
LIBA='port=3306\nssl-ca=/run/secrets/mysql_ca\nssl-verify-server-cert\n'
LIBB='port=3306\nssl-ca=/run/secrets/mysql_ca\n'
ST=mysql/conf/settings.table
mut CONF         'appendf $CNF "loose-require_secure_transport = OFF"'
mut CONF         'appendf $CNF "skip-require-secure-transport"'
mut CONF         'printf "[client-server]\nrequire_secure_transport=OFF\n" >> $CNF'
mut CONF         'appendf $CNF "require_secure_transpor = OFF"'
mut CONF         'appendf $CNF "enable-local-infile"'
mut CONF         'appendf $CNF "loose_local_infile = 1"'
mut CONF         'printf "[galera]\nlocal_infile=1\n" >> $CNF'
mut CONF         'printf "[mariadbd]\nlocal_infile=1\n" >> $CNF'
mut CONF         'appendf $CNF "maximum_max_connections = 5000"'
mut CONF         'sub $ST "local_infile|1|0|" "local_infile|0|0|"'
mut CONF         'sub $ST "local_infile|1|0|=|eq:0" "local_infile|1|0\|1|=|eq:0"'
mut TLS          'sub $ST "require_secure_transport|1|ON|" "require_secure_transport|1|ON\|OFF|"'
mut TLS          'sub $ST "require_secure_transport|1|ON|" "require_secure_transport|0|ON|"'
mut CONF         'printf "# empty\n" > mysql/conf/settings.table'
mut HARDENING    'sub $C "name: dbmysql" "name: dbmysql
include: [other.yml]"'
mut HARDENING    'sub $C "    profiles: [\"backup\"]" "    profiles: [\"backup\"]
    extends: { file: x.yml, service: y }"'
mut HARDENING    'sub $C "    profiles: [\"backup\"]" "    profiles: [\"backup\"]
    env_file: [./x.env]"'
mut HARDENING    'sub $C "      - backups:/backup" "      - { type: bind, source: /, target: /host }"'
mut HARDENING    'sub $C "      - backups:/backup" "      - type: bind
        source: /
        target: /host"'
mut HARDENING    'sub $C "      - backups:/backup" "      - /:/host:ro"'
mut HARDENING    'sub $C "      - backups:/backup" "      - ./../..:/host:ro"'
mut HARDENING    'sub $C "security_opt: [\"no-new-privileges:true\"]" "security_opt: [\"no-new-privileges:true\", \"seccomp:unconfined\"]"'
mut HARDENING    'sub $C "    profiles: [\"backup\"]" "    profiles: [\"backup\"]
    network_mode: container:other"'
mut SECRETS      'sub $C "MARIADB_AUTO_UPGRADE: \"1\"" "MARIADB_AUTO_UPGRADE: \"1\"
      MARIADB_PASS: hunter2hunter2"'
mut SECRETS      'sub $C "MARIADB_ROOT_PASSWORD_FILE: /run/secrets/mysql_root_password" "MARIADB_ROOT_PASSWORD_FILE: /etc/passwd"'
mut TLS          'sub mysql/bootstrap/lib.sh "$LIBA" "$LIBB"'
mut TLS          'sub mysql/bootstrap/lib.sh "socket|tcp|exporter) ;;" "socket|tcp|exporter|insecure) ;;"'
mut TLS          'sub mysql/bootstrap/lib.sh "umask 077" "umask 022"'
mut TLS          'sub mysql/bootstrap/migrate.sh "app_migrator /run/secrets/mysql_migrator_password tcp" "app_migrator /run/secrets/mysql_migrator_password socket"'
mut TLS          'appendf mysql/bootstrap/sql.sh "mariadb -e \"select 1\""'
mut ROLE         'appendf mysql/bootstrap/sql.sh "mariadb --defaults-extra-file=x -e \"grant all on *.* to app_rw\""'
mut ROLE         'appendf mysql/bootstrap/init.sh "mariadb --defaults-extra-file=x <<<\"Create  User x\""'
mut ROLE         'sub $RL "GRANT SELECT, INSERT, UPDATE ON \`app_meta\`.\`schema_migrations\`" "GRANT SELECT, INSERT, UPDATE, DELETE ON \`app_meta\`.\`schema_migrations\`"'
mut MIGRATION    'printf "%s\n" "INSERT INTO schema_migrations (version,name,checksum,state) VALUES (9,\"x\",\"y\",\"applied\");" > mysql/migrations/0006_forge.sql'
mut MIGRATION    'printf "%s\n" "DROP TABLE IF EXISTS app_meta.schema_migrations;" > mysql/migrations/0006_dropledger.sql'
mut MIGRATION    'printf "%s\n" "CREATE DEFINER=root@localhost TRIGGER t BEFORE INSERT ON orders FOR EACH ROW SET NEW.total = 0;" > mysql/migrations/0006_trigger.sql'
mut MIGRATION    'printf "%s\n" "CREATE PROCEDURE p() SELECT 1;" > mysql/migrations/0006_proc.sql'
mut MIGRATION    'printf "%s\n" "CREATE SQL SECURITY DEFINER VIEW v AS SELECT 1;" > mysql/migrations/0006_view.sql'
mut MIGRATION    'printf "%s\n" "CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO SELECT 1;" > mysql/migrations/0006_event.sql'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "another migration is running" "busy" all'
mutm MODULE-JSON  'rm module.json'
mut REPO-YAML    'printf "units:\n  - { id: \"x\", kind: \"database\", language: \"mysql\", path: \"mysql\" }\n" > repo.yaml'
mut REPO-YAML    'printf "units: []\n" > repo.yaml && rm scripts/repo_units.py'
mut REPO-YAML    'printf "units:\n  - id: other\n    kind: database\n    language: mysql\n    path: mysql\n    meta:\n      id: mysql\n" > repo.yaml'
# ---- round 4: the files compose and the server read besides the ones the check parses ----
mut TREE         'printf "services:\n  mysql:\n    privileged: true\n" > mysql/compose.override.yml'
mutm TREE        'printf "x\n" > scripts/tests/mysql-ddl-lint-fixtures/bad/stray.sh'
mutm PLACEMENT-PREFIX 'mkdir -p scripts/tests/ddl-lint-fixtures/bad && printf "SELECT 1;\n" > scripts/tests/ddl-lint-fixtures/bad/x.sql'
mutm TREE        'mkdir -p scripts/tests/mysql-ddl-lint-fixtures/other && printf "SELECT 1;\n" > scripts/tests/mysql-ddl-lint-fixtures/other/x.sql'
mut MIGRATION-LINT 'printf "DROP TABLE IF EXISTS orders;\n" > mysql/migrations/0006_drop.sql'
mut MIGRATION-LINT 'sub mysql/migrations/0004_idx_orders_customer_created.sql " ALGORITHM=INPLACE LOCK=NONE;" ";"'
mut MIGRATION-LINT 'rm scripts/mysql_migration_lint.py'
mut TREE         'cp mysql/compose.yml mysql/compose.yaml'
mut TREE         'printf "COMPOSE_FILE=compose.yml:evil.yml\n" > mysql/.env'
mut TREE         'printf "COMPOSE_FILE=compose.yml\n" > mysql/.env.local'
mut TREE         'printf "[mysqld]\nlocal_infile=1\n" > mysql/gates/x.cnf'
mut TREE         'printf "[mysqld]\nlocal_infile=1\n" > mysql/conf/zz.cnf'
mut TREE         'printf "x" > mysql/evil.yml'
mut TREE         'ln -s /etc/passwd mysql/queries/x.sql'
mut TREE         'mkdir -p mysql/secrets && printf "x" > mysql/secrets/mysql_root_password && chmod 0644 mysql/secrets/mysql_root_password'
mut TREE         'mkdir -p mysql/backups && printf "services: {}\n" > mysql/backups/compose.yml'
mut COMPOSE      'appendf mysql/bootstrap/sql.sh "docker compose up -d"'
mut COMPOSE      'appendf mysql/Makefile "	docker compose up -d"'
mut COMPOSE      'sub mysql/bootstrap/lib.sh "--env-file /dev/null " ""'
mut COMPOSE      'sub mysql/bootstrap/lib.sh "COMPOSE_*) un+=(-u \"\$v\")" "COMPOSE_*) :"'
mut COMPOSE      'sub mysql/bootstrap/lib.sh "fl=(-f \"\$d/compose.yml\")" "fl=()"'
mut HARDENING    'sub $C "      - ./bootstrap:/bootstrap:ro
    secrets: [mysql_ca" "      - ./bootstrap:/bootstrap:ro
      - ./gates/x.cnf:/tmp/.my.cnf:ro
    secrets: [mysql_ca"'
mut HARDENING    'sub $C "      - ./bootstrap:/bootstrap:ro
    secrets: [mysql_ca" "      - ./bootstrap:/bootstrap:ro
      - ./bootstrap:/docker-entrypoint-initdb.d:ro
    secrets: [mysql_ca"'
mut HARDENING    'sub $C "      - ./conf/10-hardening.cnf:/etc/mysql/conf.d/10-hardening.cnf:ro" "      - ./conf:/etc/mysql/conf.d:ro"'
mut HARDENING    'sub $C "      - mysql-run:/run/mysqld" "      - mysql-run:/tmp"'
mut HARDENING    'sub $C "      - ./migrations:/migrations:ro" "      - ./migrations:/migrations:ro
      - ./bootstrap:/etc/my.cnf.d:ro"'
mut HARDENING    'sub $C "tmpfs: [\"/tmp\"]" "tmpfs: [\"/tmp\", \"/etc/mysql/conf.d\"]"'
mut HARDENING    'sub $C "user: \"999:999\"" "user: \"999:0\""'
mut CONF         'sub $ST "innodb_flush_log_at_trx_commit|1|1|" "innodb_flush_log_at_trx_commit|1|.*|"'
mut CONF         'sub $ST "binlog_format|1|ROW|" "binlog_format|1|.*|"'
mut CONF         'sub $ST "sync_binlog|1|1|=|eq:1" "sync_binlog|1|1|=|-"'
mut CONF         'sub $ST "general_log|1|OFF|=|eq:0" "general_log|0|OFF|=|eq:0"'
mut CONF         'appendf $CNF "symbolic_links = 1"'
mut CONF         'sub $CNF "skip_symbolic_links" "# skip_symbolic_links"'
mut CONF         'sub $CNF "general_log = OFF" "general_log = ON"'
mut CONF         'sub $CNF "log_bin_trust_function_creators = OFF" "log_bin_trust_function_creators = ON"'
mut CONF         'sub $CNF "NO_ENGINE_SUBSTITUTION" "NO_ENGINE_SUBSTITUTION,ALLOW_INVALID_DATES"'
mut CONF         'sub $CNF "NO_ENGINE_SUBSTITUTION" "NO_ENGINE_SUBSTITUTION,IGNORE_BAD_TABLE_OPTIONS"'
mut CONF         'sub $CNF "long_query_time = 0.5" "long_query_time = 0.000001"'
mut SCHEMA       'printf "%s\n" "ALTER TABLE IF EXISTS orders ENGINE=MyISAM;" > mysql/migrations/0006_myisam.sql'
mut SCHEMA       'printf "%s\n" "ALTER TABLE IF EXISTS orders CONVERT TO CHARACTER SET latin1;" > mysql/migrations/0006_latin1.sql'
mut SCHEMA       'printf "%s\n" "CREATE TABLE IF NOT EXISTS t2 AS SELECT * FROM orders;" > mysql/migrations/0006_ctas.sql'
mut SCHEMA       'printf "%s\n" "CREATE TABLE IF NOT EXISTS t2 LIKE orders;" > mysql/migrations/0006_like.sql'
mut MIGRATION    'printf "%s\n" "INSERT INTO customers (email, name) SELECT LOAD_FILE('"'"'/etc/passwd'"'"'), '"'"'x'"'"';" > mysql/migrations/0006_loadfile.sql'
mut MIGRATION    'printf "%s\n" "INSERT INTO customers (email, name) SELECT email, name FROM customers INTO OUTFILE '"'"'/tmp/x'"'"';" > mysql/migrations/0006_outfile.sql'
mut MIGRATION    'printf "%s\n" "LOAD DATA INFILE '"'"'/x'"'"' INTO TABLE customers;" > mysql/migrations/0006_loaddata.sql'
mut MIGRATION    'sub mysql/bootstrap/migrate.sh "IS_USED_LOCK" "IS_FREE_LOCK" all'
# assembled case: no module.json and NO --manifest must be green; a good repo.yaml too
if [ -n "$CNT" ]; then n=$((n+1)); else
a=$(cp -R "$MOD" "$T/asm" && rm -f "$T/asm/module.json" && bash "$CHECK_ASM" --root "$T/asm" 2>&1 | tail -1)
printf 'units:\n  - { id: "mysql", kind: "database", language: "mysql", path: "mysql" }\n' > "$T/asm/repo.yaml"
b=$(bash "$CHECK_ASM" --root "$T/asm" 2>&1 | tail -1)
if [ "$a" = "FAIL 0" ] && [ "$b" = "FAIL 0" ]; then n=$((n+1)); : > "$T/r.asm.ok"; echo "PASS assembled tree (no module.json, no --manifest, good repo.yaml) is green"; else n=$((n+1)); : > "$T/r.asm.bad"; echo "FAIL assembled tree: [$a] [$b]"; fi
fi
# ---- round 5: compose spellings in every shipped script, backups/, collations, wildcards ----
mut COMPOSE      'appendf scripts/mysql-live.sh "docker-compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "docker  compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "command docker compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "env X=1 docker compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "\"docker\" compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "\$D compose up"'
mut COMPOSE      'appendf scripts/mysql-live.sh "\${DOCKER} compose up"'
mut COMPOSE      'appendf scripts/tests/mysql-live-mutants.sh "docker compose ps"'
mut COMPOSE      'appendf mysql/bootstrap/init.sh "x=\$(docker compose ps)"'
mut COMPOSE      'appendf mysql/Makefile "	\$(D) compose up"'
mut COMPOSE      'appendf mysql/Makefile "	@docker-compose up"'
mut TREE         'mkdir -p mysql/backups/full && printf x > mysql/backups/full/backup-my.cnf'
mut TREE         'printf x > mysql/backups/env'
mut CONF         'sub $CNF "character_set_collations = utf8mb4=utf8mb4_unicode_ci" "character_set_collations = utf8mb4=utf8mb4_unicode_ci,utf8mb4=utf8mb4_general_ci"'
mut CONF         'sub $ST "character_set_collations|1|utf8mb4=utf8mb4_unicode_ci|" "character_set_collations|1|.*utf8mb4=utf8mb4_unicode_ci.*|"'
mut CONF         'sub $ST "binlog_format|1|ROW|" "binlog_format|1|R.*|"'

# ---- round 6: scripts the module ships but the scan skipped ----
mutm COMPOSE     'printf "#!/usr/bin/env bash\ndocker compose up\n" > scripts/helper.sh'
mutm COMPOSE     'mkdir -p scripts/tests && printf "#!/usr/bin/env bash\n\$D compose up\n" > scripts/tests/run-all.sh'
mutm TREE        'printf "#!/usr/bin/env bash\ntrue\n" > scripts/helper.sh'
mutm TREE        'printf "x\n" > scripts/notes.txt'

# static: every call of "$CHECK" in this selftest passes the manifest flag array (empty when module.json is absent); the assembled case uses $CHECK_ASM
calls=$(grep 'bash "[$]CHECK"' "$0"); nomf=$(grep -v -e 'MF\[@\]' -e '--batch' <<<"$calls")
if [ "$(grep -c 'bash "[$]CHECK"' "$0")" -ge 2 ] && [ -z "$nomf" ] && grep -q '^if \[ -f "[$]MOD/module.json" \]; then MF=(--manifest)' "$0"; then n=$((n+1)); : > "$T/r.static.ok"; echo "PASS selftest passes --manifest (when module.json exists) on its check calls"; else n=$((n+1)); : > "$T/r.static.bad"; echo "FAIL a check call lacks the manifest flag array"; fi
# agreement: --only RULE prints exactly the lines the full check prints for that rule
if [ -n "$CNT" ]; then n=$((n+1)); else
fresh agree; (cd "$T/magree" && appendf mysql/conf/10-hardening.cnf "loose_local_infile = 1" && printf x > mysql/compose.override.yml && appendf mysql/bootstrap/sql.sh "docker compose up")
full=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/magree" 2>&1); agree=1
for r in CONF TREE COMPOSE; do a1=$(grep "^FAIL $r:" <<<"$full"); a2=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/magree" --only "$r" 2>&1 | grep "^FAIL $r:"); { [ -n "$a1" ] && [ "$a1" = "$a2" ]; } || agree=0; done
n=$((n+1)); if [ "$agree" = 1 ]; then : > "$T/r.agree.ok"; echo "PASS --only RULE agrees with the full check (CONF, TREE, COMPOSE)"; else : > "$T/r.agree.bad"; echo "FAIL --only disagrees with the full check"; fi
fi
# repo.yaml unit entry: flow or block style and any key order are accepted; a wrong value is refused whatever the style (same parser as the sibling db checks)
yk=0
yaml_case() { # yaml_case WANT(green|red) LABEL 'repo.yaml text'
  yk=$((yk+1)); n=$((n+1)); [ -z "$CNT" ] || return 0; fresh "y$yk"; printf '%b' "$3" > "$T/my$yk/repo.yaml"
  local yo yrc; yo=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/my$yk" --only REPO-YAML 2>&1); yrc=$?
  if [ "$1" = green ] && [ "$yrc" = 0 ] && ! grep -q '^FAIL REPO-YAML:' <<<"$yo"; then : > "$T/r.y$yk.ok"; echo "PASS repo.yaml $2 accepted"
  elif [ "$1" = red ] && [ "$yrc" != 0 ] && grep -q '^FAIL REPO-YAML:' <<<"$yo"; then : > "$T/r.y$yk.ok"; echo "RED  REPO-YAML $2"
  else : > "$T/r.y$yk.bad"; echo "FAIL repo.yaml $2: want $1, rc=$yrc $(grep -m1 '^FAIL' <<<"$yo")"; fi
}
yaml_case green flow 'units:\n  - { id: "mysql", kind: "database", language: "mysql", path: "mysql" }\n'
yaml_case green block 'units:\n  - id: "mysql"\n    kind: "database"\n    language: "mysql"\n    path: "mysql"\n'
yaml_case green reordered-flow 'units:\n  - { path: "mysql", language: "mysql", kind: "database", id: "mysql" }\n'
yaml_case green reordered-block 'units:\n  - path: mysql\n    id: mysql\n    language: mysql\n    kind: database\n'
yaml_case red block-wrong-language 'units:\n  - id: "mysql"\n    kind: "database"\n    language: "zz"\n    path: "mysql"\n'
yaml_case red flow-wrong-path 'units:\n  - { id: "mysql", kind: "database", language: "mysql", path: "zz" }\n'
yaml_case red no-units 'name: demo\n'
# ---- live_sh unit cases: the reducer driven DIRECTLY (mysql-check.sh --live-sh), table-driven; each case is one ok/failed. `K` markers must survive, `D` markers must be gone. ----
# The last case is a property over the real bootstrap scripts: every non-comment line survives except those in a provably dead block (expected dropped count per file: 0 today).
LVPY=$T/lv.py
cat > "$LVPY" <<'PYE'
import os, subprocess, sys
from collections import Counter
CASES = [  # (name, snippet, must keep, must drop)
 ("while-false", "while false; do\nD1\ndone\nK1", ["K1"], ["D1"]),
 ("else-of-if-true", "if true; then\nK1\nelse\nD1\nfi", ["K1"], ["D1"]),
 ("printed-heredoc", "cat <<'X'\nD1\nX\nK1", ["K1"], ["D1"]),
 ("colon-heredoc", ": <<X\nD1\nX\nK1", ["K1"], ["D1"]),
 ("if-false", "if false; then\nD1\nfi\nK1", ["K1"], ["D1"]),
 ("control-lines-live-text", "if ! mig app < \"$f\"; then\nK1\nfi\nwhile read -r x; do\nK2\ndone < <(led -N K3)\nfor f in K4; do\nK5\ndone\ncase $x in\n a) K6;;\nesac", ["K1", "mig app", "K2", "K3", "K4", "K5", "K6"], []),
 ("heredoc-word-in-quotes", "echo \"use <<END\"\nK1\nK2", ["K1", "K2"], []),
 ("arith-shift", "x=$((1<<3))\nK1\n3\nif false; then\nD1\nfi\nK2", ["K1", "K2"], ["D1"]),
 ("dash-heredoc-tabs", "cat <<-X\n\tD1\n\tX\nK1", ["K1"], ["D1"]),
 ("heredoc-writes-file", "cat > /f <<'X'\nK1\nX\nK2", ["K1", "K2"], []),
 ("heredoc-piped", "cat <<X | mariadb\nK1\nX\nK2", ["K1", "K2"], []),
 ("heredoc-feeds-command", "mariadb <<SQL\nK1\nSQL\nK2", ["K1", "K2"], []),
 ("one-liner-fi-comment", "if true; then K1; fi # c\nif false; then\nD1\nfi\nK2", ["K1", "K2"], ["D1"]),
 ("loop-done-redirect", "while false; do\nD1\ndone < f\nK1", ["K1"], ["D1"]),
 ("fi-comment-pops", "if false; then\nD1\nfi # c\nK1", ["K1"], ["D1"]),
 ("one-line-false-else-live", "if false; then D1; else K1; fi\nK2", ["K1", "K2"], ["D1"]),
 ("one-line-true-else-dead", "if true; then K1; else D1; fi\nK2", ["K1", "K2"], ["D1"]),
 ("one-line-quoted-else-kept", "if true; then mk \"x; else y\" K1; else D1; fi\nK2", ["K1", "K2"], []),
 ("one-line-nested-if-kept", "if true; then if y; then K1; else K3; fi; else D1; fi\nK2", ["K1", "K3", "K2"], []),
 ("one-line-false-dead", "if false; then D1; fi\nK1", ["K1"], ["D1"]),
 ("elif-is-live", "if false; then\nD1\nelif x; then\nK1\nfi", ["K1"], ["D1"]),
 ("nested-dead", "if true; then\nif false; then\nD1\nfi\nK1\nelse\nD2\nfi", ["K1"], ["D1", "D2"]),
]
REAL = {"backup.sh": 0, "healthcheck.sh": 0, "migrate.sh": 0, "tls-init.sh": 0, "lib.sh": 0}   # dropped non-comment lines expected per real bootstrap script
if sys.argv[1] == "count": print(len(CASES) + 1); sys.exit(0)
check, T, bootstrap = sys.argv[2:5]
d = T + "/lv"; os.makedirs(d, exist_ok=True)
files = []
for i, (name, snip, _, _) in enumerate(CASES): p = "%s/%02d.sh" % (d, i); open(p, "w").write(snip + "\n"); files.append(p)
real = sorted(f for f in os.listdir(bootstrap) if f.endswith(".sh")); files += [bootstrap + "/" + f for f in real]
raw = subprocess.run(["bash", check, "--live-sh"] + files, capture_output=True, text=True).stdout
got = {}; cur = None
for ln in raw.split("\n"):
    if ln.startswith("### "): cur = ln[4:]; got[cur] = []
    elif cur is not None: got[cur].append(ln)
def done(i, ok, msg):
    open("%s/r.lv%d.%s" % (T, i, "ok" if ok else "bad"), "w").close(); print(("RED  live_sh " if ok else "FAIL live_sh ") + msg)
for i, (name, snip, keep, drop) in enumerate(CASES):
    out = "\n".join(got.get(files[i], []))
    bad = ["lost " + k for k in keep if k not in out] + ["kept " + k for k in drop if k in out]
    done(i, not bad, name + ("" if not bad else ": " + ", ".join(bad)))
diffs = []
for f in real:
    src = [l for l in open(bootstrap + "/" + f).read().splitlines() if l.strip() and not l.lstrip().startswith("#")]
    kept = [l for l in got.get(bootstrap + "/" + f, []) if l.strip()]
    lost = list((Counter(src) - Counter(kept)).elements())   # multiset: one of several identical `fi`/`done` lines may not vanish
    if len(lost) != REAL.get(f, 0): diffs.append("%s: dropped %d (want %s): %s" % (f, len(lost), REAL.get(f, 0), lost[:3]))
done(len(CASES), not diffs, "real bootstrap scripts keep every live line" + ("" if not diffs else ": " + "; ".join(diffs)))
PYE
LVN=$(python3 -B -I "$LVPY" count); n=$((n + LVN))
if [ -z "$CNT" ]; then python3 -B -I "$LVPY" run "$CHECK" "$T" "$MOD/mysql/bootstrap"; fi
# ---- the migration lint (scripts/mysql_migration_lint.py): one bad and one good fixture per rule, the tokeniser's evasions, mutants of the lint itself ----
LINT="$MOD/scripts/mysql_migration_lint.py"; FXD="$MOD/scripts/tests/mysql-ddl-lint-fixtures"
# lintc NAME EXPECT FILE... : EXPECT is a rule name (the run must exit 1 and print `FAIL <rule> `), `clean` (exit 0, no FAIL), or `exit:N`
lintc() { local name=$1 want=$2; shift 2; n=$((n+1)); [ -z "$CNT" ] || return 0; local o rc
  o=$(python3 -B -I "$LINT" "$@" 2>&1); rc=$?
  case $want in
    clean) [ "$rc" = 0 ] && ! grep -q '^FAIL ' <<<"$o" && { : > "$T/r.$n.ok"; echo "RED  lint: $name"; return; };;
    exit:*) [ "$rc" = "${want#exit:}" ] && { : > "$T/r.$n.ok"; echo "RED  lint: $name"; return; };;
    *) [ "$rc" = 1 ] && grep -q "^FAIL $want " <<<"$o" && { : > "$T/r.$n.ok"; echo "RED  lint: $name"; return; };;
  esac
  : > "$T/r.$n.bad"; echo "FAIL lint: $name (wanted $want, rc $rc): $(head -n 2 <<<"$o" | head -c 240)"; }
# lintx NAME "RULE RULE" FILE : the run must exit 1 and print EXACTLY these rules (sorted, space separated)
lintx() { local name=$1 want=$2 file=$3; n=$((n+1)); [ -z "$CNT" ] || return 0; local o rc got
  o=$(python3 -B -I "$LINT" "$file" 2>&1); rc=$?; got=$(grep -o '^FAIL [A-Z-]*' <<<"$o" | sed 's/^FAIL //' | sort -u | tr '\n' ' '); got=${got% }
  if [ "$rc" = 1 ] && [ "$got" = "$want" ]; then : > "$T/r.$n.ok"; echo "RED  lint: $name"; else : > "$T/r.$n.bad"; echo "FAIL lint: $name (wanted [$want], got [$got], rc $rc)"; fi; }
# lintm NAME 'old' 'new' EXPECT FILE : the lint with ONE edit must now FAIL the expectation that the real lint meets (so the fixture is what notices the edit)
# lm_apply OLD NEW FILE: the lint with ONE edit applied to a copy placed like the real one (mysql_cnf.py beside it); sets LM_O / LM_RC; returns 1 when the edit did not apply
lm_apply() { local d="$T/lintm.$n"; mkdir -p "$d"; cp "$MOD/scripts/mysql_cnf.py" "$d/"; LM_M="$d/mysql_migration_lint.py"
  python3 -B -I - "$LINT" "$LM_M" "$1" "$2" <<'PYM' || return 1
import sys
src = open(sys.argv[1]).read()
if sys.argv[3] not in src: sys.exit(1)
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PYM
  LM_O=$(python3 -B -I "$LM_M" "$3" 2>&1); LM_RC=$?; }
# lm_judge WANT: 0 = the mutant changed the verdict (killed), 1 = it still gives the real verdict (survived), 2 = it crashed (harness failure, not a kill)
lm_judge() { local want=$1
  if grep -q "Traceback" <<<"$LM_O" || { [ "$LM_RC" != 0 ] && [ "$LM_RC" != 1 ]; }; then return 2; fi
  if [ "$want" = clean ]; then [ "$LM_RC" != 0 ] && return 0; return 1; fi
  { [ "$LM_RC" != 1 ] || ! grep -q "^FAIL $want " <<<"$LM_O"; } && return 0; return 1; }
LM_CTL=0
# the CONTROL: the unmutated copy, placed the same way, must give the right verdict on every bad fixture of the pair list and on every good fixture; else the harness is broken and no mutant row is judged
lm_control() { n=$((n+1)); [ -z "$CNT" ] || return 0; local d="$T/lintm.ctl" f bad_=0 pr w o rc; mkdir -p "$d"; cp "$LINT" "$MOD/scripts/mysql_cnf.py" "$d/"
  for pr in $PAIRS; do f="$FXD/bad/${pr%%:*}.sql"; w=${pr#*:}
    o=$(python3 -B -I "$d/mysql_migration_lint.py" "$f" 2>&1); grep -q "^FAIL $w " <<<"$o" || { bad_=1; echo "control: $f lost $w"; }; done
  for f in "$FXD"/good/*.sql; do o=$(python3 -B -I "$d/mysql_migration_lint.py" "$f" 2>&1); rc=$?; [ "$rc" = 0 ] || { bad_=1; echo "control: $f is not clean"; }; done
  if [ "$bad_" = 0 ]; then LM_CTL=1; : > "$T/r.$n.ok"; echo "RED  lint mutants: the unmutated copy gives the right verdict on every fixture (control)"; else : > "$T/r.$n.bad"; echo "FAIL lint mutants: the mutation harness is broken (control)"; fi; }
lintm() { local name=$1 old=$2 new=$3 want=$4 file=$5; n=$((n+1)); [ -z "$CNT" ] || return 0
  [ "$LM_CTL" = 1 ] || { : > "$T/r.$n.bad"; echo "FAIL lint mutant: $name: the control failed, so no row is judged"; return; }
  lm_apply "$old" "$new" "$file" || { : > "$T/r.$n.bad"; echo "FAIL lint mutant: $name: the edit did not apply"; return; }
  lm_judge "$want"; [ $? = 0 ] && echo "MUTATION-RED: lint mutant $name"
  lm_judge "$want"; case $? in 0) : > "$T/r.$n.ok"; echo "RED  lint mutant: $name";; 2) : > "$T/r.$n.bad"; echo "FAIL lint mutant: $name crashed (rc $LM_RC): $(tail -n 1 <<<"$LM_O" | head -c 160)";; *) : > "$T/r.$n.bad"; echo "FAIL lint mutant: $name stayed green";; esac; }
# the self-check row: an edit that applies but changes nothing must be reported as SURVIVED (so the judge can tell a dead mutant from a live one)
lintm_selfcheck() { n=$((n+1)); [ -z "$CNT" ] || return 0
  lm_apply 'MIN_REASON = 10' 'MIN_REASON = 10' "$FXD/bad/suppression_reason_too_short.sql" || { : > "$T/r.$n.bad"; echo "FAIL lint mutants: self-check: the no-op edit did not apply"; return; }
  lm_judge NO-REASON; if [ $? = 1 ]; then : > "$T/r.$n.ok"; echo "RED  lint mutants: a no-op edit is reported as survived (self-check)"; else : > "$T/r.$n.bad"; echo "FAIL lint mutants: self-check: a no-op edit was not reported as survived"; fi; }
# cnfm NAME 'old' 'new' CNF-CONTENT WANT-RC FIXTURE: the shared option-file parser (mysql_cnf.py) with ONE edit, run through the lint on that file: the real verdict is WANT-RC, the mutant must still run
# (no traceback, rc 0/1/2) and end with another rc
cnfm() { local name=$1 old=$2 new=$3 cnf=$4 want=$5 file=$6; n=$((n+1)); [ -z "$CNT" ] || return 0; local d="$T/cnfm.$n" o rc rc0; mkdir -p "$d"; cp "$LINT" "$MOD/scripts/mysql_cnf.py" "$d/"; printf '%b' "$cnf" > "$d/c.cnf"
  python3 -B -I "$LINT" --server-config="$d/c.cnf" "$file" >/dev/null 2>&1; rc0=$?
  if [ "$rc0" != "$want" ]; then : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name: the real lint gives rc $rc0, wanted $want"; return; fi
  if ! python3 -B -I - "$MOD/scripts/mysql_cnf.py" "$d/mysql_cnf.py" "$old" "$new" <<'PYM'
import sys
src = open(sys.argv[1]).read()
if sys.argv[3] not in src: sys.exit(1)
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PYM
  then : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name: the edit did not apply"; return; fi
  o=$(python3 -B -I "$d/mysql_migration_lint.py" --server-config="$d/c.cnf" "$file" 2>&1); rc=$?
  if grep -q "Traceback" <<<"$o" || [ "$rc" -gt 2 ]; then : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name crashed (rc $rc): $(tail -n 1 <<<"$o" | head -c 160)"; return; fi
  # p693 guard: the mutated parser must byte-compile and import (a SyntaxError prints no Traceback); a verdict from a parser that cannot load is not a kill.
  python3 -B -I -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$d/mysql_cnf.py" 2>/dev/null && ! grep -qE 'SyntaxError|IndentationError|ImportError|NameError' <<<"$o" || { : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name: the mutated parser does not compile or import (guard); not counted as caught"; return; }
  # p693 positive: the exact degraded outcome, measured on the mutant: the lint ran to its own verdict (a clean summary at rc 0, or its first finding at rc 1), never a refusal, a crash or a parser that said nothing.
  case "$name" in "the section filter is dropped"|"an !include line is not noticed") ew=0;; *) ew=1;; esac
  { [ "$rc" = "$ew" ] && { { [ "$rc" = 0 ] && [ "$o" = "mysql-migration-lint: 1 file(s), 0 finding(s), 0 suppression(s)" ]; } || { [ "$rc" = 1 ] && [[ $o == "FAIL DDL-NO-LOCK-WAIT-TIMEOUT "* ]]; }; }; } || { : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name: the degraded outcome is not the expected one (rc $rc, want $ew; guard); not counted as caught"; return; }
  [ "$rc" != "$want" ] && echo "MUTATION-RED: cnf mutant $name"
  if [ "$rc" != "$want" ]; then : > "$T/r.$n.ok"; echo "RED  cnf mutant: $name"; else : > "$T/r.$n.bad"; echo "FAIL cnf mutant: $name stayed green"; fi; }
PAIRS="mysql_schema_read_set_assign:MYSQL-SCHEMA-READ mysql_schema_read_set_walrus:MYSQL-SCHEMA-READ mysql_schema_read_show_create_user:MYSQL-SCHEMA-READ mysql_schema_read_show_grants:MYSQL-SCHEMA-READ mysql_schema_read_show_tables_from:MYSQL-SCHEMA-READ mysql_schema_read_do:MYSQL-SCHEMA-READ mysql_schema_read_explain:MYSQL-SCHEMA-READ mysql_schema_read_table_stmt:MYSQL-SCHEMA-READ mysql_schema_read_values_row:MYSQL-SCHEMA-READ mysql_schema_read_view:MYSQL-SCHEMA-READ mysql_schema_read_proc_body:MYSQL-SCHEMA-READ mysql_schema_read_trigger_body:MYSQL-SCHEMA-READ allow_mysql_schema_read_view:MYSQL-SCHEMA-READ allow_mysql_schema_read_view:UNUSED-SUPPRESSION system_schema_read_set:SYSTEM-SCHEMA-READ system_schema_read_view_is:SYSTEM-SCHEMA-READ mysql_schema_read_top:MYSQL-SCHEMA-READ mysql_schema_read_quoted_mixed_case:MYSQL-SCHEMA-READ mysql_schema_read_insert_select:MYSQL-SCHEMA-READ mysql_schema_read_update_subquery:MYSQL-SCHEMA-READ mysql_schema_read_delete_subquery:MYSQL-SCHEMA-READ mysql_schema_read_ctas:MYSQL-SCHEMA-READ allow_mysql_schema_read:MYSQL-SCHEMA-READ allow_mysql_schema_read:BAD-SUPPRESSION system_schema_read_top:SYSTEM-SCHEMA-READ use_swallows_the_drop:CLIENT-COMMAND use_at_file_start:CLIENT-COMMAND client_command_backslash_g:CLIENT-COMMAND client_command_shell:CLIENT-COMMAND exec_comment_semicolon_hides_drop:DROP-WITHOUT-ACK unterminated_executable_comment:UNTERMINATED-COMMENT  unterminated_block_comment_mid_statement:UNTERMINATED-COMMENT sql_mode_no_backslash_escapes:SQL-MODE-CHANGE sql_mode_session_concat:SQL-MODE-CHANGE  fk_orphan_count_on_another_column:FK-ADD-UNVALIDATED fk_orphan_count_with_the_table_as_an_alias:FK-ADD-UNVALIDATED unknown_statement_do:UNRECOGNISED-STATEMENT  qualified_name_alter:ALGORITHM-MISSING qualified_quoted_alter:ALGORITHM-MISSING qualified_spaced_alter:ALGORITHM-MISSING alter_force:UNRECOGNISED-ALTER alter_remove_partitioning:UNRECOGNISED-ALTER alter_partition_by:UNRECOGNISED-ALTER alter_ignore:ALTER-IGNORE unknown_statement_call:UNRECOGNISED-STATEMENT unknown_statement_prepared:UNRECOGNISED-STATEMENT unknown_create_kind:UNRECOGNISED-STATEMENT unknown_alter_kind:UNRECOGNISED-STATEMENT fk_checks_off_without_orphan_count:FK-ADD-UNVALIDATED optimize_table:OPTIMIZE-TABLE create_table_as_select:CREATE-TABLE-AS-SELECT insert_select_unbounded:INSERT-SELECT-UNBOUNDED unique_index_on_populated_table:UNIQUE-ADD-ON-POPULATED unique_alter_on_populated_table:UNIQUE-ADD-ON-POPULATED drop_view:DROP-WITHOUT-ACK suppression_unused:UNUSED-SUPPRESSION suppression_reason_too_short:NO-REASON suppression_reason_too_short:DROP-WITHOUT-ACK alter_ignore:UNIQUE-ADD-ON-POPULATED  account_statement:ACCOUNT-STATEMENT add_column_not_null_no_default:ADD-COLUMN-NOT-NULL-NO-DEFAULT algorithm_copy:ALGORITHM-COPY algorithm_missing:ALGORITHM-MISSING  alter_drop_column:DROP-WITHOUT-ACK backslash_escape_hides_statement:DROP-WITHOUT-ACK column_type_change:COLUMN-TYPE-CHANGE comment_marker_inside_a_string:DROP-WITHOUT-ACK  create_index_no_algorithm:ALGORITHM-MISSING create_index_no_algorithm:LOCK-MISSING create_table_if_not_exists_counts_existing:ALGORITHM-MISSING ddl_in_transaction:DDL-IN-TRANSACTION  ddl_with_data:DDL-WITH-DATA definer_object:DEFINER-OBJECT delimiter_routine:DEFINER-OBJECT drop_index_no_algorithm:ALGORITHM-MISSING drop_without_ack:DROP-WITHOUT-ACK  engine_charset_change:ENGINE-CHARSET-CHANGE exec_comment:EXEC-COMMENT file_access:FILE-ACCESS fk_add_copies:FK-ADD-COPIES hash_comment_before_statement:DROP-WITHOUT-ACK  hash_marker_inside_a_string:TRUNCATE-WITHOUT-ACK lock_missing:LOCK-MISSING lock_wait_timeout_global:DDL-NO-LOCK-WAIT-TIMEOUT lock_wait_timeout_global:SET-GLOBAL  lock_wait_timeout_too_large:DDL-NO-LOCK-WAIT-TIMEOUT mariadb_exec_comment:EXEC-COMMENT no_lock_wait_timeout:DDL-NO-LOCK-WAIT-TIMEOUT quoted_default_is_not_a_default:ADD-COLUMN-NOT-NULL-NO-DEFAULT  rename_without_ack:RENAME-WITHOUT-ACK set_global:SET-GLOBAL suppression_leaks_to_next_statement:DROP-WITHOUT-ACK suppression_unknown_rule:UNKNOWN-RULE suppression_without_reason:NO-REASON  suppression_without_reason:DROP-WITHOUT-ACK trigger_always_definer:DEFINER-OBJECT truncate_without_ack:TRUNCATE-WITHOUT-ACK unbounded_dml:UNBOUNDED-DML versioned_exec_comment:EXEC-COMMENT  versioned_exec_comment:DROP-WITHOUT-ACK where_only_in_a_comment:UNBOUNDED-DML allow_client_command_use:BAD-SUPPRESSION allow_client_command_use:CLIENT-COMMAND allow_unterminated_comment:BAD-SUPPRESSION allow_unterminated_comment:UNTERMINATED-COMMENT allow_sql_mode_change:BAD-SUPPRESSION allow_sql_mode_change:SQL-MODE-CHANGE allow_unrecognised_statement:BAD-SUPPRESSION allow_unrecognised_statement:UNRECOGNISED-STATEMENT allow_unrecognised_alter:BAD-SUPPRESSION allow_unrecognised_alter:UNRECOGNISED-ALTER set_sql_mode_quoted_identifier:SQL-MODE-CHANGE set_sql_mode_quoted_after_scope:SQL-MODE-CHANGE set_session_sql_mode_quoted:SQL-MODE-CHANGE set_sql_mode_second_assignment:SQL-MODE-CHANGE set_statement_sql_mode:SQL-MODE-CHANGE select_assigns_sql_mode:SQL-MODE-CHANGE set_names:SQL-MODE-CHANGE set_character_set:SQL-MODE-CHANGE set_character_set_client:SQL-MODE-CHANGE set_unknown_target:SQL-MODE-CHANGE set_quoted_string_target:SQL-MODE-CHANGE question_mark_swallows_the_drop:CLIENT-COMMAND question_mark_backslash_help:CLIENT-COMMAND allow_unterminated_literal:BAD-SUPPRESSION allow_unterminated_literal:UNTERMINATED-LITERAL unterminated_single_quote:UNTERMINATED-LITERAL unterminated_double_quote:UNTERMINATED-LITERAL unterminated_backtick:UNTERMINATED-LITERAL allow_inside_block_comment:BAD-SUPPRESSION allow_inside_block_comment:DROP-WITHOUT-ACK sql_log_bin_off:INTEGRITY-SWITCH-OFF unique_checks_off:INTEGRITY-SWITCH-OFF foreign_key_checks_off_alone:INTEGRITY-SWITCH-OFF strict_and_safe_updates_off:INTEGRITY-SWITCH-OFF innodb_strict_off:INTEGRITY-SWITCH-OFF sql_safe_updates_off:INTEGRITY-SWITCH-OFF autocommit_off:INTEGRITY-SWITCH-OFF fk_checks_off_never_restored:INTEGRITY-SWITCH-OFF set_statement_for_drop:DROP-WITHOUT-ACK set_statement_for_call:UNRECOGNISED-STATEMENT set_statement_for_truncate:TRUNCATE-WITHOUT-ACK set_statement_for_alter:ENGINE-CHARSET-CHANGE set_statement_for_nested:DROP-WITHOUT-ACK set_statement_for_empty:UNRECOGNISED-STATEMENT begin_not_atomic_sql_mode:UNRECOGNISED-STATEMENT begin_not_atomic_one_statement:UNRECOGNISED-STATEMENT labelled_block_set_names:UNRECOGNISED-STATEMENT if_then_sql_mode:UNRECOGNISED-STATEMENT create_procedure_sets_sql_mode:SQL-MODE-CHANGE delimiter_procedure_sets_sql_mode:SQL-MODE-CHANGE create_trigger_sets_sql_mode:SQL-MODE-CHANGE create_event_sets_sql_mode:EVENT-REFUSED set_nonascii_dotless_i:SQL-MODE-CHANGE set_nonascii_fullwidth:SQL-MODE-CHANGE set_nonascii_kelvin:SQL-MODE-CHANGE set_nonascii_combining:SQL-MODE-CHANGE nonascii_first_word_set:UNRECOGNISED-STATEMENT nonascii_client_word:UNRECOGNISED-STATEMENT routine_body_truncate_and_drop:TRUNCATE-WITHOUT-ACK routine_body_truncate_and_drop:DROP-WITHOUT-ACK routine_body_grant:ACCOUNT-STATEMENT event_is_refused:EVENT-REFUSED allow_event_refused:EVENT-REFUSED allow_event_refused:BAD-SUPPRESSION trigger_body_unbounded_delete:UNBOUNDED-DML alter_event_is_refused:EVENT-REFUSED routine_body_prepare_execute:UNRECOGNISED-STATEMENT routine_body_call:UNRECOGNISED-STATEMENT routine_body_truncate_in_if:TRUNCATE-WITHOUT-ACK routine_body_drop_in_handler:DROP-WITHOUT-ACK routine_without_body:UNRECOGNISED-STATEMENT fk_off_insert_between:INTEGRITY-SWITCH-OFF fk_off_delete_between:INTEGRITY-SWITCH-OFF fk_off_restored_without_add:INTEGRITY-SWITCH-OFF fk_checks_off_without_orphan_count:INTEGRITY-SWITCH-OFF sup_scope_above_definition:DROP-WITHOUT-ACK sup_scope_above_definition:UNUSED-SUPPRESSION sup_scope_inside_body:DROP-WITHOUT-ACK sup_two_statements_one_line:DROP-WITHOUT-ACK sup_before_inner_begin:DROP-WITHOUT-ACK sup_before_inner_begin:UNUSED-SUPPRESSION routine_runs_ddl:ROUTINE-RUNS-DDL create_or_replace_procedure:REPLACES-DEFINITION create_or_replace_view:REPLACES-DEFINITION flush_tables:UNRECOGNISED-STATEMENT flush_in_body:UNRECOGNISED-STATEMENT system_schema_read_view:MYSQL-SCHEMA-READ system_schema_read_in_body:SYSTEM-SCHEMA-READ object_kind_named_table:DROP-WITHOUT-ACK object_kind_param_user:TRUNCATE-WITHOUT-ACK object_kind_event_role:EVENT-REFUSED object_kind_definer_server:DROP-WITHOUT-ACK object_kind_replace_view:DROP-WITHOUT-ACK object_kind_function_index:DEFINER-OBJECT object_kind_trigger_temporary:DROP-WITHOUT-ACK orphan_count_in_body_licenses_fk_off:FK-ADD-UNVALIDATED orphan_count_in_body_licenses_fk_off:INTEGRITY-SWITCH-OFF lock_wait_in_body_licenses_ddl:DDL-NO-LOCK-WAIT-TIMEOUT fk_restore_in_body_licenses_off:INTEGRITY-SWITCH-OFF created_in_body_is_not_new:DDL-NO-LOCK-WAIT-TIMEOUT fk_off_in_body_leaks:FK-ADD-COPIES then_in_case_expression_if:DROP-WITHOUT-ACK then_in_nested_case_when:TRUNCATE-WITHOUT-ACK case_expression_before_drop:DROP-WITHOUT-ACK then_in_while_condition:DROP-WITHOUT-ACK then_in_case_expression_unparenthesised:DROP-WITHOUT-ACK then_in_nested_case_when_unparenthesised:TRUNCATE-WITHOUT-ACK if_without_then:UNRECOGNISED-STATEMENT"
for pair in $PAIRS; do
  lintc "bad ${pair%%:*} -> ${pair#*:}" "${pair#*:}" "$FXD/bad/${pair%%:*}.sql"
done
for g in sup_each_drop_has_its_allow sup_inside_handler temporary_table_in_body system_schema_read_allowed body_transaction_does_not_leak routine_bodies_clean trigger_bodies_linted function_return_select fk_add_checks_off_spellings body_dml_does_not_count set_forms_without_a_lexing_variable set_statement_for_with_ack routine_update_set_column integrity_switch_suppressed set_harmless_variables fk_with_orphan_count qualified_names_done_right 0001_all_good 1_data_only decoys_in_comments_and_strings delimiter_and_dashes delimiter_routine_invoker new_table_in_the_same_file suppressions_on_their_own_statement views_with_invoker; do
  lintc "good $g is clean" clean "$FXD/good/$g.sql"
done
# the unit's Makefile target, run where this selftest runs (the module tree AND an assembled repo: mysql/ and scripts/ side by side in both)
n=$((n+1)); if [ -z "$CNT" ]; then
  # no `make` here (a tool outside the repo that the suite's declared inputs do not list): read the recipe line and the two defaults from the Makefile and run that line from the unit directory
  mk="$MOD/mysql/Makefile"; sc=$(awk '/^SCRIPTS \?=/{print $3}' "$mk"); mg=$(awk '/^MIGRATIONS \?=/{print $3}' "$mk")
  rc_=$(awk '/^lint-migrations:/{f=1;next} f&&/^\t/{sub(/^\t/,"");print;exit}' "$mk"); rc_=${rc_//\$(SCRIPTS)/$sc}; rc_=${rc_//\$(MIGRATIONS)/$mg}
  if o=$(cd "$MOD/mysql" && bash -c "$rc_" 2>&1); then : > "$T/r.$n.ok"; echo "RED  lint: the Makefile target lint-migrations is clean in this layout"; else : > "$T/r.$n.bad"; echo "FAIL lint: the Makefile target lint-migrations in this layout ($rc_): $(head -c 240 <<<"$o")"; fi; fi
lintc "the module's own migrations are clean when the server bounds lock_wait_timeout (conf/10-hardening.cnf)" clean --server-config="$MOD/mysql/conf/10-hardening.cnf" "$MOD/mysql/migrations"
lintc "without that bound the module's own migrations are refused" DDL-NO-LOCK-WAIT-TIMEOUT "$MOD/mysql/migrations"
printf "[mysqld]\nlock_wait_timeout = 86400\n" > "$T/cnf86400"; printf "[mysqld]\ninnodb_lock_wait_timeout = 10\n" > "$T/cnfother"
lintc "a server lock_wait_timeout of 86400 bounds nothing" DDL-NO-LOCK-WAIT-TIMEOUT --server-config="$T/cnf86400" "$FXD/bad/no_lock_wait_timeout.sql"
lintc "innodb_lock_wait_timeout is not lock_wait_timeout" DDL-NO-LOCK-WAIT-TIMEOUT --server-config="$T/cnfother" "$FXD/bad/no_lock_wait_timeout.sql"
lintc "an unreadable --server-config is a usage error" exit:2 --server-config="$T/no-such.cnf" "$FXD/bad/no_lock_wait_timeout.sql"
NLW="$FXD/bad/no_lock_wait_timeout.sql"
printf '[mysqld]\nlock_wait_timeout = 10\nlock_wait_timeout = 86400\n' > "$T/cnf_override"; printf '[client]\nlock_wait_timeout = 10\n[mysqld]\nmax_connections = 5\n' > "$T/cnf_client"
printf '[mysqld]\nlock-wait-timeout = 10\n' > "$T/cnf_dash"; printf '[mysqld]\nloose-lock-wait-timeout = 10\n' > "$T/cnf_loose"; printf '[MySQLD]\nlock_wait_timeout = 10 # ten\n' > "$T/cnf_case"
printf '[mysqld]\nlock_wait_timeout = 10\n!include /etc/mysql/extra.cnf\n' > "$T/cnf_include"; printf '[mysqld]\nlock_wait_timeout = 10\nlock_wait_timeout = 20\n' > "$T/cnf_dup"
printf '[server]\nlock_wait_timeout = 10\n' > "$T/cnf_server"; printf '[mariadbd]\nlock_wait_timeout = 10\n' > "$T/cnf_other_group"
lintc "a later lock_wait_timeout = 86400 is refused, not taken from the first assignment" exit:2 --server-config="$T/cnf_override" "$NLW"
lintc "a value under [client] bounds nothing" DDL-NO-LOCK-WAIT-TIMEOUT --server-config="$T/cnf_client" "$NLW"
lintc "lock-wait-timeout with dashes is the same option" clean --server-config="$T/cnf_dash" "$NLW"
lintc "the loose- prefix is read as the option" clean --server-config="$T/cnf_loose" "$NLW"
lintc "section names are case-insensitive and a trailing # comment is dropped" clean --server-config="$T/cnf_case" "$NLW"
lintc "an !include line is refused (the included file cannot be seen)" exit:2 --server-config="$T/cnf_include" "$NLW"
lintc "two different assignments of the option are refused" exit:2 --server-config="$T/cnf_dup" "$NLW"
lintc "[server] is a server group" clean --server-config="$T/cnf_server" "$NLW"
lintx "SET GLOBAL TRANSACTION, SET ROLE, SET DEFAULT ROLE and SET PASSWORD raise exactly the suppressible SET-GLOBAL and ACCOUNT-STATEMENT, never SQL-MODE-CHANGE" "ACCOUNT-STATEMENT SET-GLOBAL" "$FXD/bad/set_privileged_forms_exact_rules.sql"
for w in charset clear connect edit ego exit go help nopager notee nowarning pager print prompt quit costs rehash sandbox source status system tee use warnings '?' resetconnection query_attributes; do
  printf 'SELECT 1;\n%s x\nDROP TABLE orders;\n' "$w" > "$T/cw_${w//\?/qm}.sql"
  lintc "the client command word $w at the start of a statement is refused" CLIENT-COMMAND "$T/cw_${w//\?/qm}.sql"
done
# the short (backslash) forms of the client commands are the backslash rule's: one case each
for w in '\?' '\h' '\g' '\G' '\!' '\u mysql' '\C sjis' '\.' '\x'; do
  printf 'SELECT 1;\n%s\nDROP TABLE orders;\n' "$w" > "$T/bs.sql"
  lintc "the backslash client command $w is refused" CLIENT-COMMAND "$T/bs.sql"
done
# every spelling of a SET that changes how the text is read (sql_mode, the client character set, NAMES / CHARACTER SET / CHARSET) is refused, unsuppressibly; one case per spelling
sm=0
while IFS= read -r line; do sm=$((sm+1)); printf '%s\n' "$line" > "$T/sm_$sm.sql"
  lintc "a lexing SET is refused: $line" SQL-MODE-CHANGE "$T/sm_$sm.sql"
done <<'SMEOF'
SET `sql_mode` = 'NO_BACKSLASH_ESCAPES';
SET @@`sql_mode` = '';
SET SESSION `sql_mode` = '';
SET @@session.`sql_mode` = '';
SET @@SQL_MODE = '';
SET @@local.sql_mode = '';
SET GLOBAL sql_mode = '';
SET PERSIST sql_mode = '';
SET a = 1, sql_mode = '';
SET STATEMENT sql_mode = '' FOR SELECT 1;
SET /* c */ sql_mode = '';
SELECT @@sql_mode := '';
SET @x := (SELECT 1), @@sql_mode = '';
SET NAMES utf8mb4;
SET CHARACTER SET utf8mb4;
SET CHARSET utf8mb4;
SET character_set_client = 'sjis';
SET character_set_connection = 'sjis';
SET character_set_results = 'sjis';
SET collation_connection = 'sjis_bin';
SET ONE_SHOT character_set_client = 'sjis';
SET @@global.`collation_connection` = 'sjis_bin';
/*!50000 SET sql_mode = '' */;
SMEOF
printf -- '-- ddl-lint: allow BAD-SUPPRESSION trying to waive the refusal itself\n-- ddl-lint: allow CLIENT-COMMAND switching to the reporting schema\nuse mysql\nDROP TABLE user;\n' > "$T/allow_bad_suppression.sql"
lintc "an allow naming BAD-SUPPRESSION is itself a finding (UNKNOWN-RULE) and waives nothing" UNKNOWN-RULE "$T/allow_bad_suppression.sql"
lintc "an allow naming BAD-SUPPRESSION does not waive the client command either" CLIENT-COMMAND "$T/allow_bad_suppression.sql"
printf '[mariadbd]\nlock_wait_timeout = 10\n' > "$T/cnf_g1"; printf '[mysqld-12.3]\nlock_wait_timeout = 10\n' > "$T/cnf_g2"; printf '[client-server]\nlock_wait_timeout = 10\n' > "$T/cnf_g3"; printf '[galera]\nlock_wait_timeout = 10\n' > "$T/cnf_g4"
printf '[mysqld]\nlock_wait_time = 86400\n' > "$T/cnf_prefix"; printf '[mysqld]\nlock_wait_timeout = 10\nlock_wait = 86400\n' > "$T/cnf_prefix2"
lintc "[mariadbd] is read by the server: a bound there is refused, not ignored" exit:2 --server-config="$T/cnf_g1" "$NLW"
lintc "[mysqld-12.3] is read by the server: refused" exit:2 --server-config="$T/cnf_g2" "$NLW"
lintc "[client-server] is read by the server: refused" exit:2 --server-config="$T/cnf_g3" "$NLW"
lintc "[galera] is read by the server: refused" exit:2 --server-config="$T/cnf_g4" "$NLW"
lintc "an abbreviated lock_wait_time is refused (the server accepts unambiguous prefixes)" exit:2 --server-config="$T/cnf_prefix" "$NLW"
lintc "lock_wait next to the real option is refused" exit:2 --server-config="$T/cnf_prefix2" "$NLW"

cnfm "conflicting assignments not detected" 'if key in opts and opts[key] != v:' 'if False:' '[mysqld]\nlock_wait_timeout = 10\nlock_wait_timeout = 86400\n' 2 "$NLW"
cnfm "the section filter is dropped" 'if sec not in groups:' 'if False:' '[client]\nlock_wait_timeout = 10\n' 1 "$NLW"
cnfm "dashes are no longer underscores" '.replace("-", "_")' '.replace("-", "-")' '[mysqld]\nlock-wait-timeout = 10\n' 0 "$NLW"
cnfm "the loose- prefix is not read" 'if key.startswith("loose_"):' 'if False:' '[mysqld]\nloose-lock-wait-timeout = 10\n' 0 "$NLW"
cnfm "an !include line is not noticed" 'if ln.startswith(INCLUDE):' 'if False:' '[mysqld]\nlock_wait_timeout = 10\n!include /etc/mysql/extra.cnf\n' 2 "$NLW"
cnfm "section names are case-sensitive" 'sec = m.group(1).strip().lower()' 'sec = m.group(1).strip()' '[MySQLD]\nlock_wait_timeout = 10\n' 0 "$NLW"
cnfm "a trailing comment stays in the value" 'v = re.sub(r"\s+#.*$", "", v).strip()' 'v = v.strip()' '[mysqld]\nlock_wait_timeout = 10 # ten\n' 0 "$NLW"
cnfm "an option outside a group is accepted" 'if sec is None:' 'if False:' 'lock_wait_timeout = 10\n[mysqld]\nmax_connections = 5\n' 2 "$NLW"

lintc "the summary counts the suppressions" clean "$FXD/good/suppressions_on_their_own_statement.sql"
mkdir -p "$T/emptydir"
lintc "a directory with no .sql file is a failure, never a pass" NOTHING-SCANNED "$T/emptydir"
lintc "--allow-empty says so and exits 0" exit:0 --allow-empty "$T/emptydir"
lintc "a missing path is a usage error" exit:2 "$MOD/scripts/tests/no-such-dir"
# the body splitter's invariant, on every fixture that holds a routine body: what it consumed as control words plus what it emitted for linting is exactly the piece, and the pieces joined by `;` are exactly the body
n=$((n+1)); if [ -z "$CNT" ]; then
  if o=$(python3 -B -I - "$MOD/scripts" "$FXD" 2>&1 <<'PYI'
import glob, importlib.util, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
spec = importlib.util.spec_from_file_location("lint_mod", sys.argv[1] + "/mysql_migration_lint.py"); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
bodies = bad = 0
for f in sorted(glob.glob(sys.argv[2] + "/*/*.sql")):
    for sl, el, toks in m.tokenize(open(f).read(), [], []):
        kind = m.routine_kind(toks)
        if kind not in ("PROCEDURE", "FUNCTION", "TRIGGER") or toks[0].text.upper() != "CREATE":
            continue
        hdr, body = m.split_routine(toks, kind)
        if not body:
            continue
        bodies += 1
        tr = m.body_trace(body)
        flat = []
        for k, (piece, cons, stmt) in enumerate(tr):
            if cons + (stmt or []) != piece and not (stmt == piece and cons == []):
                print("piece lost tokens in", f); bad += 1
            flat += piece + ([m.Tok("op", ";", 0)] if k < len(tr) - 1 else [])
        if [t for t in flat if t.text != ";" or t.kind != "op"] != [t for t in body if t.text != ";" or t.kind != "op"]:
            print("pieces do not rebuild the body in", f); bad += 1
if bodies < 20 or bad:
    print("bodies checked:", bodies, "bad:", bad); sys.exit(1)
PYI
  ); then : > "$T/r.$n.ok"; echo "RED  lint: the body splitter skips no token on any routine body fixture"; else : > "$T/r.$n.bad"; echo "FAIL lint: the body splitter invariant: $(head -c 240 <<<"$o")"; fi; fi
# the suite must never write into the tree it checks: no bytecode. The lint (imported by a sibling-importing run) sets sys.dont_write_bytecode itself; the guard is proven non-vacuous by the same run WITHOUT it
pyc_scratch() { local d="$T/pyc.$1"; mkdir -p "$d"; cp "$MOD/scripts/mysql_cnf.py" "$d/"; if [ "$2" = mutant ]; then grep -v 'sys.dont_write_bytecode = True' "$LINT" > "$d/mysql_migration_lint.py"; else cp "$LINT" "$d/"; fi
  printf '[mysqld]\nlock_wait_timeout = 10\n' > "$d/c.cnf"; python3 -I "$d/mysql_migration_lint.py" --server-config="$d/c.cnf" "$FXD/good/function_return_select.sql" >/dev/null 2>&1; }
n=$((n+1)); if [ -z "$CNT" ]; then pyc_scratch real real
  if [ -z "$(find "$T/pyc.real" \( -name __pycache__ -o -name '*.pyc' \))" ]; then : > "$T/r.$n.ok"; echo "RED  lint: run WITHOUT -B (it imports mysql_cnf) leaves no bytecode behind"; else : > "$T/r.$n.bad"; echo "FAIL lint: running the lint without -B left bytecode behind"; fi; fi
n=$((n+1)); if [ -z "$CNT" ]; then pyc_scratch mut mutant
  if [ -n "$(find "$T/pyc.mut" \( -name __pycache__ -o -name '*.pyc' \))" ]; then : > "$T/r.$n.ok"; echo "RED  lint mutant: without sys.dont_write_bytecode (and without -B) the import leaves bytecode (so the guard is what prevents it)"; else : > "$T/r.$n.bad"; echo "FAIL lint mutant: dropping the bytecode guard changed nothing"; fi; fi
[ -n "$(find "$T/pyc.mut" \( -name __pycache__ -o -name "*.pyc" \) 2>/dev/null)" ] && echo "MUTATION-RED: lint mutant without the bytecode guard"
n=$((n+1)); if [ -z "$CNT" ]; then mkdir -p "$T/pyc.plant/__pycache__"
  if [ -n "$(find "$T/pyc.plant" \( -name __pycache__ -o -name '*.pyc' \))" ]; then : > "$T/r.$n.ok"; echo "RED  lint: the bytecode finder sees a planted __pycache__ (control)"; else : > "$T/r.$n.bad"; echo "FAIL lint: the bytecode finder is blind (control)"; fi; fi
PYC_N=$((n+1)); n=$PYC_N   # judged after every entry point of the suite has run (below)
lm_control
lintm_selfcheck
lintm "comments are no longer comments" 'if c == "#" or (raw.startswith("--", i)' 'if c == "#" and (raw.startswith("--", i)' DROP-WITHOUT-ACK "$FXD/bad/hash_comment_before_statement.sql"
lintm "backslash escapes in strings ignored" 'if raw[j] == "\\" and j + 1 < n:' 'if False:' DROP-WITHOUT-ACK "$FXD/bad/backslash_escape_hides_statement.sql"
lintm "executable comments read as plain comments" 'm = re.match(r"(!|M!)(\d{5,6})?", body)' 'm = None' EXEC-COMMENT "$FXD/bad/exec_comment.sql"
lintm "CREATE TABLE IF NOT EXISTS counted as new" 'created_new = False' 'created_new = True' ALGORITHM-MISSING "$FXD/bad/create_table_if_not_exists_counts_existing.sql"
lintm "a suppression needs no reason" 'if len(reason) < MIN_REASON:' 'if False:' NO-REASON "$FXD/bad/suppression_without_reason.sql"
lintm "a suppression also covers the previous statement" 'k is not None and a[1] == k)' 'k is not None and a[1] in (k, k - 1))' DROP-WITHOUT-ACK "$FXD/bad/suppression_leaks_to_next_statement.sql"
lintm "lock_wait_timeout has no upper bound" '1 <= int(nums[-1]) <= 300' '1 <= int(nums[-1])' DDL-NO-LOCK-WAIT-TIMEOUT "$FXD/bad/lock_wait_timeout_too_large.sql"
lintm "SET GLOBAL lock_wait_timeout satisfies the rule" 'and "GLOBAL" not in ws:' ':' DDL-NO-LOCK-WAIT-TIMEOUT "$FXD/bad/lock_wait_timeout_global.sql"
lintm "DELIMITER ignored" 'if not cur and raw[i:i + 9].lower() == "delimiter"' 'if False and raw[i:i + 9].lower() == "delimiter"' clean "$FXD/good/delimiter_routine_invoker.sql"
lintm "quoted identifiers read as keywords" 'add("ident", "".join(buf), line)' 'add("word", "".join(buf), line)' ADD-COLUMN-NOT-NULL-NO-DEFAULT "$FXD/bad/quoted_default_is_not_a_default.sql"
lintm "transactions not tracked" 'in_tx = True; continue' 'continue' DDL-IN-TRANSACTION "$FXD/bad/ddl_in_transaction.sql"
lintm "DDL with data not reported" 'if ddl_lines and dml_lines:' 'if False:' DDL-WITH-DATA "$FXD/bad/ddl_with_data.sql"
lintm "the FK orphan step may name any word of the table" 'any(tbl in tabs and all(c in wset for c in fk_cols(sp)) for tabs, wset in orphan_steps)' 'any(True for tabs, wset in orphan_steps)' FK-ADD-UNVALIDATED "$FXD/bad/fk_orphan_count_on_another_column.sql"
lintm "a table created in the file counts as existing" 'on_new = tbl in created' 'on_new = False' clean "$FXD/good/new_table_in_the_same_file.sql"
lintm "unbounded DML needs no WHERE check" 'if "WHERE" not in depth0 and "LIMIT" not in depth0:' 'if False:' UNBOUNDED-DML "$FXD/bad/unbounded_dml.sql"
lintm "a qualified table name is read as its first part" 'if k < len(toks) and toks[k].kind == "op" and toks[k].text == ".":
            k += 1; continue' 'if False:
            k += 1; continue' ALGORITHM-MISSING "$FXD/bad/qualified_name_alter.sql"
lintm "an unrecognised ALTER spec passes" 'if kd == "OTHER":' 'if False:' UNRECOGNISED-ALTER "$FXD/bad/alter_force.sql"
lintm "ALTER IGNORE accepted" 'if "IGNORE" in ws[1:3]:' 'if False:' ALTER-IGNORE "$FXD/bad/alter_ignore.sql"
lintm "an unknown statement kind passes" 'if w0 not in KNOWN_FIRST:' 'if False:' UNRECOGNISED-STATEMENT "$FXD/bad/unknown_statement_call.sql"
lintm "an FK added with checks off needs no orphan count" 'elif not any(tbl in tabs' 'elif False and any(tbl in tabs' FK-ADD-UNVALIDATED "$FXD/bad/fk_checks_off_without_orphan_count.sql"
lintm "the orphan-count step is not recognised" 'orphan_steps.append((tabs,' '_unused = ((tabs,' clean "$FXD/good/fk_with_orphan_count.sql"
lintm "OPTIMIZE TABLE accepted" 'if w0 == "OPTIMIZE":' 'if False:' OPTIMIZE-TABLE "$FXD/bad/optimize_table.sql"
lintm "an unused suppression accepted" 'if not a[4]:' 'if False:' UNUSED-SUPPRESSION "$FXD/bad/suppression_unused.sql"
lintm "a one-word reason accepted" 'if len(reason) < MIN_REASON:' 'if False:' NO-REASON "$FXD/bad/suppression_reason_too_short.sql"
lintm "CREATE TABLE AS SELECT accepted" 'if "SELECT" in ws:
                    add("CREATE-TABLE-AS-SELECT"' 'if False:
                    add("CREATE-TABLE-AS-SELECT"' CREATE-TABLE-AS-SELECT "$FXD/bad/create_table_as_select.sql"
lintm "INSERT ... SELECT unbounded accepted" 'if w0 in ("INSERT", "REPLACE") and "SELECT" in ws and' 'if False and' INSERT-SELECT-UNBOUNDED "$FXD/bad/insert_select_unbounded.sql"
lintm "a UNIQUE index on a populated table accepted" 'if "UNIQUE" in ws[:4]:' 'if False:' UNIQUE-ADD-ON-POPULATED "$FXD/bad/unique_index_on_populated_table.sql"
lintm "a backslash command is not noticed" 'if any(t.kind == "op" and t.text == "\\" for t in toks):' 'if False:' CLIENT-COMMAND "$FXD/bad/client_command_backslash_g.sql"
lintm "an unterminated comment is not noticed" 'if any(t.kind == "bad" for t in toks):' 'if False:' UNTERMINATED-COMMENT "$FXD/bad/unterminated_block_comment_mid_statement.sql"
lintm "SET sql_mode is not noticed" 'lex = lexing_change(toks)' 'lex = None' SQL-MODE-CHANGE "$FXD/bad/sql_mode_no_backslash_escapes.sql"
lintm "a ; inside an executable comment does not end a statement" 'if body[m.end():].rstrip().endswith(delim):' 'if False:' DROP-WITHOUT-ACK "$FXD/bad/exec_comment_semicolon_hides_drop.sql"
cnfm "a bound in another server group is ignored, not refused" 'if sec and SERVER_READ_GROUPS.fullmatch(sec) and' 'if False and' '[mariadbd]\nlock_wait_timeout = 10\n' 2 "$NLW"
cnfm "an abbreviated option name is accepted" 'if key != w and len(key) >= 4 and w.startswith(key):' 'if False:' '[mysqld]\nlock_wait_time = 86400\n' 2 "$NLW"
# the parser-differential rules cannot be waived: an allow naming one is a BAD-SUPPRESSION and silences nothing (one row per rule: drop it from the tuple, the allow starts to work)
lintm "CLIENT-COMMAND becomes suppressible" 'UNSUPPRESSIBLE = ("CLIENT-COMMAND", ' 'UNSUPPRESSIBLE = (' BAD-SUPPRESSION "$FXD/bad/allow_client_command_use.sql"
lintm "UNTERMINATED-COMMENT becomes suppressible" '"UNTERMINATED-COMMENT", "UNTERMINATED-LITERAL", "SQL-MODE-CHANGE"' '"UNTERMINATED-LITERAL", "SQL-MODE-CHANGE"' BAD-SUPPRESSION "$FXD/bad/allow_unterminated_comment.sql"
lintm "SQL-MODE-CHANGE becomes suppressible" '"SQL-MODE-CHANGE", "UNRECOGNISED-STATEMENT"' '"UNRECOGNISED-STATEMENT"' BAD-SUPPRESSION "$FXD/bad/allow_sql_mode_change.sql"
lintm "UNRECOGNISED-STATEMENT becomes suppressible" '"UNRECOGNISED-STATEMENT", "UNRECOGNISED-ALTER", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")' '"UNRECOGNISED-ALTER", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")' BAD-SUPPRESSION "$FXD/bad/allow_unrecognised_statement.sql"
lintm "UNRECOGNISED-ALTER becomes suppressible" '"UNRECOGNISED-STATEMENT", "UNRECOGNISED-ALTER", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")' '"UNRECOGNISED-STATEMENT", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")' BAD-SUPPRESSION "$FXD/bad/allow_unrecognised_alter.sql"
lintm "no rule is unsuppressible" 'if rule in UNSUPPRESSIBLE:' 'if False:' BAD-SUPPRESSION "$FXD/bad/allow_client_command_use.sql"
lintm "a leading ? is not a client command word" '"warnings", "?", "resetconnection"' '"warnings", "resetconnection"' CLIENT-COMMAND "$FXD/bad/question_mark_swallows_the_drop.sql"
lintm "resetconnection is not a client command word" '"?", "resetconnection", "query_attributes"' '"?", "query_attributes"' CLIENT-COMMAND "$T/cw_resetconnection.sql"
lintm "query_attributes is not a client command word" '"resetconnection", "query_attributes"' '"resetconnection"' CLIENT-COMMAND "$T/cw_query_attributes.sql"
# the SET detector reads the assigned NAME of every assignment, from word and quoted-identifier tokens alike
lintm "a := assignment of a system variable is not noticed" 'for k in range(1, len(toks) - 1):   # `@@var := x` anywhere' 'for k in range(0):' SQL-MODE-CHANGE "$FXD/bad/select_assigns_sql_mode.sql"
lintm "a scope keyword before the name is not removed" 'while len(nt) > 1 and nt[0].kind == "word" and nt[0].text.upper() in SCOPE_WORDS:' 'while False:' SQL-MODE-CHANGE "$FXD/bad/set_session_sql_mode_quoted.sql"
lintm "the @@ prefix is not removed" 'if s.startswith("@@"):' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_sql_mode_quoted_after_scope.sql"
lintm "the session. / global. prefix is not removed" 'm = re.match(r"(session|local|global|persist|persist_only)\.(.+)$", s)' 'm = None' SQL-MODE-CHANGE "$FXD/bad/set_sql_mode_quoted_after_scope.sql"
lintm "only the first assignment of a SET is read" 'for part in split_top(body):' 'for part in [body]:' SQL-MODE-CHANGE "$FXD/bad/set_sql_mode_second_assignment.sql"
lintm "the name is compared in its written case" 's = "".join(t.text for t in nt).lower()' 's = "".join(t.text for t in nt)' SQL-MODE-CHANGE "$FXD/bad/set_sql_mode_second_assignment.sql"
lintm "SET STATEMENT is read as a variable named STATEMENT" 'if body and body[0].kind == "word" and body[0].text.upper() == "STATEMENT":' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_statement_sql_mode.sql"
lintm "a SET with no readable assignment is accepted" 'if eq is None:' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_unknown_target.sql"
lintm "a SET whose name is a string is accepted" 'if kind is None:' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_quoted_string_target.sql"
lintm "sql_mode is not a lexing variable" 'LEXING_VARS = {"sql_mode", ' 'LEXING_VARS = {"sql_mode_", ' SQL-MODE-CHANGE "$FXD/bad/set_sql_mode_quoted_identifier.sql"
lintm "character_set_client is not a lexing variable" '"character_set_client", ' '"character_set_client_", ' SQL-MODE-CHANGE "$FXD/bad/set_character_set_client.sql"
printf "SET character_set_connection = 'sjis';\n" > "$T/lv_conn.sql"; printf "SET character_set_results = 'sjis';\n" > "$T/lv_res.sql"; printf "SET collation_connection = 'sjis_bin';\n" > "$T/lv_coll.sql"
lintm "character_set_connection is not a lexing variable" '"character_set_connection", ' '"character_set_connection_", ' SQL-MODE-CHANGE "$T/lv_conn.sql"
lintm "character_set_results is not a lexing variable" '"character_set_results", ' '"character_set_results_", ' SQL-MODE-CHANGE "$T/lv_res.sql"
lintm "collation_connection is not a lexing variable" '"collation_connection"}' '"collation_connection_"}' SQL-MODE-CHANGE "$T/lv_coll.sql"
# round 2: false positives of an unsuppressible rule, unterminated literals, allow only as a line comment, integrity switches, SET STATEMENT ... FOR, compound bodies, non-ASCII names
lintm "UNTERMINATED-LITERAL becomes suppressible" '"UNTERMINATED-COMMENT", "UNTERMINATED-LITERAL", "SQL-MODE-CHANGE"' '"UNTERMINATED-COMMENT", "SQL-MODE-CHANGE"' BAD-SUPPRESSION "$FXD/bad/allow_unterminated_literal.sql"
lintm "a TRANSACTION form is read as an assignment" 'if up[:1] and up[0] in NO_VARIABLE_FIRST:' 'if False:' clean "$FXD/good/set_forms_without_a_lexing_variable.sql"
lintm "a scope keyword before TRANSACTION is not skipped" 'while len(q) > 1 and q[0].kind == "word" and q[0].text.upper() in SCOPE_WORDS:' 'while False:' clean "$FXD/good/set_forms_without_a_lexing_variable.sql"
lintm "an unterminated ' string is not noticed" 'add("str", "", line)
            if j >= n:' 'add("str", "", line)
            if False:' UNTERMINATED-LITERAL "$FXD/bad/unterminated_single_quote.sql"
lintm "an unterminated \" string is not noticed" 'add("str", "", line)
            if j >= n:' 'add("str", "", line)
            if False:' UNTERMINATED-LITERAL "$FXD/bad/unterminated_double_quote.sql"
lintm "an unterminated backtick identifier is not noticed" 'add("ident", "".join(buf), line)
            if j >= n:' 'add("ident", "".join(buf), line)
            if False:' UNTERMINATED-LITERAL "$FXD/bad/unterminated_backtick.sql"
lintm "an allow inside a block comment waives" 'if text.startswith("/*"):' 'if False:' BAD-SUPPRESSION "$FXD/bad/allow_inside_block_comment.sql"
lintm "sql_log_bin = 0 is accepted" '"sql_log_bin": ' '"sql_log_bin_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/sql_log_bin_off.sql"
lintm "unique_checks = 0 is accepted" '"unique_checks": ' '"unique_checks_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/unique_checks_off.sql"
lintm "foreign_key_checks = 0 alone is accepted" '"foreign_key_checks": ' '"foreign_key_checks_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/foreign_key_checks_off_alone.sql"
lintm "innodb_strict_mode = 0 is accepted" '"innodb_strict_mode": ' '"innodb_strict_mode_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/innodb_strict_off.sql"
lintm "sql_safe_updates = 0 is accepted" '"sql_safe_updates": ' '"sql_safe_updates_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/sql_safe_updates_off.sql"
lintm "autocommit = 0 is accepted" '"autocommit": ' '"autocommit_": ' INTEGRITY-SWITCH-OFF "$FXD/bad/autocommit_off.sql"
lintm "the word OFF is not an off value" 'if vt[0].kind in ("num", "word") and t in ("0", "OFF", "FALSE"):' 'if vt[0].kind in ("num", "word") and t in ("0",):' INTEGRITY-SWITCH-OFF "$FXD/bad/foreign_key_checks_off_alone.sql"
lintm "a restore to 1 is not recorded" 'elif sw == "on" and not inbody[idx]:' 'elif False:' clean "$FXD/good/fk_with_orphan_count.sql"
lintm "INTEGRITY-SWITCH-OFF becomes unsuppressible" 'UNSUPPRESSIBLE = ("CLIENT-COMMAND", ' 'UNSUPPRESSIBLE = ("INTEGRITY-SWITCH-OFF", "CLIENT-COMMAND", ' clean "$FXD/good/integrity_switch_suppressed.sql"
lintm "the statement after SET STATEMENT ... FOR is not linted" 'elif d == 0 and k >= 2 and t.kind == "word" and t.text.upper() == "FOR": fk = k; break
        if fk is None:' 'elif False: fk = k; break
        if fk is None:' DROP-WITHOUT-ACK "$FXD/bad/set_statement_for_drop.sql"
lintm "SET STATEMENT FOR CALL is not refused" 'elif d == 0 and k >= 2 and t.kind == "word" and t.text.upper() == "FOR": fk = k; break
        if fk is None:' 'elif False: fk = k; break
        if fk is None:' UNRECOGNISED-STATEMENT "$FXD/bad/set_statement_for_call.sql"
lintm "SET STATEMENT FOR TRUNCATE is not linted" 'elif d == 0 and k >= 2 and t.kind == "word" and t.text.upper() == "FOR": fk = k; break
        if fk is None:' 'elif False: fk = k; break
        if fk is None:' TRUNCATE-WITHOUT-ACK "$FXD/bad/set_statement_for_truncate.sql"
lintm "SET STATEMENT FOR ALTER is not linted" 'elif d == 0 and k >= 2 and t.kind == "word" and t.text.upper() == "FOR": fk = k; break
        if fk is None:' 'elif False: fk = k; break
        if fk is None:' ENGINE-CHARSET-CHANGE "$FXD/bad/set_statement_for_alter.sql"
lintm "a nested SET STATEMENT is not expanded again" 'cur = cur[fk + 1:] or [Tok("word", "FOR", sl)]' 'push(sl, el, cur[fk + 1:]); break; cur = [Tok("word", "FOR", sl)]' DROP-WITHOUT-ACK "$FXD/bad/set_statement_for_nested.sql"
lintm "an empty statement after FOR is accepted" 'or [Tok("word", "FOR", sl)]' 'or [Tok("word", "SELECT", sl)]' UNRECOGNISED-STATEMENT "$FXD/bad/set_statement_for_empty.sql"
lintm "a suppression does not reach the statement after FOR" 'k = orig[idx] if idx is not None else None' 'k = idx' clean "$FXD/good/set_statement_for_with_ack.sql"
lintm "BEGIN NOT ATOMIC is accepted" 'if w0 == "BEGIN" and ws not in (["BEGIN"], ["BEGIN", "WORK"]):' 'if False:' UNRECOGNISED-STATEMENT "$FXD/bad/begin_not_atomic_one_statement.sql"
lintm "a non-ASCII keyword folds to an ASCII one" '(t.text.upper() if t.text.isascii() else "<NONASCII>")' 't.text.upper()' UNRECOGNISED-STATEMENT "$FXD/bad/nonascii_first_word_set.sql"
lintm "a dotless i in a variable name is accepted" 'if any(not t.text.isascii() for t in nt):' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_nonascii_dotless_i.sql"
lintm "a fullwidth letter in a variable name is accepted" 'if any(not t.text.isascii() for t in nt):' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_nonascii_fullwidth.sql"
lintm "a Kelvin sign in a variable name is accepted" 'if any(not t.text.isascii() for t in nt):' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_nonascii_kelvin.sql"
lintm "a combining mark in a variable name is accepted" 'if any(not t.text.isascii() for t in nt):' 'if False:' SQL-MODE-CHANGE "$FXD/bad/set_nonascii_combining.sql"
# round 3: routine / trigger bodies are linted statement by statement, events are refused, the FK-checks exemption is narrow
lintm "EVENT-REFUSED becomes suppressible" '"UNRECOGNISED-ALTER", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")' '"UNRECOGNISED-ALTER", "MYSQL-SCHEMA-READ")' BAD-SUPPRESSION "$FXD/bad/allow_event_refused.sql"
lintm "CREATE EVENT is accepted" 'if routine_kind(toks) == "EVENT":' 'if False:' EVENT-REFUSED "$FXD/bad/create_event_sets_sql_mode.sql"
lintm "ALTER EVENT is accepted" 'if routine_kind(toks) == "EVENT":' 'if False:' EVENT-REFUSED "$FXD/bad/alter_event_is_refused.sql"
lintm "a routine body is not linted" 'for _piece, _cons, stmt in body_trace(body):' 'for _piece, _cons, stmt in []:' TRUNCATE-WITHOUT-ACK "$FXD/bad/routine_body_truncate_and_drop.sql"
lintm "a SET in a routine body is not read" 'for _piece, _cons, stmt in body_trace(body):' 'for _piece, _cons, stmt in []:' SQL-MODE-CHANGE "$FXD/bad/delimiter_procedure_sets_sql_mode.sql"
lintm "a trigger body is not linted" 'for _piece, _cons, stmt in body_trace(body):' 'for _piece, _cons, stmt in []:' UNBOUNDED-DML "$FXD/bad/trigger_body_unbounded_delete.sql"
lintm "GRANT in a body is accepted" 'for _piece, _cons, stmt in body_trace(body):' 'for _piece, _cons, stmt in []:' ACCOUNT-STATEMENT "$FXD/bad/routine_body_grant.sql"
lintm "a routine whose body cannot be found is accepted" '[Tok("word", "<BODY-NOT-FOUND>", sl)]' '[Tok("word", "SELECT", sl)]' UNRECOGNISED-STATEMENT "$FXD/bad/routine_without_body.sql"
lintm "CALL in a body is accepted" '        stmt = p; break
    if stmt is None:' '        return p0, None
    if stmt is None:' UNRECOGNISED-STATEMENT "$FXD/bad/routine_body_call.sql"
lintm "a statement after IF ... THEN is not linted" 'k = _top(p, "THEN", 1)
            if k is None: stmt = p; break
            cons += p[:k + 1]; p = p[k + 1:]; continue' 'return p0, None' TRUNCATE-WITHOUT-ACK "$FXD/bad/routine_body_truncate_in_if.sql"
lintm "a handler action is not linted" 'cons += p[:k]; p = p[k:]
            if not p: return p0, None' 'return p0, None' DROP-WITHOUT-ACK "$FXD/bad/routine_body_drop_in_handler.sql"
lintm "a label is not stripped" 'cons += p[:2]; p = p[2:]; continue   # label:' 'stmt = p; break' clean "$FXD/good/routine_bodies_clean.sql"
lintm "IF / ELSEIF / WHEN / CASE are not body syntax" 'if w in ("IF", "ELSEIF", "WHEN", "CASE"):' 'if False:' clean "$FXD/good/routine_bodies_clean.sql"
lintm "WHILE / FOR are not body syntax" 'if w in ("WHILE", "FOR"):' 'if False:' clean "$FXD/good/routine_bodies_clean.sql"
lintm "DECLARE is not body syntax" 'if w == "DECLARE":' 'if False:' clean "$FXD/good/routine_bodies_clean.sql"
lintm "END / LEAVE / RETURN ... are not body syntax" 'if w in ("END", "UNTIL", "LEAVE", "ITERATE", "RETURN", "SIGNAL", "RESIGNAL", "OPEN", "FETCH", "CLOSE", "GET"):' 'if False:' clean "$FXD/good/routine_bodies_clean.sql"
lintm "BEGIN / ELSE / LOOP / REPEAT are not body syntax" 'if w in ("BEGIN", "ELSE", "LOOP", "REPEAT"):' 'if False:' clean "$FXD/good/routine_bodies_clean.sql"
lintm "the characteristics SQL SECURITY are not skipped" 'elif w == "SQL" and up(k + 1) == "SECURITY" and up(k + 2) in ("DEFINER", "INVOKER"): k += 3' 'elif False: k += 3' clean "$FXD/good/routine_bodies_clean.sql"
lintm "RETURNS is not skipped" 'if w == "RETURNS":' 'if False:' clean "$FXD/good/function_return_select.sql"
lintm "a trigger's FOR EACH ROW is not found" 'if up(k) == "FOR" and up(k + 1) == "EACH" and up(k + 2) == "ROW":' 'if False:' clean "$FXD/good/trigger_bodies_linted.sql"
lintm "a body statement leaves its DML in the file state" 'del dml_lines[nm_:]; del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' 'del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' clean "$FXD/good/body_dml_does_not_count.sql"
lintm "foreign_key_checks = 0 around ADD FOREIGN KEY is no longer exempt" '                else:
                    continue
        add("INTEGRITY-SWITCH-OFF"' '                else:
                    pass
        add("INTEGRITY-SWITCH-OFF"' clean "$FXD/good/fk_with_orphan_count.sql"
lintm "the exemption needs no restore to 1" 'ri = next((o_ for o_, n_ in switch_ons if o_ > si and n_ == nm), None)' 'ri = next((o_ for o_, n_ in switch_ons if n_ == nm), len(stmts))' INTEGRITY-SWITCH-OFF "$FXD/bad/fk_checks_off_never_restored.sql"
lintm "the exemption needs no orphan-count step" 'elif not any(o_ < si for o_ in orphan_idx):' 'elif False:' INTEGRITY-SWITCH-OFF "$FXD/bad/fk_checks_off_without_orphan_count.sql"
lintm "any statement between off and restore is allowed (INSERT)" 'bad_ = next((b_ for b_ in between if not only_fk_add(stmts[b_][2])), None)' 'bad_ = None' INTEGRITY-SWITCH-OFF "$FXD/bad/fk_off_insert_between.sql"
lintm "any statement between off and restore is allowed (DELETE)" 'bad_ = next((b_ for b_ in between if not only_fk_add(stmts[b_][2])), None)' 'bad_ = None' INTEGRITY-SWITCH-OFF "$FXD/bad/fk_off_delete_between.sql"
lintm "off and restore with nothing between is exempt" 'if not between:' 'if False:' INTEGRITY-SWITCH-OFF "$FXD/bad/fk_off_restored_without_add.sql"
lintm "ALGORITHM / LOCK clauses of the FK add are not accepted" 'or pw[:1] in (["ALGORITHM"], ["LOCK"]) for pw in parts)' 'for pw in parts)' clean "$FXD/good/fk_with_orphan_count.sql"
lintm "@@foreign_key_checks / SESSION / FALSE are not read as checks off" 'if any(nm_ == "foreign_key_checks" and switch_value(vt_) == "off" for nm_, vt_ in set_assignments(toks)):' 'if False:' clean "$FXD/good/fk_add_checks_off_spellings.sql"
# round 4: suppression scope in bodies, ROUTINE-RUNS-DDL, REPLACES-DEFINITION, FLUSH, system schemas, object kind by position, body state rollback, THEN matching, the no-token-skipped invariant
lintm "an allow in a body covers every statement of the definition" 'g = len(out)
            dd["starts"][id(stmt[0])] = g' 'g = hi
            dd["starts"][id(stmt[0])] = g' DROP-WITHOUT-ACK "$FXD/bad/sup_scope_inside_body.sql"
lintm "an allow above a definition covers the statements of its body" 'g = len(out)
            dd["starts"][id(stmt[0])] = g' 'g = hi
            dd["starts"][id(stmt[0])] = g' DROP-WITHOUT-ACK "$FXD/bad/sup_scope_above_definition.sql"
lintm "an allow in a body covers the next statement whatever sits between" 'tgt = dd["starts"].get(id(nt)) if nt is not None else None' 'tgt = next((g_ for g_, s_, e_ in dd["groups"] if s_ > ln), None)' DROP-WITHOUT-ACK "$FXD/bad/sup_before_inner_begin.sql"
lintm "a trailing allow in a body covers nothing" 'tgt = next((g_ for g_, s_, e_ in dd["groups"] if s_ <= ln <= e_), None)' 'tgt = None' clean "$FXD/good/sup_each_drop_has_its_allow.sql"
lintm "an own-line allow in a body covers nothing" 'tgt = dd["starts"].get(id(nt)) if nt is not None else None' 'tgt = None' clean "$FXD/good/sup_inside_handler.sql"
lintm "an allow before an inner BEGIN covers the statements inside it" 'if dd is not None:' 'if False:' DROP-WITHOUT-ACK "$FXD/bad/sup_before_inner_begin.sql"
lintm "DDL in a body raises nothing on the definition" 'if inbody[idx] and w0 in DDL_START' 'if False and w0 in DDL_START' ROUTINE-RUNS-DDL "$FXD/bad/routine_runs_ddl.sql"
lintm "a TEMPORARY table in a body counts as DDL" 'and ws[1:2] != ["TEMPORARY"] and ws[1:3] != ["TEMPORARY", "TABLE"]:' ':' clean "$FXD/good/temporary_table_in_body.sql"
lintm "CREATE OR REPLACE PROCEDURE is accepted" 'if ws[1:3] == ["OR", "REPLACE"]:' 'if False:' REPLACES-DEFINITION "$FXD/bad/create_or_replace_procedure.sql"
lintm "CREATE OR REPLACE VIEW is accepted" 'if ws[1:3] == ["OR", "REPLACE"]:' 'if False:' REPLACES-DEFINITION "$FXD/bad/create_or_replace_view.sql"
lintm "FLUSH TABLES is accepted" 'if w0 == "FLUSH" and ws[:2] != ["FLUSH", "PRIVILEGES"]:' 'if False:' UNRECOGNISED-STATEMENT "$FXD/bad/flush_tables.sql"
lintm "FLUSH in a body is accepted" 'if w0 == "FLUSH" and ws[:2] != ["FLUSH", "PRIVILEGES"]:' 'if False:' UNRECOGNISED-STATEMENT "$FXD/bad/flush_in_body.sql"
printf 'CREATE SQL SECURITY INVOKER VIEW v AS SELECT 1 FROM information_schema.tables;\n' > "$T/ss_is.sql"; printf 'CREATE SQL SECURITY INVOKER VIEW v AS SELECT 1 FROM `performance_schema`.threads;\n' > "$T/ss_ps.sql"; printf 'CREATE SQL SECURITY INVOKER VIEW v AS SELECT 1 FROM sys.version;\n' > "$T/ss_sys.sql"
lintm "mysql is not a system schema" 'SYSTEM_SCHEMAS = ("mysql", ' 'SYSTEM_SCHEMAS = ("mysql_", ' MYSQL-SCHEMA-READ "$FXD/bad/system_schema_read_view.sql"
lintm "information_schema is not a system schema" '"information_schema", "performance_schema", "sys")' '"information_schema_", "performance_schema", "sys")' SYSTEM-SCHEMA-READ "$T/ss_is.sql"
lintm "performance_schema is not a system schema" '"performance_schema", "sys")' '"performance_schema_", "sys")' SYSTEM-SCHEMA-READ "$T/ss_ps.sql"
lintm "sys is not a system schema" '"performance_schema", "sys")' '"performance_schema", "sys_")' SYSTEM-SCHEMA-READ "$T/ss_sys.sql"
DENY='if "mysql" in ss_:'; OLDLIST='if "mysql" in ss_ and (w0 in ("SELECT", "INSERT", "REPLACE", "UPDATE", "DELETE") or inbody[idx] or w0 == "CREATE"):'
lintm "naming mysql is accepted at top level" "$DENY" 'if False:' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_top.sql"
lintm "mysql in a view is only the suppressible rule" "$DENY" 'if "mysql" in ss_ and w0 != "CREATE":' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_view.sql"
lintm "mysql in a procedure body is only the suppressible rule" "$DENY" 'if "mysql" in ss_ and not inbody[idx]:' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_proc_body.sql"
lintm "mysql in a trigger body is only the suppressible rule" "$DENY" 'if "mysql" in ss_ and not inbody[idx]:' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_trigger_body.sql"
lintm "only a listed first word reads mysql (SET =)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_set_assign.sql"
lintm "only a listed first word reads mysql (SET :=)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_set_walrus.sql"
lintm "only a listed first word reads mysql (SHOW TABLES FROM)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_show_tables_from.sql"
lintm "only a listed first word reads mysql (DO)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_do.sql"
lintm "only a listed first word reads mysql (EXPLAIN)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_explain.sql"
lintm "only a listed first word reads mysql (TABLE)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_table_stmt.sql"
lintm "only a listed first word reads mysql (VALUES)" "$DENY" "$OLDLIST" MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_values_row.sql"
lintm "SHOW is not scanned for a bare schema name" 'if ws[:1] == ["SHOW"]:' 'if False:' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_show_tables_from.sql"
lintm "SHOW GRANTS is not account data" 'if ws[1:2] == ["GRANTS"] or' 'if ws[1:2] == ["GRANTS_"] or' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_show_grants.sql"
lintm "SHOW CREATE USER is not account data" 'ws[1:3] == ["CREATE", "USER"]:' 'ws[1:3] == ["CREATE", "USERS"]:' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_show_create_user.sql"
lintm "a system schema in a SET statement is accepted" 'elif ss_:' 'elif False:' SYSTEM-SCHEMA-READ "$FXD/bad/system_schema_read_set.sql"
lintm "a system schema in a view is accepted" 'elif ss_:' 'elif False:' SYSTEM-SCHEMA-READ "$FXD/bad/system_schema_read_view_is.sql"
lintm "a system schema in a body is accepted" 'elif ss_:' 'elif False:' SYSTEM-SCHEMA-READ "$FXD/bad/system_schema_read_in_body.sql"
lintm "a system schema at top level is accepted" 'elif ss_:' 'elif False:' SYSTEM-SCHEMA-READ "$FXD/bad/system_schema_read_top.sql"
lintm "a backticked mixed-case mysql schema is not read" 't_.text.lower() in SYSTEM_SCHEMAS' 't_.text in SYSTEM_SCHEMAS' MYSQL-SCHEMA-READ "$FXD/bad/mysql_schema_read_quoted_mixed_case.sql"
lintm "a mixed-case information_schema is not read" 't_.text.lower() in SYSTEM_SCHEMAS' 't_.text in SYSTEM_SCHEMAS' SYSTEM-SCHEMA-READ "$FXD/bad/system_schema_read_top.sql"
lintm "MYSQL-SCHEMA-READ can be suppressed" '"EVENT-REFUSED", "MYSQL-SCHEMA-READ")' '"EVENT-REFUSED")' BAD-SUPPRESSION "$FXD/bad/allow_mysql_schema_read.sql"
lintm "SYSTEM-SCHEMA-READ cannot be suppressed" '"EVENT-REFUSED", "MYSQL-SCHEMA-READ")' '"EVENT-REFUSED", "MYSQL-SCHEMA-READ", "SYSTEM-SCHEMA-READ")' clean "$FXD/good/system_schema_read_allowed.sql"
lintm "a routine named like an object kind is not a routine" 'return kind if kind in ROUTINE_KINDS else None' 'return kind if kind in ROUTINE_KINDS and not any(x in ("TABLE", "VIEW", "INDEX", "USER", "ROLE", "SERVER", "TEMPORARY") for x in words(toks[1:5])) else None' TRUNCATE-WITHOUT-ACK "$FXD/bad/object_kind_param_user.sql"
lintm "a routine named like an object kind is not a routine (event)" 'return kind if kind in ROUTINE_KINDS else None' 'return kind if kind in ROUTINE_KINDS and not any(x in ("TABLE", "VIEW", "INDEX", "USER", "ROLE", "SERVER", "TEMPORARY") for x in words(toks[1:5])) else None' EVENT-REFUSED "$FXD/bad/object_kind_event_role.sql"
lintm "DEFINER = account is not skipped to find the kind" 'if w == "DEFINER": k = _account_end(toks, k)' 'if False: k = _account_end(toks, k)' DROP-WITHOUT-ACK "$FXD/bad/object_kind_definer_server.sql"
lintm "OR REPLACE is not skipped to find the kind" 'if up(0) == "CREATE" and up(1) == "OR" and up(2) == "REPLACE": k = 3' 'if False: k = 3' DROP-WITHOUT-ACK "$FXD/bad/object_kind_replace_view.sql"
lintm "an orphan count in a body satisfies the FK-checks exemption" 'del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' 'del orphan_steps[no_:]; created.clear(); created.update(cr_); snap = None' INTEGRITY-SWITCH-OFF "$FXD/bad/orphan_count_in_body_licenses_fk_off.sql"
lintm "an orphan count in a body satisfies FK-ADD-UNVALIDATED" 'del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' 'del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' FK-ADD-UNVALIDATED "$FXD/bad/orphan_count_in_body_licenses_fk_off.sql"
lintm "a lock_wait_timeout set in a body satisfies a top-level DDL" 'file-level state
            saw_ddl_existing, first_existing_ddl, in_tx, nd_, nm_, lock_set_line,' 'file-level state
            saw_ddl_existing, first_existing_ddl, in_tx, nd_, nm_, _ls,' DDL-NO-LOCK-WAIT-TIMEOUT "$FXD/bad/lock_wait_in_body_licenses_ddl.sql"
lintm "a table created in a body counts as created in the file" 'created.clear(); created.update(cr_); snap = None' 'snap = None' DDL-NO-LOCK-WAIT-TIMEOUT "$FXD/bad/created_in_body_is_not_new.sql"
lintm "a transaction opened in a body leaks into the file" 'file-level state
            saw_ddl_existing, first_existing_ddl, in_tx,' 'file-level state
            saw_ddl_existing, first_existing_ddl, _it,' clean "$FXD/good/body_transaction_does_not_leak.sql"
lintm "foreign_key_checks = 0 in a body leaks into the file" 'nd_, nm_, lock_set_line, fk_off, cr_, no_, ni_ = snap
            del ddl_lines[nd_:]; del dml_lines[nm_:]; del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' 'nd_, nm_, lock_set_line, _fo, cr_, no_, ni_ = snap
            del ddl_lines[nd_:]; del dml_lines[nm_:]; del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None' FK-ADD-COPIES "$FXD/bad/fk_off_in_body_leaks.sql"
lintm "a THEN inside a CASE expression ends the condition" 'if u == "CASE": c += 1' 'if False: c += 1' DROP-WITHOUT-ACK "$FXD/bad/then_in_case_expression_unparenthesised.sql"
lintm "a CASE ... END is never closed when counting" 'elif u == "END" and c > 0: c -= 1' 'elif False: c -= 1' DROP-WITHOUT-ACK "$FXD/bad/then_in_case_expression_unparenthesised.sql"
lintm "the nested CASE of a WHEN condition is not counted" 'if u == "CASE": c += 1' 'if False: c += 1' TRUNCATE-WITHOUT-ACK "$FXD/bad/then_in_nested_case_when_unparenthesised.sql"
lintm "parentheses are not counted when looking for THEN" 'd = c = 0
    for k in range(start, len(toks)):
        t = toks[k]
        if t.kind == "op" and t.text == "(": d += 1' 'd = c = 0
    for k in range(start, len(toks)):
        t = toks[k]
        if False: d += 1' DROP-WITHOUT-ACK "$FXD/bad/then_in_case_expression_if.sql"
lintm "the search for THEN starts at the CASE itself" '_top(p, "THEN", 1)' '_top(p, "THEN", 0)' clean "$FXD/good/routine_bodies_clean.sql"
lintm "a THEN inside a CASE is taken at CASE depth > 0" 'if u == word and c == 0: return k' 'if u == word: return k' DROP-WITHOUT-ACK "$FXD/bad/then_in_case_expression_unparenthesised.sql"
lintm "a token consumed by IF ... THEN is not accounted for (the no-token-skipped invariant)" '_top(p, "THEN", 1)
            if k is None: stmt = p; break
            cons += p[:k + 1]; p = p[k + 1:]; continue' '_top(p, "THEN", 1)
            if k is None: stmt = p; break
            cons += p[:k]; p = p[k + 1:]; continue' TRUNCATE-WITHOUT-ACK "$FXD/bad/routine_body_truncate_in_if.sql"
lintm "a client command word is not refused" 'if w0.lower() in CLIENT_WORDS:' 'if False:' CLIENT-COMMAND "$FXD/bad/use_swallows_the_drop.sql"
[ -z "$CNT" ] || { echo "would run: $((n + 2)) ok"; exit 0; }   # control + every mut / assembled / static / agreement / repo.yaml case + the count-hook case
wait
# ---- run every mutated copy through the check in two batch processes, then judge each one ----
man=0; [ "${#MF[@]}" -gt 0 ] && man=1
: > "$T/b1.lst"; : > "$T/b2.lst"; k=0
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; k=$((k+1)); printf '%s\t%s\t%s\n' "$T/m$id" "$man" "$(<"$jf")" >> "$T/b$((k%2+1)).lst"
done
for h in 1 2; do bash "$CHECK" --batch "$T/b$h.lst" > "$T/b$h.out" 2>&1 & done
wait
cat "$T/b1.out" "$T/b2.out" | awk -v T="$T" '/^### /{ if (f != "") close(f); id=$2; sub(/.*\/m/, "", id); f=T "/out." id; print $3 > (T "/rc." id); close(T "/rc." id); next } { if (f != "") print >> f }'
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; rule=$(<"$jf"); rc=$(cat "$T/rc.$id" 2>/dev/null || echo missing); o=$(cat "$T/out.$id" 2>/dev/null || true)
  if [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -q "^FAIL $rule:" <<<"$o"; then echo "RED  $rule"; : > "$T/r.$id.ok"; else echo "FAIL $rule: stayed green or wrong rule [$(head -c 160 "$T/cmd.$id")]: $(grep -m1 '^FAIL' <<<"$o")"; : > "$T/r.$id.bad"; fi
  [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -q "^FAIL $rule:" <<<"$o" && echo "MUTATION-RED: $rule"
done

if [ -z "$(find "$MOD" \( -name __pycache__ -o -name '*.pyc' \))" ]; then : > "$T/r.$PYC_N.ok"; echo "RED  suite: no __pycache__ or *.pyc anywhere under the module tree after every entry point ran"; else : > "$T/r.$PYC_N.bad"; echo "FAIL suite: the suite wrote bytecode into the tree: $(find "$MOD" \( -name __pycache__ -o -name '*.pyc' \) | head -n 3 | tr '\n' ' ')"; fi
ok=$(find "$T" -maxdepth 1 -name 'r.*.ok' | wc -l | tr -d ' '); bad=$(find "$T" -maxdepth 1 -name 'r.*.bad' | wc -l | tr -d ' ')
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run reported, itself included
_hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
if [ "$_hook" = "$((ok + bad + 1))" ]; then ok=$((ok+1)); echo "PASS selftest-count: the count hook equals this run, every case reported once"
else bad=$((bad+1)); echo "FAIL selftest-count: hook says '$_hook', this run reported $((ok + bad))"; fi
echo "$ok ok, $bad failed"
[ "$bad" = 0 ] && [ "$ok" = $((n+2)) ]
