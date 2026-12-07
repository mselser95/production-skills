#!/usr/bin/env bash
# migrate.sh - forward-only migration runner. Applies MIGRATIONS_DIR/NNNN_name.sql in order. The migration statement runs as
# app_migrator; the ledger (app_meta.schema_migrations: version, name, sha256 checksum, state) is written by a DIFFERENT
# account, app_ledger, whose only privilege is SELECT/INSERT/UPDATE on that table. A migration can therefore not forge,
# edit or drop the ledger: the server refuses it. Both connect over TCP+TLS with the server certificate verified.
# WHAT A FILE MAY BE: exactly ONE SQL statement, idempotent (CREATE ... IF NOT EXISTS, DROP ... IF EXISTS). DDL
# commits implicitly in MariaDB, so a migration is never atomic; one statement per file makes "half done" mean "not
# done" and IF [NOT] EXISTS makes the re-run safe. The runner counts `;` after removing full-line comments: a `;`
# inside a string literal, a DELIMITER line or a second statement is REFUSED, not guessed at.
# It REFUSES (exit 1) on: a file that is not NNNN_snake.sql, a duplicate number, a gap, a file that is not exactly
# one statement, an applied version whose file is missing or changed, a new file numbered below an applied one, and
# a DIRTY ledger (a version left 'started': read the message, it says what to do).
# LOCK: a session lock (GET_LOCK) is held for the whole run, so two migrators run one after the other. A second migrator
# waits MIGRATE_LOCK_WAIT seconds (default 60). If the first is still running after that it exits 75 with
# "REFUSE: lock: another migration is running (waited Ns; lock held by connection N)" (N from IS_USED_LOCK: SHOW PROCESSLIST as root names the holder): run it again later; it never runs two at once.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
M=${MIGRATIONS_DIR:-/migrations}
WAIT=${MIGRATE_LOCK_WAIT:-60}
[[ $WAIT =~ ^[0-9]+$ ]] || { echo "REFUSE: MIGRATE_LOCK_WAIT must be a whole number of seconds" >&2; exit 1; }
CNF_M=$(mktemp); CNF_L=$(mktemp)
trap 'rm -f "$CNF_M" "$CNF_L"; [ -z "${LOCKPID:-}" ] || kill "$LOCKPID" 2>/dev/null || true' EXIT
mk_cnf "$CNF_M" app_migrator /run/secrets/mysql_migrator_password tcp
mk_cnf "$CNF_L" app_ledger /run/secrets/mysql_ledger_password tcp
mig() { mariadb --defaults-extra-file="$CNF_M" --protocol=tcp "$@"; }
led() { mariadb --defaults-extra-file="$CNF_L" --protocol=tcp "$@"; }
die() { echo "REFUSE: $*" >&2; exit 1; }

files=(); declare -A seen=(); n=0
for f in "$M"/*.sql; do
  [ -e "$f" ] || die "gap: no migration files in $M"
  b=${f##*/}
  [[ $b =~ ^([0-9]{4})_[a-z0-9_]+\.sql$ ]] || die "name: $b is not NNNN_snake_case.sql"
  v=$((10#${BASH_REMATCH[1]}))
  [ -z "${seen[$v]:-}" ] || die "duplicate: version $v appears twice"
  seen[$v]=1; n=$((n+1))
  [ "$v" -eq "$n" ] || die "gap: expected version $n, found $v ($b)"
  body=$(grep -vE '^[[:space:]]*(--|#)' "$f" || true)
  grep -qiE '^[[:space:]]*DELIMITER\b' <<<"$body" && die "statements: $b uses DELIMITER, which the runner does not support"
  semis=${body//[!;]/}
  [ "${#semis}" -eq 1 ] || die "statements: $b must hold exactly one statement ending in ';' (found ${#semis} semicolons)"
  files+=("$f")
done

led -N -B -e 'SELECT 1 FROM app_meta.schema_migrations LIMIT 1' >/dev/null 2>&1 || die "ledger: app_meta.schema_migrations is not readable; run the bootstrap job (init.sh) first"
# one lock for the whole run; the holder is a background client whose connection ends with this script
coproc LOCK { led --unbuffered -N -B -e "SELECT GET_LOCK('schema_migrations', $WAIT); SELECT SLEEP(3600);"; }
# shellcheck disable=SC2153  # LOCK_PID is set by coproc
LOCKPID=$LOCK_PID
IFS= read -r got <&"${LOCK[0]}" || got=""
if [ "$got" != "1" ]; then
  holder=$(led -N -B -e "SELECT IS_USED_LOCK('schema_migrations')" 2>/dev/null || true)
  echo "REFUSE: lock: another migration is running (waited ${WAIT}s; lock held by connection ${holder:-unknown})" >&2; exit 75
fi

dirty=$(led -N -B -e "SELECT version, name, started_at FROM app_meta.schema_migrations WHERE state = 'started' ORDER BY version LIMIT 1")
if [ -n "$dirty" ]; then
  IFS=$'\t' read -r dv dn dt <<<"$dirty"
  die "DIRTY: ${dn}.sql (version $dv) was started at $dt and never finished. Its DDL may be partly applied: inspect the schema, make the file safe to re-run, then as root run: DELETE FROM app_meta.schema_migrations WHERE version = $dv; (bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e '...') and run the migrator again"
fi
declare -A have=(); maxv=0
while IFS=$'\t' read -r v sum; do
  [ -n "$v" ] || continue
  have[$v]=$sum; [ "$v" -le "$maxv" ] || maxv=$v
done < <(led -N -B -e "SELECT version, checksum FROM app_meta.schema_migrations WHERE state = 'applied' ORDER BY version")
for ((v=1; v<=maxv; v++)); do
  [ -n "${have[$v]:-}" ] || die "out of order: version $v is missing from the ledger below applied version $maxv"
  [ "$v" -le "$n" ] || die "missing file: version $v is applied but has no file"
  sum=$(sha256sum "${files[$((v-1))]}" | cut -d' ' -f1)
  [ "$sum" = "${have[$v]}" ] || die "checksum: ${files[$((v-1))]##*/} changed after it was applied"
done
applied=0
for ((v=maxv+1; v<=n; v++)); do
  f=${files[$((v-1))]}; b=${f##*/}
  sum=$(sha256sum "$f" | cut -d' ' -f1)
  led -e "INSERT INTO app_meta.schema_migrations (version, name, checksum, state) VALUES ($v, '${b%.sql}', '$sum', 'started')"
  if ! mig app < "$f"; then
    die "failed: $b stopped with an error; the ledger keeps version $v as 'started' (dirty) until you resolve it"
  fi
  led -e "UPDATE app_meta.schema_migrations SET state = 'applied', applied_at = UTC_TIMESTAMP(6) WHERE version = $v"
  echo "applied $b"; applied=$((applied+1))
done
echo "migrate: $applied applied, $n total"
