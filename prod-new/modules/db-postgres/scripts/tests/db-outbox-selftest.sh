#!/usr/bin/env bash
# db-outbox-selftest.sh - hermetic selftest of the transactional outbox overlay (no Docker, no network, no database).
#
# What it proves is listed in db_outbox_selftest.py: the static check on the real tree, one mutation per rule with the
# edit asserted applied and an unmutated control, honest variants that must stay green, the relay's behaviour mutants,
# the shared SQL reader, the runner's refusals, the psql session wrapper, the relay's hermetic model tests, promtool when
# it is on PATH. The behaviours that need a real server are proven by scripts/db-outbox-live.sh (a manual lane).
# Needs python3 with PyYAML. Final line `N ok, M failed[, K skipped]`; exit 1 if any failed.
set -uo pipefail
here="${BASH_SOURCE[0]%/*}"; [[ $here == "${BASH_SOURCE[0]}" ]] && here="."
command -v python3 >/dev/null 2>&1 || { echo "FAIL prerequisite: python3 is required"; echo "0 ok, 1 failed"; exit 1; }
if ! python3 -B -c 'import yaml' 2>/dev/null; then
  echo "FAIL prerequisite: python3 with PyYAML is required (pip install PyYAML)"
  echo "0 ok, 1 failed"; exit 1
fi
# MUTATION CASES: one planted change per COPY of the gate (db_outbox_check.py); the key fixture must go RED (the real gate refuses it, the mutant accepts it).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
# They run first; a failure here is carried into the exit status of the whole selftest (the exec below ends in its own `N ok, M failed` line).
chk="$here/../db_outbox_check.py"; dbsrc="$here/../../db"; mfail=0
mt="$(mktemp -d "${TMPDIR:-/tmp}/dbobx-mut.XXXXXX")" || exit 1
trap 'rm -rf "$mt"' EXIT
mutant() { # name old new sed-expr migration : the fixture edits the migration in a fresh tree; real gate rc!=0 AND mutated copy rc==0
  local real=0 mut=0 t="$mt/t-$1" rc; local m="$t/scripts/mut.py"; mkdir -p "$t/scripts"  # inside the fixture: HERE/../db is the fixture tree, never a shared temp dir
  if ! OLD="$2" NEW="$3" SRC="$chk" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$chk" "$m"; then
    echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; mfail=$((mfail+1)); return 0
  fi
  cp -R "$dbsrc" "$t/db"; rm -rf "$t/db/py/__pycache__"
  sed -i.b "$4" "$t/db/outbox/migrations/$5"; rm -f "$t/db/outbox/migrations/$5.b"
  if cmp -s "$dbsrc/outbox/migrations/$5" "$t/db/outbox/migrations/$5"; then echo "FAIL [mutation $1]: the fixture edit did not apply"; mfail=$((mfail+1)); return 0; fi
  python3 -B -I "$chk" --db-dir "$t/db" >/dev/null 2>&1; rc=$?; [[ $rc -eq 1 ]] && real=1
  python3 -B -I "$m" --db-dir "$t/db" >/dev/null 2>&1; rc=$?; [[ $rc -eq 0 ]] && mut=1  # exact rc: a crashed mutant (rc 1 from a traceback is a REFUSAL, so rc 0 is the only accept)
  if [[ $real -eq 1 && $mut -eq 1 ]]; then echo "MUTATION-RED: $1"; else echo "FAIL [mutation $1 not RED] (real refuses=$real, mutant accepts=$mut)"; mfail=$((mfail+1)); fi
}
# 1. the vacuum-fraction ceiling dropped -> a churn table left at the default 20% dead fraction would pass
mutant vacuum-ceiling-dropped 'if not sf <= 0.05:' 'if False:' 's/autovacuum_vacuum_scale_factor = 0.01/autovacuum_vacuum_scale_factor = 0.5/' 0001_outbox.sql
# 2. the dedup-key UNIQUE requirement dropped -> an outbox without the consumer's idempotency key would pass
mutant dedup-unique-dropped 'if ("dedup_key",) not in uniq:' 'if False:' '/CONSTRAINT outbox_dedup_key_key UNIQUE (dedup_key),/d' 0001_outbox.sql
# 3. the payload-size cap requirement dropped -> an outbox row of any size would pass
mutant payload-cap-dropped 'if not any("octet_length(payload::text)" in N(it) and "<=" in N(it) for it in cons):' 'if False:' 's/octet_length(payload::text) <= 262144/true/' 0001_outbox.sql
[[ $mfail -eq 0 ]] || { echo "0 ok, $mfail failed"; exit 1; }
trap - EXIT; rm -rf "$mt"
exec python3 -B -I "$here/db_outbox_selftest.py"
