#!/usr/bin/env bash
# db-outbox-live.sh - the outbox against a REAL PostgreSQL: the migration runner, the roles, the relay, the guarantees.
#
#   db-outbox-live.sh [--mutants [--mutant NAME[,NAME...]] | --promtool] [--db-dir DIR]
#
#   (default)   start the module's compose stack plus compose.outbox.yml in a throwaway project, apply the outbox
#               migrations with the runner, run every case of db/outbox/relay/live_test.py (one PASS/FAIL line each).
#   --mutants   instead of the suite: for each behaviour mutant of the relay (db/outbox/relay/mutants.py) run its
#               attacking case on an UNMUTATED copy placed the same way (must be green: the control), then on the
#               mutated copy (must be red). `MUTANT name RED` or `MUTANT name SURVIVED`; a red control is a FAIL.
#   --promtool  no server: only `promtool test rules` on the outbox alert tests, in the module's pinned Prometheus image
#               (no network, read-only); the hermetic selftest runs promtool only when it is on PATH
#   --upgrade   an EXISTING cluster: start the base stack WITHOUT the overlay's init hooks (only the relay secret is mounted),
#               then apply the overlay in the documented order (db/outbox/README.md, "Existing cluster"): 15-ledger.sql,
#               outbox-roles.sql with the password on stdin, the runner; applying only 0001 and 0002 (the previous release's database), then 0003 through the runner (the upgrade case), then the grant, writer, relay and runner cases
#   --repeat N  run the selected cases (or, with --mutants, the mutated cell) N times in the same server; every failure is printed and
#               the server log tail is shown when a failure is not an assertion (a flake is a finding, never retried)
#   --cases     comma-separated live case names: run only these (the setup always runs); for iteration
#   --mutant    with --mutants: only these mutants (each run pays the server start; the full set is five)
#   --variant   plain (default) | timescale: the module's own Timescale image (compose.timescale.yml, the digest pinned in db/image.lock) instead of plain
#               PostgreSQL, with its own conf (timescaledb preloaded); every mode above works with either
#   --db-dir    the db directory (default ../db next to this script; point it at a scratch copy to test a mutation)
#
# Docker: one compose project `dbobx-<pid>` (its containers, network and volumes carry that prefix), the image the
# module pins by digest (compose.yml), no published port, removed on every exit path by `down -v` of exactly that
# project. Passwords are random files in a 0700 scratch directory mounted as compose secrets. The relay and the runner
# run on the host as plain python3 and reach the server through `docker exec -i ... psql` (the module's client).
# Exit: 0 every case passed (and the count matches) | 1 a case failed or a mutant survived | 2 the stack did not start.
set -uo pipefail

here="${BASH_SOURCE[0]%/*}"; [[ $here == "${BASH_SOURCE[0]}" ]] && here="."
dbdir="$here/../db"
mutants=0
upgrade=0
variant=plain
promtool=0
only=""
cases=""
repeat=1
while (($#)); do
  case "$1" in
    --mutants) mutants=1 ;;
    --promtool) promtool=1 ;;
    --upgrade) upgrade=1 ;;
    --mutant) only=",${2:-},"; shift ;;
    --cases) cases="${2:-}"; shift ;;
    --repeat) repeat="${2:-1}"; shift ;;
    --variant) variant="${2:-}"; shift ;;
    --db-dir) dbdir="${2:-}"; shift ;;
    *) echo "usage: db-outbox-live.sh [--mutants [--mutant NAMES] | --promtool | --upgrade | --cases NAMES] [--db-dir DIR]" >&2; exit 2 ;;
  esac
  shift
done
case "$variant" in plain | timescale) ;; *) echo "usage: --variant must be plain or timescale" >&2; exit 2 ;; esac
dbdir="$(cd "$dbdir" 2>/dev/null && pwd)" || { echo "FAIL USAGE: db dir not found" >&2; exit 2; }
command -v docker >/dev/null || { echo "FAIL START: docker not found" >&2; exit 2; }
command -v python3 >/dev/null || { echo "FAIL START: python3 not found" >&2; exit 2; }
for f in compose.yml compose.outbox.yml outbox/relay/live_test.py outbox/relay/mutants.py; do
  [[ -r $dbdir/$f ]] || { echo "FAIL START: cannot read $dbdir/$f" >&2; exit 2; }
done

if ((promtool)); then
  pimg=""; pk=""; pdg=""
  while IFS= read -r l; do
    [[ $l == \#* || $l != *=* ]] && continue
    k="${l%%=*}"; k="${k// /}"; v="${l#*=}"; v="${v# }"
    case "$k" in prometheus.image) pimg="$v" ;; prometheus.tag) pk="$v" ;; prometheus.digest) pdg="$v" ;; esac
  done < "$dbdir/observability/image.lock"
  [[ -n $pimg && -n $pk && $pdg == sha256:* ]] || { echo "FAIL promtool-test-rules: observability/image.lock has no pinned prometheus image"; exit 1; }
  pname="dbobx-promtool-$$"
  trap 'docker rm -f "$pname" >/dev/null 2>&1' EXIT
  if out="$(docker run --rm --name "$pname" --cpus 1 --memory 1g --network none --read-only --tmpfs /tmp:rw,noexec,nosuid,size=64m \
    --user 65534:65534 --entrypoint promtool -v "$dbdir/observability/alerts:/rules:ro" \
    "$pimg:$pk@$pdg" test rules /rules/outbox.rules.test.yml 2>&1)"; then
    echo "PASS promtool-test-rules"; echo "$out" | tail -n 3; exit 0
  fi
  echo "FAIL promtool-test-rules: $(echo "$out" | tail -n 6 | tr '\n' ' ')"; exit 1
fi

proj="${DBOBX_PROJECT:-dbobx-$$}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/dbobx.XXXXXX")" || exit 2
envf="$scratch/env"
secdir="$scratch/secrets"
work="$scratch/work"
# test-only override: prepared transactions are off in the module's baseline; one case needs them to stall the horizon
live_override="$scratch/compose.live.yml"
export DBOUTBOX_VARIANT="$variant"
ts_files=(); conf=postgresql.conf
if [[ $variant == timescale ]]; then ts_files=(-f "$dbdir/compose.timescale.yml"); conf=postgresql.timescale.conf; fi
if ((upgrade)); then
  base_files=(-f "$dbdir/compose.yml" ${ts_files[@]+"${ts_files[@]}"} -f "$scratch/compose.secret-only.yml")
else
  base_files=(-f "$dbdir/compose.yml" ${ts_files[@]+"${ts_files[@]}"} -f "$dbdir/compose.outbox.yml")
fi
dc() { docker compose -p "$proj" --env-file "$envf" "${base_files[@]}" -f "$live_override" "$@"; }
cleanup() {
  dc down -v --remove-orphans >/dev/null 2>&1
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

printf '%s\n' 'services:' '  db:' '    secrets: [db_outbox_relay_password]' '    volumes: ["${DBDIR}/outbox/bootstrap:/bootstrap-outbox:ro"]' 'secrets:' '  db_outbox_relay_password:' '    file: ${DB_SECRETS_DIR}/db_outbox_relay_password' > "$scratch/compose.secret-only.yml"
printf '%s\n' 'services:' '  db:' "    command: [\"postgres\", \"-c\", \"config_file=/etc/postgresql/$conf\", \"-c\", \"max_prepared_transactions=5\"]" > "$live_override"

rnd() { head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
mkdir -m 700 "$secdir" "$work" || exit 2
for n in superuser migrator app readonly monitor backup outbox_relay; do
  printf '%s' "$n$(rnd)" > "$secdir/db_${n}_password"
done
chmod 644 "$secdir"/db_*_password
bkdir="$scratch/backups"; mkdir "$bkdir" && chmod 777 "$bkdir" || exit 2
printf 'DB_SECRETS_DIR=%s\nDB_BACKUP_DIR=%s\nDBDIR=%s\n' "$secdir" "$bkdir" "$dbdir" > "$envf"

if ! dc up -d >"$scratch/up.log" 2>&1; then
  echo "FAIL START: docker compose up failed:"; tail -n 8 "$scratch/up.log"; exit 2
fi
cid="$(dc ps -aq db 2>/dev/null)"
[[ -n $cid ]] || { echo "FAIL START: no db container"; exit 2; }
healthy=0
for ((i = 0; i < 90; i++)); do
  st="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$cid" 2>/dev/null)"
  case "$st" in
    "running healthy") healthy=1; break ;;
    exited* | dead*) break ;;
  esac
  sleep 1
done
if ((!healthy)); then
  echo "FAIL START: the database did not become healthy ($st); last log lines:"; docker logs --tail 15 "$cid" 2>&1; exit 2
fi
lt="$dbdir/outbox/relay/live_test.py"

if ((upgrade)); then
  # the documented order for a cluster that already exists: (1) ledger, (2) relay role + schema + default privileges, (3) migrations
  su() { docker exec -i "$cid" sh -c 'umask 077; PGPASSFILE=$(mktemp "${TMPDIR:-/tmp}/pgpass.XXXXXX"); export PGPASSFILE; trap "rm -f \$PGPASSFILE" EXIT; { printf "*:*:*:*:"; sed "s/[\\\\:]/\\\\&/g" /run/secrets/db_superuser_password; } > "$PGPASSFILE"; psql -X -q -v ON_ERROR_STOP=1 -h /var/run/postgresql -U postgres -d app "$@"' sh "$@"; }
  [[ "$(echo "SELECT count(*) FROM pg_namespace WHERE nspname IN ('outbox', 'app_meta')" | su -At 2>&1)" == 0 ]] || { echo "FAIL upgrade: the base stack already has the overlay's schemas"; exit 1; }
  su -f /bootstrap-outbox/15-ledger.sql >"$scratch/up1.log" 2>&1 || { echo "FAIL upgrade step 1 (15-ledger.sql)"; tail -n 5 "$scratch/up1.log"; exit 1; }
  docker exec -i "$cid" sh -c 'umask 077; PGPASSFILE=$(mktemp "${TMPDIR:-/tmp}/pgpass.XXXXXX"); export PGPASSFILE; trap "rm -f \$PGPASSFILE" EXIT; { printf "*:*:*:*:"; sed "s/[\\\\:]/\\\\&/g" /run/secrets/db_superuser_password; } > "$PGPASSFILE"; pw="$(cat /run/secrets/db_outbox_relay_password)"; printf "%s\n%s\n" "$pw" "$pw" | psql -X -q -v ON_ERROR_STOP=1 -h /var/run/postgresql -U postgres -d app -f /bootstrap-outbox/outbox-roles.sql' >"$scratch/up2.log" 2>&1 \
    || { echo "FAIL upgrade step 2 (outbox-roles.sql)"; tail -n 5 "$scratch/up2.log"; exit 1; }
  echo "PASS upgrade: ledger and roles applied to a running cluster that was bootstrapped without the overlay"
  python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --setup --setup-upto 2 --only upgrade_from_the_previous_release_closes_the_lock_acl_with_one_applied_migration,lock_functions_are_not_callable_by_public_and_each_role_that_needs_them_has_exactly_that,roles_the_exact_grant_set_on_the_outbox_table,roles_denied_statements_for_the_application_role,roles_denied_statements_for_the_relay_role,same_transaction_commit_and_rollback_move_both_rows_together,crash_after_publish_before_mark_delivers_again_and_never_loses,runner_is_idempotent_and_records_the_real_outbox_migrations
  exit $?
fi

if ((!mutants)); then
  if [[ -n $cases ]]; then
    python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --setup --only "$cases" --repeat "$repeat"
  else
    python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --setup
  fi
  exit $?
fi

# ---- mutants: the setup runs once (migrations + the business table); every cell reuses the same server ----------------
python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --setup --only runner_is_idempotent_and_records_the_real_outbox_migrations >"$scratch/setup.log" 2>&1 \
  || { echo "FAIL START: setup"; tail -n 5 "$scratch/setup.log"; exit 2; }
fail=0; n=0
place() { # place NAME: a tree shaped like the module (db/py, db/outbox/relay) under $scratch/m/NAME
  local t="$scratch/m/$1"
  mkdir -p "$t/py" "$t/outbox/relay" && cp "$dbdir"/py/*.py "$t/py/" && cp "$dbdir"/outbox/relay/*.py "$t/outbox/relay/" || return 1
  echo "$t"
}
while IFS=$'\t' read -r name cell file; do
  [[ -n $name ]] || continue
  [[ -z $only || $only == *",$name,"* ]] || continue
  n=$((n + 1))
  ctl="$(place "ctl-$name")" || { echo "FAIL MUTANT $name: cannot place the control copy"; fail=1; continue; }
  mut="$(place "mut-$name")" || { echo "FAIL MUTANT $name: cannot place the mutated copy"; fail=1; continue; }
  mkdir -p "$mut/outbox/migrations" && cp "$dbdir"/outbox/migrations/*.sql "$mut/outbox/migrations/" || { echo "FAIL MUTANT $name: cannot copy migrations"; fail=1; continue; }
  mkdir -p "$mut/outbox/${file%/*}" || { echo "FAIL MUTANT $name: cannot make the target directory"; fail=1; continue; }
  if ! python3 -I -B "$dbdir/outbox/relay/mutants.py" apply "$name" "$dbdir/outbox/$file" "$mut/outbox/$file"; then
    echo "FAIL MUTANT $name: the patch did not apply"; fail=1; continue
  fi
  if ! python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --relay "$ctl/outbox/relay/relay.py" --migrate "$ctl/py/migrate.py" --only "$cell" >"$scratch/ctl.log" 2>&1; then
    echo "FAIL MUTANT $name: its control is not green:"; tail -n 4 "$scratch/ctl.log"; fail=1; continue
  fi
  sqlmut=0
  if [[ $file == migrations/* || $file == bootstrap/* ]]; then
    sqlmut=1
    python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --apply-sql "$mut/outbox/$file" >"$scratch/apply.log" 2>&1 || { echo "FAIL MUTANT $name: cannot apply the mutated functions"; tail -n 3 "$scratch/apply.log"; fail=1; continue; }
  fi
  if python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --relay "$mut/outbox/relay/relay.py" --migrate "$mut/py/migrate.py" --only "$cell" --repeat "$repeat" >"$scratch/mut.log" 2>&1; then
    echo "MUTANT $name SURVIVED: $cell stayed green on the mutated code"; fail=1
  else
    echo "MUTANT $name RED: $( { grep -m1 '^FAIL' "$scratch/mut.log" || tail -n 2 "$scratch/mut.log"; } | tr '\n' ' ' | cut -c1-240)"
    if ((repeat > 1)); then
      grep -m1 '^live:' "$scratch/mut.log" | sed 's/^/  /'
      echo "  distinct failures over $repeat runs:"; grep '^FAIL' "$scratch/mut.log" | cut -c1-200 | sort | uniq -c | sort -rn | head -5
      grep -q 'PsqlError' "$scratch/mut.log" && { echo "  server log tail:"; docker logs --tail 15 "$cid" 2>&1 | cut -c1-200; }
    fi
  fi
  if ((sqlmut)); then   # put the real functions back for the next mutant
    python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --apply-sql "$dbdir/outbox/$file" >"$scratch/apply.log" 2>&1 || { echo "FAIL MUTANT $name: cannot restore the functions"; fail=1; }
  fi
done < <(python3 -I -B "$dbdir/outbox/relay/mutants.py" list)
((n > 0)) || { echo "FAIL: no mutants listed"; exit 1; }
echo "db-outbox-live --mutants: $n mutants, $((n - fail)) red with green controls, $fail not"
exit $((fail > 0))
