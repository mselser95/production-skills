#!/usr/bin/env bash
# mysql-live.sh - NOT in the hermetic selftest. Brings the module up for real (one MariaDB node, TLS required), then proves:
# server options, least-privilege accounts (allowed AND denied), a login with a password made of & ' \ $ space and ", constraints,
# the migration runner (applies, is idempotent, REFUSES a gap, a changed file, a two-statement file, a dirty ledger; two migrators
# at once apply each file once), the plan gate (passes the workload, FAILS an unindexed query), TLS refusal of a plaintext client,
# a HOT physical backup restored into a second throwaway server plus a logical dump restored into it (counts and CHECKSUM TABLE
# compared), and that the exporter exposes every name in required-metrics.txt.
# Needs docker and the pinned images only. Prints `PASS|FAIL <what>`; exit 1 on any FAIL.
# It owns ONE compose project (LIVE_PROJECT, default unique per run) plus the container and volume `<project>-restore`, and
# removes only those on exit.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MY=$HERE/../mysql
IMGREF=$(awk -F' = ' '$1=="mariadb.image"{i=$2} $1=="mariadb.tag"{t=$2} $1=="mariadb.digest"{d=$2} END{print i ":" t "@" d}' "$MY/image.lock")
CI_IMG=${CI_IMAGE:-ps-ci:26.04}
P=${LIVE_PROJECT:-mysqllive$$-$RANDOM}
W=$(mktemp -d "${TMPDIR:-/tmp}/mysql-live.XXXXXX"); S=$W/secrets
FAILS=0
cleanup() {
  # shellcheck source=/dev/null
  (cd "$W/mysql" 2>/dev/null && . ./bootstrap/lib.sh && MYSQL_SECRETS_DIR=$S dc "$P" --obs --profile backup down -v --remove-orphans >/dev/null 2>&1) || true
  docker rm -f "$P-restore" >/dev/null 2>&1 || true
  docker volume rm "$P-restore" >/dev/null 2>&1 || true
  rm -rf "$W"
}
trap cleanup EXIT
ok()   { echo "PASS $1"; }
bad()  { echo "FAIL $1"; FAILS=$((FAILS+1)); }
want() { # want DESC EXPECTED_SUBSTRING ACTUAL   (an EMPTY expectation means: the output must hold no ERROR)
  if [ -z "$2" ]; then case "$3" in *ERROR*) bad "$1 (got '$(printf %s "$3" | tail -n 2 | tr '\n' ' ' | cut -c1-200)')";; *) ok "$1";; esac; return; fi
  case "$3" in *"$2"*) ok "$1";; *) bad "$1 (wanted '$2', got '$(printf %s "$3" | tail -n 3 | tr '\n' ' ' | cut -c1-220)')";; esac
}
pwf() { case $1 in app_migrator) echo mysql_migrator_password;; app_ledger) echo mysql_ledger_password;; *) echo "mysql_$1_password";; esac; }
C=""
# ocnf CONTAINER ACCOUNT SECRETFILE: a 0600 option file /tmp/oc-ACCOUNT.cnf inside the container, (rewritten per call: a restart empties the tmpfs)
# with the password on the exec's STDIN (printf is a builtin: no argv, no environment, nothing in `docker inspect`). The clients
# read it with --defaults-extra-file, the way the module's own scripts do.
ocnf() { printf '[client]\npassword="%s"\n' "$(cat "$3")" | docker exec -i "$1" sh -c "umask 077; cat > /tmp/oc-$2.cnf"; }
# msql USER [client args...]: SQL on stdin, over TCP+TLS inside the server container (verifies the certificate).
msql() { local u=$1; shift
  ocnf "$C" "$u" "$S/$(pwf "$u")"
  docker exec -i "$C" mariadb --defaults-extra-file="/tmp/oc-$u.cnf" --protocol=tcp -hlocalhost --ssl-ca=/run/secrets/mysql_ca --ssl-verify-server-cert -u"$u" "$@" 2>&1 || true; }
q() { local u=$1 sql=$2; shift 2; msql "$u" -N -B "$@" <<<"$sql"; }
rootq() { local c=$1; shift; ocnf "$c" root "$S/mysql_root_password"; docker exec -i "$c" mariadb --defaults-extra-file=/tmp/oc-root.cnf --protocol=socket -uroot -N -B "$@" 2>&1 || true; }
mig() { DC run --rm -v "$1:/migrations:ro" --entrypoint bash bootstrap /bootstrap/migrate.sh 2>&1 || true; }

mkdir -p "$S" "$W/mysql"
cp -R "$MY/." "$W/mysql/"
find "$W/mysql/secrets" -mindepth 1 ! -name '.gitignore' ! -name 'README.md' -delete
docker run --rm --init --cpus 1 --memory 512m -u "$(id -u):$(id -g)" -v "$S:/out" -v "$MY/bootstrap:/b:ro" --entrypoint bash "$CI_IMG" /b/tls-init.sh /out >/dev/null || { bad "tls-init"; exit 1; }
# tls-init leaves 0700/0400 (owner: you); Docker Desktop lets the container user read them, on Linux chown them (README, Secrets)
cd "$W/mysql"
# every compose call goes through lib.sh dc: explicit -f files, no implicit .env, no COMPOSE_* from the caller
# shellcheck source=/dev/null
. ./bootstrap/lib.sh
DC() { dc "$P" --obs --profile backup "$@"; }
export MYSQL_SECRETS_DIR=$S
mkdir -p "$W/backups"; export BACKUP_HOST_DIR=$W/backups

# the wrapper is immune to a hostile .env, a compose.override.yml and COMPOSE_* in the caller's environment: `config` output is unchanged
c0=$(DC config 2>&1)
printf 'COMPOSE_FILE=evil.yml\nMYSQL_SECRETS_DIR=/tmp/evil\nBACKUP_HOST_DIR=/tmp/evil\n' > .env
printf 'services:\n  mysql:\n    privileged: true\n' > compose.override.yml
c1=$(COMPOSE_FILE=evil.yml COMPOSE_PROFILES=evil COMPOSE_PROJECT_NAME=evil DC config 2>&1)
rm -f .env compose.override.yml
if [ -n "$c0" ] && [ "$c0" = "$c1" ] && ! grep -q 'privileged' <<<"$c1"; then ok "compose wrapper ignores a hostile .env, an override file and COMPOSE_* variables"; else bad "compose wrapper changed under a hostile environment"; fi
t0=$SECONDS
if DC up -d --wait --wait-timeout 180 mysql >"$W/up.log" 2>&1; then ok "server healthy"; else
  bad "server healthy after $((SECONDS-t0))s"
  # evidence for a flake: compose's own message, every container's state, the health log and the server log
  { echo "--- compose up:"; tail -n 20 "$W/up.log"; echo "--- ps -a:"; DC ps -a 2>&1
    cid=$(DC ps -a -q mysql)
    echo "--- state:"; docker inspect -f '{{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}} err={{.State.Error}} started={{.State.StartedAt}} finished={{.State.FinishedAt}}' "$cid" 2>&1 | cut -c1-400
    echo "--- health log (last 3):"; docker inspect -f '{{range .State.Health.Log}}{{.ExitCode}} {{.Output}}{{"\n"}}{{end}}' "$cid" 2>&1 | tail -n 12 | cut -c1-400
    echo "--- logs:"; DC logs --tail 50 mysql 2>&1; } | tail -n 90
  exit 1
fi
C=$(DC ps -q mysql)
if b=$(DC run --rm bootstrap 2>&1); then ok "bootstrap (accounts + migrations) exits 0"; else bad "bootstrap"; echo "$b" | tail -n 30; exit 1; fi
want "migrations applied" "migrate: 5 applied, 5 total" "$b"
b2=$(DC run --rm bootstrap 2>&1) || true
want "second bootstrap is idempotent" "migrate: 0 applied, 5 total" "$b2"

# --- a password full of shell and SQL metacharacters must log in exactly --------------------------
ODD="a&b'c\\d\$e f\"g"
for r in app_rw migrator; do chmod u+w "$S/mysql_${r}_password"; printf '%s' "$ODD" > "$S/mysql_${r}_password"; chmod 0400 "$S/mysql_${r}_password"; done
b3=$(DC run --rm bootstrap 2>&1) || true
want "bootstrap with odd passwords (migrator logs in through the option file)" "migrate: 0 applied, 5 total" "$b3"
want "app_rw logs in with the exact odd password" "odd-ok" "$(q app_rw "SELECT 'odd-ok'")"
want "app_migrator logs in with the exact odd password" "odd-ok" "$(q app_migrator "SELECT 'odd-ok'")"

# --- server options ------------------------------------------------------------------------------
# every row of conf/settings.table with a live expectation is read back from the RUNNING server (the same table the hermetic check enforces)
vars=(); exps=()
while IFS='|' read -r opt _req _rx var live; do
  case $opt in ''|\#*) continue;; esac
  [ "$live" != "-" ] || continue
  [ "$var" != "=" ] || var=$opt
  vars+=("$var"); exps+=("$live")
done < <(tr -d ' ' < "$MY/conf/settings.table")
sel=""; for x in ${vars[@]+"${vars[@]}"}; do sel+="${sel:+, }@@global.$x"; done
IFS=$'\t' read -r -a got <<<"$(q app_ro "SELECT $sel")"
if [ "${#got[@]}" -ne "${#vars[@]}" ]; then bad "settings.table read-back returned ${#got[@]} values for ${#vars[@]} variables: $(printf %s "${got[*]}" | cut -c1-200)"; else
  for i in "${!vars[@]}"; do
    case ${exps[$i]} in
      eq:*) if [ "${got[$i]}" = "${exps[$i]#eq:}" ]; then ok "setting ${vars[$i]} = ${got[$i]}"; else bad "setting ${vars[$i]}: wanted '${exps[$i]#eq:}', server says '${got[$i]}'"; fi;;
      has:*) case ${got[$i]} in *"${exps[$i]#has:}"*) ok "setting ${vars[$i]} has ${exps[$i]#has:}";; *) bad "setting ${vars[$i]}: wanted '${exps[$i]#has:}' in '${got[$i]}'";; esac;;
    esac
  done
fi
want "bare utf8mb4 maps to the deterministic collation" "utf8mb4=utf8mb4_unicode_ci" "$(q app_ro 'SELECT @@character_set_collations')"
want "every table has the explicit collation" $'3' "$(q app_ro "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='app' AND table_name IN ('customers','orders','order_items') AND table_collation='utf8mb4_unicode_ci'")"
want "snapshot isolation is on (CLIENT.md: retry 1020)" $'1\t0' "$(q app_ro 'SELECT @@innodb_snapshot_isolation, @@innodb_rollback_on_timeout')"
want "secure_file_priv is pinned" "/var/lib/mysql-files" "$(q app_ro 'SELECT @@secure_file_priv')"
want "root cannot write a file either" "secure" "$(rootq "$C" -e "SELECT 1 INTO OUTFILE '/tmp/live.out'")"
want "slow log is on the capped tmpfs" "tmpfs" "$(docker exec "$C" sh -c 'df -T /var/log/mysql | tail -n 1')"
want "strict sql_mode" "STRICT_ALL_TABLES" "$(q app_ro 'SELECT @@sql_mode')"
want "TLS in use" "TLS" "$(q app_ro "SHOW SESSION STATUS LIKE 'Ssl_version'")"
want "server version is MariaDB" "MariaDB" "$(q app_ro 'SELECT VERSION()')"

# --- TLS and root are closed -------------------------------------------------------------------
ocnf "$C" app_ro "$S/mysql_app_ro_password"
o=$(docker exec -i "$C" mariadb --defaults-extra-file=/tmp/oc-app_ro.cnf --protocol=tcp -hlocalhost --skip-ssl -uapp_ro -e 'SELECT 1' 2>&1 || true)
want "plaintext TCP client is refused" "ERROR" "$o"
# shellcheck disable=SC2016  # the single-quoted script runs inside the container
o=$(DC run --rm --entrypoint bash bootstrap -c '. /bootstrap/lib.sh; c=$(mktemp "${TMPDIR:-/tmp}/mycnf.XXXXXX"); mk_cnf "$c" root /run/secrets/mysql_root_password tcp; mariadb --defaults-extra-file="$c" --protocol=tcp -e "SELECT 1"' 2>&1 || true)
want "root over the network is refused" "ERROR" "$o"
o=$(rootq "$C" -e "SELECT COUNT(*) FROM mysql.user WHERE user='' OR (user='root' AND host NOT IN ('localhost','127.0.0.1','::1'))")
want "no anonymous account and no remote root" "0" "$o"

# --- privileges: allowed and denied ----------------------------------------------------------
want "app_ro: SELECT allowed" "0" "$(q app_ro 'SELECT COUNT(*) FROM app.customers' )"
want "app_ro: INSERT denied" "denied" "$(q app_ro "INSERT INTO app.customers (email, name) VALUES ('x@example.test','x')")"
want "app_rw: INSERT allowed" "" "$(q app_rw "INSERT INTO app.customers (email, name) VALUES ('first@example.test','First')")"
want "app_rw: CREATE TABLE denied" "denied" "$(q app_rw 'CREATE TABLE app.t_rw (a INT)')"
want "app_rw: mysql.user unreadable" "denied" "$(q app_rw 'SELECT user FROM mysql.user')"
want "app_rw: FILE privilege absent" "denied" "$(q app_rw "SELECT 1 INTO OUTFILE '/tmp/b10.out'")"
want "app_migrator: GRANT denied" "denied" "$(q app_migrator "GRANT SELECT ON *.* TO 'app_ro'@'%'")"
want "app_migrator: mysql.user unreadable" "denied" "$(q app_migrator 'SELECT user FROM mysql.user')"
want "app_migrator: DDL on app allowed" "" "$(q app_migrator 'CREATE TABLE app.t_tmp (a INT NOT NULL PRIMARY KEY); DROP TABLE app.t_tmp')"
want "app_migrator: other schema denied" "denied" "$(q app_migrator 'CREATE DATABASE other')"
want "monitor: app data denied" "denied" "$(q monitor 'SELECT COUNT(*) FROM app.orders')"
want "monitor: performance_schema readable" "" "$(q monitor 'SELECT COUNT(*) FROM performance_schema.global_status')"
g=$(rootq "$C" -e "SHOW GRANTS FOR 'app_rw'@'%'; SHOW GRANTS FOR 'app_ro'@'%'; SHOW GRANTS FOR 'app_migrator'@'%'; SHOW GRANTS FOR 'app_ledger'@'%'; SHOW GRANTS FOR 'monitor'@'%'; SHOW GRANTS FOR 'backup'@'localhost'")
case "$g" in *"GRANT OPTION"*|*"ALL PRIVILEGES"*|*" SUPER"*|*" FILE"*) bad "no account has GRANT OPTION/ALL/SUPER/FILE ($(printf %s "$g" | tr '\n' ' ' | cut -c1-300))";; *) ok "no account has GRANT OPTION/ALL/SUPER/FILE";; esac

# --- constraints -----------------------------------------------------------------------------
want "CHECK rejects a bad status" "CONSTRAINT" "$(q app_rw "INSERT INTO app.orders (customer_id, status, currency, total) VALUES (1,'bogus','EUR',1)")"
want "CHECK rejects a negative total" "CONSTRAINT" "$(q app_rw "INSERT INTO app.orders (customer_id, status, currency, total) VALUES (1,'paid','EUR',-1)")"
want "FK rejects an orphan order" "foreign key" "$(q app_rw "INSERT INTO app.orders (customer_id, status, currency, total) VALUES (999999,'paid','EUR',1)")"
want "strict mode rejects an oversize value" "Data too long" "$(q app_rw "INSERT INTO app.customers (email, name) VALUES ('long@example.test', REPEAT('x', 300))")"

# --- migration runner refusals -----------------------------------------------------------------
mkdir -p "$W/gap" "$W/tamper" "$W/two"
cp "$MY"/migrations/*.sql "$W/gap/"; cp "$MY"/migrations/*.sql "$W/tamper/"; cp "$MY"/migrations/*.sql "$W/two/"
mv "$W/gap/0005_idx_orders_status_created.sql" "$W/gap/0006_idx_orders_status_created.sql"
printf '\n-- edited after apply\n' >> "$W/tamper/0001_customers.sql"
printf 'SELECT 1;\nSELECT 2;\n' > "$W/two/0006_two.sql"
chmod -R u=rwX,go= "$W/gap" "$W/tamper" "$W/two"
want "runner refuses a gap" "REFUSE: gap" "$(mig "$W/gap")"
want "runner refuses a changed applied file" "REFUSE: checksum" "$(mig "$W/tamper")"
want "runner refuses a two-statement file" "REFUSE: statements" "$(mig "$W/two")"
want "ledger holds all five versions applied" "5" "$(rootq "$C" -e "SELECT COUNT(*) FROM app_meta.schema_migrations WHERE state='applied'")"
# the ledger is protected by the SERVER: no account that runs migration SQL (or app code) can touch it
for u in app_migrator app_rw app_ro; do
  want "$u: ledger unreadable" "denied" "$(q $u "SELECT * FROM app_meta.schema_migrations")"
  want "$u: ledger cannot be forged" "denied" "$(q $u "INSERT INTO app_meta.schema_migrations (version,name,checksum,state) VALUES (99,'x','y','applied')")"
done
want "app_migrator: ledger cannot be dropped" "denied" "$(q app_migrator "DROP TABLE app_meta.schema_migrations")"
want "app_migrator: ledger schema cannot be dropped" "denied" "$(q app_migrator "DROP DATABASE app_meta")"
want "app_ledger: reads the ledger" "applied" "$(q app_ledger "SELECT state FROM app_meta.schema_migrations LIMIT 1")"
want "app_ledger: cannot delete ledger rows" "denied" "$(q app_ledger "DELETE FROM app_meta.schema_migrations")"
want "app_ledger: cannot drop the ledger" "denied" "$(q app_ledger "DROP TABLE app_meta.schema_migrations")"
want "app_ledger: cannot read app data" "denied" "$(q app_ledger "SELECT * FROM app.customers")"
want "app_ledger: cannot create tables" "denied" "$(q app_ledger "CREATE TABLE app.t_x (a INT)")"

# --- plan gate ---------------------------------------------------------------------------------
q app_rw "INSERT INTO app.customers (email, name) SELECT CONCAT('u', seq, '@example.test'), CONCAT('User ', seq) FROM seq_1_to_1000;
INSERT INTO app.orders (customer_id, status, currency, total, created_at) SELECT 1 + (seq % 1000), ELT(1 + seq % 10, 'pending','paid','paid','paid','shipped','shipped','shipped','shipped','cancelled','paid'), 'EUR', 5 + seq % 500, UTC_TIMESTAMP(6) - INTERVAL seq MINUTE FROM seq_1_to_20000;
INSERT INTO app.order_items (order_id, line_no, sku, qty, unit_price) SELECT (SELECT MIN(id) FROM app.orders) + ((seq - 1) % 20000), 1 + ((seq - 1) DIV 20000), CONCAT('sku-', seq % 500), 1 + seq % 5, 9.99 FROM seq_1_to_60000;
ANALYZE TABLE app.customers, app.orders, app.order_items;" app > "$W/seed.out"
if grep -q 'ERROR' "$W/seed.out"; then bad "seed data loads ($(grep ERROR "$W/seed.out" | head -n 1 | cut -c1-200))"; else ok "seed data loads"; fi
ocnf "$C" app_ro "$S/mysql_app_ro_password"
SQLCMD="docker exec -i $C mariadb --defaults-extra-file=/tmp/oc-app_ro.cnf --protocol=tcp -hlocalhost --ssl-ca=/run/secrets/mysql_ca --ssl-verify-server-cert -uapp_ro -N -B -r app"
if o=$(python3 -I "$MY/gates/plan_check.py" "$MY/queries" "$MY/gates/expect" --sql-cmd "$SQLCMD" 2>&1); then ok "plan gate passes the workload"; else bad "plan gate passes the workload"; fi
printf '%s\n' "    ${o//$'\n'/$'\n'    }"
if o=$(python3 -I "$MY/gates/plan_check.py" "$MY/gates/negative" "$MY/gates/negative" --sql-cmd "$SQLCMD" 2>&1); then bad "plan gate must FAIL an unindexed query"; else ok "plan gate fails an unindexed query"; fi
want "negative control names the cause" "FAIL unindexed_total" "$o"

# --- backup / restore drill --------------------------------------------------------------------
sums() { rootq "$1" -e "SELECT COUNT(*) FROM $2.customers; SELECT COUNT(*) FROM $2.orders; SELECT COUNT(*) FROM $2.order_items; CHECKSUM TABLE $2.customers, $2.orders, $2.order_items" | sed "s/$2\\./app./"; }
want_before=$(sums "$C" app)
want "source has data" "1001" "$want_before"
bo=$(DC run --rm backup 2>&1) || true
want "hot backup (server stays up) ran and was prepared" "backup ready in /backup/full" "$bo"
docker volume create "$P-restore" >/dev/null
cb=$(docker run --rm -u 999:999 --cpus 1 --memory 1g -v "$W/backups:/backup:ro" -v "$P-restore:/var/lib/mysql" -v "$MY/conf/10-hardening.cnf:/etc/mysql/conf.d/10-hardening.cnf:ro" --entrypoint mariadb-backup "$IMGREF" --copy-back --target-dir=/backup/full --datadir=/var/lib/mysql 2>&1 || true)
want "copy-back into an empty volume" "completed OK" "$cb"
docker run -d --name "$P-restore" -u 999:999 --cpus 1 --memory 1g --pids-limit 800 --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp --tmpfs /run/mysqld:uid=999,gid=999,mode=0755 --tmpfs /var/log/mysql:uid=999,gid=999,mode=0750 --tmpfs /var/lib/mysql-files:size=1m,uid=999,gid=999,mode=0750 \
  -v "$P-restore:/var/lib/mysql" -v "$MY/conf/10-hardening.cnf:/etc/mysql/conf.d/10-hardening.cnf:ro" \
  -v "$S/mysql_ca:/run/secrets/mysql_ca:ro" -v "$S/mysql_server_cert:/run/secrets/mysql_server_cert:ro" -v "$S/mysql_server_key:/run/secrets/mysql_server_key:ro" \
  "$IMGREF" >/dev/null
R=$P-restore
for _ in $(seq 1 60); do
  case $(rootq "$R" -e 'SELECT 1') in 1) break;; esac
  sleep 1
done
if [ "$(docker inspect -f '{{.State.Running}}' "$R" 2>/dev/null)" != true ]; then bad "restored server is not running: $(docker logs --tail 8 "$R" 2>&1 | tr '\n' ' ' | cut -c1-500)"; fi
after=$(sums "$R" app)
if [ "$want_before" = "$after" ]; then ok "restored server: row counts and CHECKSUM TABLE equal the source"; else bad "restored server differs: before=[$(echo "$want_before" | tr '\n' ' ')] after=[$(echo "$after" | tr '\n' ' ' | cut -c1-200)]"; fi
ocnf "$C" root "$S/mysql_root_password"
docker exec "$C" mariadb-dump --defaults-extra-file=/tmp/oc-root.cnf --protocol=socket -uroot --single-transaction --routines --events --triggers app > "$W/app.sql" 2>"$W/dump.err" || true
if [ -s "$W/app.sql" ]; then ok "mariadb-dump --single-transaction wrote a dump"; else bad "mariadb-dump: $(head -c 200 "$W/dump.err")"; fi
rootq "$R" -e "CREATE DATABASE app_logical CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci" >/dev/null
ocnf "$R" root "$S/mysql_root_password"
lo=$(docker exec -i "$R" mariadb --defaults-extra-file=/tmp/oc-root.cnf --protocol=socket -uroot app_logical < "$W/app.sql" 2>&1 || true)
case "$lo" in *ERROR*|*rror\ response*) bad "logical restore ($(printf %s "$lo" | head -c 200))";; *) ok "logical restore loads";; esac
logical=$(sums "$R" app_logical)
if [ "$want_before" = "$logical" ]; then ok "logical restore: row counts and CHECKSUM TABLE equal the source"; else bad "logical restore differs: [$(echo "$logical" | tr '\n' ' ' | cut -c1-200)]"; fi
docker rm -f "$R" >/dev/null 2>&1 || true; docker volume rm "$R" >/dev/null 2>&1 || true
want "restore drill left nothing behind" "" "$(docker ps -a --filter "name=$R" -q; docker volume ls --filter "name=$R" -q)"

# --- migrations under failure and concurrency ------------------------------------------------------
mkdir -p "$W/dirty" "$W/fixed"
cp "$MY"/migrations/*.sql "$W/dirty/"; cp "$MY"/migrations/*.sql "$W/fixed/"
printf 'CREATE INDEX IF NOT EXISTS idx_bad ON orders (no_such_column);\n' > "$W/dirty/0006_bad.sql"
printf 'CREATE INDEX IF NOT EXISTS idx_customers_name ON customers (name);\n' > "$W/fixed/0006_idx_customers_name.sql"
chmod -R u=rwX,go= "$W/dirty" "$W/fixed"
want "a failing migration says it failed" "REFUSE: failed: 0006_bad.sql" "$(mig "$W/dirty")"
want "the next run stops on the dirty ledger, naming the file" "REFUSE: DIRTY: 0006_bad.sql" "$(mig "$W/dirty")"
rootq "$C" -e "DELETE FROM app_meta.schema_migrations WHERE version = 6" >/dev/null
( mig "$W/fixed" > "$W/m1.out" 2>&1; echo "rc=$?" >> "$W/m1.out" ) &
( mig "$W/fixed" > "$W/m2.out" 2>&1; echo "rc=$?" >> "$W/m2.out" ) &
wait
cat "$W/m1.out" "$W/m2.out" > "$W/mboth.out"
want "two migrators at once: both exit 0" "rc=0" "$(grep -c 'rc=0' "$W/mboth.out" | sed 's/^2$/rc=0/')"
n_applied=$(grep -c '^applied 0006' "$W/mboth.out" || true)
if [ "$n_applied" = 1 ]; then ok "two migrators at once: version 6 applied exactly once"; else bad "two migrators: 0006 applied $n_applied times: $(head -c 300 "$W/mboth.out")"; fi
want "ledger has six applied rows" "6" "$(rootq "$C" -e "SELECT COUNT(*) FROM app_meta.schema_migrations WHERE state='applied'")"
# a second migrator while the lock is held: bounded wait, explicit outcome, exit 75, nothing applied
( rootq "$C" -e "SELECT GET_LOCK('schema_migrations', 5); SELECT SLEEP(12)" >/dev/null ) &
holder=$!
sleep 3
o=$(DC run --rm -e MIGRATE_LOCK_WAIT=2 -v "$W/fixed:/migrations:ro" --entrypoint bash bootstrap -c 'bash /bootstrap/migrate.sh; echo "rc=$?"' 2>&1 || true)
want "second migrator while the lock is held: explicit outcome" "another migration is running (waited 2s; lock held by connection " "$o"
want "second migrator while the lock is held: exit 75" "rc=75" "$o"
wait "$holder" || true
want "after the lock is released the migrator runs again" "migrate: 0 applied, 6 total" "$(mig "$W/fixed")"

# --- exporter ----------------------------------------------------------------------------------
if ! DC up -d --wait exporter >"$W/exporter-up.log" 2>&1; then bad "exporter starts: $(tail -n 5 "$W/exporter-up.log" | tr "\n" " " | cut -c1-400)"; fi
body=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  body=$(docker run --rm --network "${P}_default" --cpus 0.5 --user 1000:1000 --memory 128m "$CI_IMG" curl -s --max-time 5 http://exporter:9104/metrics 2>/dev/null || true)
  grep -q '^mysql_up 1' <<<"$body" && break
  sleep 2
done
want "exporter reports mysql_up 1" "mysql_up 1" "$body"
while read -r name _; do
  if [ -z "$name" ] || [ "${name#\#}" != "$name" ]; then continue; fi
  if grep -q "^$name\b" <<<"$body"; then ok "metric $name present"; else bad "metric $name absent"; fi
done < "$MY/observability/required-metrics.txt"

echo "mysql-live: $FAILS failure(s)"
[ "$FAILS" = 0 ]
