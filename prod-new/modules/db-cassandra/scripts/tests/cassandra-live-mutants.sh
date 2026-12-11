#!/usr/bin/env bash
# cassandra-live-mutants.sh - MANUAL / LIVE lane (needs Docker; NOT run in CI, not part of cassandra-selftest.sh).
# Proves the live script can go red: it breaks a temp copy of the module one way at a time, runs scripts/cassandra-live.sh from that copy
# (its own compose project, `<prefix>m1`..) and asserts the run FAILS and the expected step is the one that failed.
#   bash scripts/tests/cassandra-live-mutants.sh [PROJECT_PREFIX] [NAME...]      (default prefix cassmut$$; default: every mutation)
# Sequential on purpose: one stack at a time (the host shares memory with other stacks). Prints `N ok, M failed`; exit 1 on any failure.
# shellcheck disable=SC2016  # the mutations are single-quoted on purpose: they are eval-ed inside the temp copy
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd); MOD=$(cd "$HERE/../.." && pwd)
PFX=${1:-cassmut$$}; shift || true
T=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-live-mutants.XXXXXX"); trap 'rm -rf "$T"' EXIT
# the first occurrence is replaced with prefix/suffix cuts: bash 3.2's ${s/"old"/new} is ~13 s per 19 KB under a UTF-8 locale
sub() { local f=$1 old=$2 new=$3 s t; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  t=${s%%"$old"*}$new${s#*"$old"}; [ "$s" != "$t" ] || { echo "mutation changed nothing in $f" >&2; return 1; }
  printf '%s\n' "$t" > "$f"; }
ok=0; bad=0; i=0
# live_mut NAME EXPECTED_FAIL_LINE_FRAGMENT 'mutation (run inside the temp copy)'
live_mut() {
  local name=$1 expect=$2 cmd=$3 out rc
  if [ "$#" -gt 0 ] && [ -n "${ONLY_NAMES:-}" ] && [[ " $ONLY_NAMES " != *" $name "* ]]; then return; fi
  i=$((i+1)); rm -rf "$T/m"; mkdir -p "$T/m"; cp -R "$MOD/." "$T/m/"
  if ! (cd "$T/m" && eval "$cmd") 2>"$T/err"; then echo "FAIL $name: mutation did not apply: $(head -c 150 "$T/err")"; bad=$((bad+1)); return; fi
  if diff -rq "$MOD" "$T/m" >/dev/null 2>&1; then echo "FAIL $name: mutation left the tree identical"; bad=$((bad+1)); return; fi
  echo "START $name $(date +%H:%M:%S)"
  # per-mutant deadline (MUTANT_DEADLINE seconds, default 900): a hung stack is killed and the mutant reported, never waited on forever
  LIVE_PROJECT="${PFX}m$i" bash "$T/m/scripts/cassandra-live.sh" > "$T/live.out" 2>&1 & lp=$!; st=$SECONDS
  while kill -0 "$lp" 2>/dev/null; do
    if [ $((SECONDS-st)) -ge "${MUTANT_DEADLINE:-900}" ]; then kill "$lp" 2>/dev/null; echo "DEADLINE $name exceeded ${MUTANT_DEADLINE:-900}s: killed"; sleep 20; break; fi
    sleep 3
  done
  wait "$lp" 2>/dev/null; rc=$?; out=$(<"$T/live.out"); echo "END   $name rc=$rc wall=$((SECONDS-st))s"
  if [ "$rc" != 0 ] && grep -qE "^FAIL .*($expect)" <<<"$out"; then echo "RED  $name (live run failed at: $(grep -m1 -E "^FAIL .*($expect)" <<<"$out" | cut -c1-110))"; ok=$((ok+1))
  else echo "FAIL $name: expected a red line matching '$expect'; rc=$rc; $(grep -m2 '^FAIL' <<<"$out" | cut -c1-120 | tr '\n' ' ')"; bad=$((bad+1)); fi
}
ONLY_NAMES="$*"
C=cassandra
live_mut tls-optional    'settings read-back'  "sub $C/conf/cassandra.yaml 'optional: false' 'optional: true'"
live_mut extra-grant     'grants equal'        "printf 'GRANT MODIFY ON KEYSPACE app TO app_ro;\n' >> $C/bootstrap/10-roles.cql"
live_mut default-role    'probes'              "printf -- '-- kept\n' > $C/bootstrap/20-drop-default.cql"
live_mut count-guard     'destructive'         "sub $C/bootstrap/migrate.sh '[ \"\$have\" = \"\$dcount\" ]' 'true'"
live_mut no-classifier   'DROP in a migration' "sub $C/bootstrap/migrate.sh '  \$CL classify \"\$MIGDIR\"/*.cql >/dev/null' '  true' && sub $C/bootstrap/migrate.sh '  \$CL model \"\$MIGDIR\" >/dev/null' '  true' && sub $C/bootstrap/cqlclass.py 'raise Refuse(\"statement kind not allowed: %s%s\" % (head, hint))' 'return {\"kind\": \"x\", \"target\": \"x\", \"table\": \"x\"}'"
live_mut no-lock         'two migrators'       "sub $C/bootstrap/migrate.sh 'if applied \"\$(printf \"\$LK\" \"\$ID\")\"; then return 0; fi' 'return 0'"
live_mut backup-no-data  'backup drill'        "sub $C/bootstrap/backup.sh 'cp -a \"\$D\"/app/\"\$t\"-*/snapshots/\"\$id\"/. \"\$out/data/\$t/\"' 'true'"
live_mut query-no-index  'trace'               "sub $C/migrations/0004_idx_orders_status.cql '(status)' '(total)'"
live_mut entrypoint-swapped 'stack up|settings read-back|probes|init' "sub $C/compose.yml 'entrypoint: [\"/bootstrap/entrypoint.sh\"]' 'entrypoint: [\"/opt/cassandra/bin/cassandra\", \"-f\"]'"
live_mut alter-keyspace-grant 'migrator going around the runner' "printf 'GRANT ALTER ON KEYSPACE app TO app_migrator;\n' >> $C/bootstrap/10-roles.cql"
echo "$ok ok, $bad failed"
[ "$bad" = 0 ] && [ "$ok" -gt 0 ]
