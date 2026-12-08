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
#   --mutant    with --mutants: only these mutants (each run pays the server start; the full set is five)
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
promtool=0
only=""
while (($#)); do
  case "$1" in
    --mutants) mutants=1 ;;
    --promtool) promtool=1 ;;
    --mutant) only=",${2:-},"; shift ;;
    --db-dir) dbdir="${2:-}"; shift ;;
    *) echo "usage: db-outbox-live.sh [--mutants [--mutant NAMES] | --promtool] [--db-dir DIR]" >&2; exit 2 ;;
  esac
  shift
done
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

proj="dbobx-$$"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/dbobx.XXXXXX")" || exit 2
envf="$scratch/env"
secdir="$scratch/secrets"
work="$scratch/work"
dc() { docker compose -p "$proj" --env-file "$envf" -f "$dbdir/compose.yml" -f "$dbdir/compose.outbox.yml" "$@"; }
cleanup() {
  dc down -v --remove-orphans >/dev/null 2>&1
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

rnd() { head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
mkdir -m 700 "$secdir" "$work" || exit 2
for n in superuser migrator app readonly monitor backup outbox_relay; do
  printf '%s' "$n$(rnd)" > "$secdir/db_${n}_password"
done
chmod 644 "$secdir"/db_*_password
bkdir="$scratch/backups"; mkdir "$bkdir" && chmod 777 "$bkdir" || exit 2
printf 'DB_SECRETS_DIR=%s\nDB_BACKUP_DIR=%s\n' "$secdir" "$bkdir" > "$envf"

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

if ((!mutants)); then
  python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --setup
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
while IFS=$'\t' read -r name cell; do
  [[ -n $name ]] || continue
  [[ -z $only || $only == *",$name,"* ]] || continue
  n=$((n + 1))
  ctl="$(place "ctl-$name")" || { echo "FAIL MUTANT $name: cannot place the control copy"; fail=1; continue; }
  mut="$(place "mut-$name")" || { echo "FAIL MUTANT $name: cannot place the mutated copy"; fail=1; continue; }
  if ! python3 -I -B "$dbdir/outbox/relay/mutants.py" apply "$name" "$dbdir/outbox/relay/relay.py" "$mut/outbox/relay/relay.py"; then
    echo "FAIL MUTANT $name: the patch did not apply"; fail=1; continue
  fi
  if ! python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --relay "$ctl/outbox/relay/relay.py" --only "$cell" >"$scratch/ctl.log" 2>&1; then
    echo "FAIL MUTANT $name: its control is not green:"; tail -n 4 "$scratch/ctl.log"; fail=1; continue
  fi
  if python3 -u -I -B "$lt" --container "$cid" --workdir "$work" --relay "$mut/outbox/relay/relay.py" --only "$cell" >"$scratch/mut.log" 2>&1; then
    echo "MUTANT $name SURVIVED: $cell stayed green on the mutated relay"; fail=1
  else
    echo "MUTANT $name RED: $(grep -m1 '^FAIL' "$scratch/mut.log" | cut -c1-200)"
  fi
done < <(python3 -I -B "$dbdir/outbox/relay/mutants.py" list)
((n > 0)) || { echo "FAIL: no mutants listed"; exit 1; }
echo "db-outbox-live --mutants: $n mutants, $((n - fail)) red with green controls, $fail not"
exit $((fail > 0))
