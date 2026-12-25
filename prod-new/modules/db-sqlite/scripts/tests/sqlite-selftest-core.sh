#!/usr/bin/env bash
# sqlite-selftest-core.sh - hermetic: drives scripts/sqlite-check.sh over a scratch copy of the real module, ONE OR MORE
# MUTATIONS PER RULE. Each mutation is asserted APPLIED (an absent anchor is a failure, never a silent pass) and must
# make the check exit non-zero with a `FAIL <RULE>:` line naming its rule. The unmutated control must be green.
# Needs bash, python3 and coreutils only. Prints `N ok, M failed`; exit 1 on any failure.
# PARTS (CI): SQLITE_SELFTEST_PART=a|b|c runs only the cases registered after its `part <x>` marker below (every case belongs to exactly one part, by
# construction: a case takes the part current where its call stands). Unset = every case, which is what a generated repo's `make verify` runs.
# scripts/tests/sqlite-{a,b,c}-selftest.sh (repo-side) drive the parts and check that the three own every case once (SQLITE_SELFTEST_OWNERS=1 with
# SELFTEST_COUNT_ONLY=1 prints `owner <case> <part>` for each).
# shellcheck disable=SC2016,SC2034
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/sqlite-check.sh
if [ -f "$MOD/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlite-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
ok=0; failed=0
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
# suball_ <text> <old> <new>: the same for every occurrence (same cost reason).
suball_() { local t=$1 out=; if [ -n "$2" ]; then while case $t in *"$2"*) :;; *) false;; esac; do out=$out${t%%"$2"*}$3; t=${t#*"$2"}; done; fi; REPLY=$out$t; }
# sub FILE OLD NEW [all]: literal replace; returns 1 when OLD is absent (a vacuous mutation).
sub() { local f=$1 old=$2 new=$3 s; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  if [ -z "${4:-}" ]; then local rest=${s#*"$old"}; [[ $rest != *"$old"* ]] || { echo "mutation anchor is not unique in $f (matches more than once; pass 'all' or lengthen it): $old" >&2; return 1; }; fi   # p760: exactly once
  if [ -n "${4:-}" ]; then suball_ "$s" "$old" "$new"; else sub1_ "$s" "$old" "$new"; fi; s=$REPLY
  printf '%s\n' "$s" > "$f"; }
# parse_guard COPY (p760): every .py / .sh file a mutation changed (against the real module) must still PARSE. A mutant that does not parse crashes the
# check, which is not a caught mutant; it must fail the suite, never count as RED.
parse_guard() { local d=$1 f rel perr dl
  dl=$(diff -rq "$MOD" "$d" 2>/dev/null | sed -n 's/^Files .* and \(.*\) differ$/\1/p')
  while IFS= read -r f; do rel=${f#"$d"/}
    case $rel in
      *.py) perr=$(python3 -I -B -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$f" 2>&1) || { echo "mutated file does not parse: $rel: $(tail -n 1 <<<"$perr")" >&2; return 1; } ;;
      # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
      *.sh) perr=$(bash -n "$f" 2>&1) || { echo "mutated file does not parse: $rel: $(head -n 1 <<<"$perr")" >&2; return 1; } ;;
    esac
  done <<<"$dl"
  return 0; }
# Mutations run in parallel (at most SELFTEST_JOBS jobs at once, default 6), each in its own scratch copy; results are printed in order afterwards.
idx=0; running=0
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
JOBS=${SELFTEST_JOBS:-6}
throttle() { while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.01; done; }
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the number of cases the full run counts as ok, counted by the SAME mut/bmut calls that drive it, with the
# same --manifest gate) and exit before any case executes; the repo-side guard compares it with the assembled run. Unset, nothing here changes.
CNT=${SELFTEST_COUNT_ONLY:-}
PART=${SQLITE_SELFTEST_PART:-}
case "$PART" in ""|a|b|c) ;; *) echo "FAIL harness: SQLITE_SELFTEST_PART='$PART' is not a, b or c"; exit 2 ;; esac
CURPART=a; owner=(); isown=(); kown=(); ownn=0; ownk=0
CTL_PART=a; BEH_PART=c; HOOK_PART=a   # the three cases that are not a mut/bmut/keep call: the control, the behaviour suite (371 cases, the heavy one: in part c since p156), the count hook
part() { CURPART=$1; }   # every case registered after this line belongs to part $1
owns() { [ -z "$PART" ] || [ "$PART" = "$1" ]; }
# claim: register the next mut/bmut/batchpair case with the current part; returns 1 when this run does not execute it (another part's, or count mode)
claim() { idx=$((idx+1)); owner[idx]=$CURPART; owns "$CURPART" || return 1; isown[idx]=1; ownn=$((ownn+1)); [ -z "$CNT" ]; }
if [ -z "$CNT" ] && owns "$CTL_PART"; then
out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$MOD" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$out"; then ok=$((ok+1)); echo "PASS control: the real module is green"
else failed=$((failed+1)); echo "FAIL control: $(head -n 6 <<<"$out")"; fi
fi
# the full behaviour suite on the real module runs in the background alongside the mutations
# BEHAVIOUR_CASES is hard-coded on purpose: a suite that silently loses (or gains) cases makes this selftest fail until the number is updated.
BEHAVIOUR_CASES=371
if [ -z "$CNT" ] && owns "$BEH_PART"; then
# perf: the suite runs as TWO concurrent processes (the policy group, which holds ~260 of the cases and its own mutant pool, and every other group); the two
# counts must add up to BEHAVIOUR_CASES, each must exit 0 with 0 failed, so the verdict is the whole suite's, unchanged.
( ( ob=$(python3 -I -B "$MOD/scripts/tests/sqlite-behaviour-test.py" policy 2>&1); echo "$? $(tail -n 1 <<<"$ob")" > "$T/resB1"; grep '^FAIL' <<<"$ob" | head -n 3 >> "$T/resB1" ) &
  ( ob=$(python3 -I -B "$MOD/scripts/tests/sqlite-behaviour-test.py" rebuild drop refuse race collector seed 2>&1); echo "$? $(tail -n 1 <<<"$ob")" > "$T/resB2"; grep '^FAIL' <<<"$ob" | head -n 3 >> "$T/resB2" ) &
  wait
  l1=$(head -n 1 "$T/resB1"); l2=$(head -n 1 "$T/resB2"); n1=${l1#*behaviour: }; n1=${n1%% ok*}; n2=${l2#*behaviour: }; n2=${n2%% ok*}
  if [ "${l1%% *}" = 0 ] && [ "${l2%% *}" = 0 ] && [[ "$l1" == *" ok, 0 failed" ]] && [[ "$l2" == *" ok, 0 failed" ]] && [ "$((n1 + n2))" = "$BEHAVIOUR_CASES" ]; then echo "PASS behaviour: behaviour: $BEHAVIOUR_CASES ok, 0 failed" > "$T/resB"
  else echo "FAIL behaviour: policy part '$l1', other part '$l2', expected the two to add up to 'behaviour: $BEHAVIOUR_CASES ok, 0 failed' $(tail -n +2 "$T/resB1" "$T/resB2" | head -n 3)" > "$T/resB"; fi ) &
fi
seen=" "
mutnames=()
mutpids=()
# batchpair NAME 'mutation of the check': the batch verdict of every line must equal its separate-run verdict. Line 1 is a copy whose migrate.validate_file
# returns [] (so a leaked module would hide line 2's problem), line 2 a clean copy plus a migration holding COMMIT; (FAIL 2 run alone).
batchpair() {  # batchpair NAME 'mutation of the check' [same|differ] [kind]: kind imports (b1 neuters migrate.validate_file) or patch (b3 monkey-patches os.path.isfile at import)
  claim || return 0; local i=$idx; mutnames[i]="$1"; throttle
  (
    fresh "$i"; if ! (cd "$T/m$i" && eval "$2") 2>"$T/err$i"; then echo "FAIL $1: mutation did not apply: $(head -c 150 "$T/err$i")" > "$T/res$i"; exit 0; fi
    local c=$T/m$i/scripts/sqlite-check.sh p=$T/p$i want rule; mkdir -p "$p"; cp -R "$T/m$i" "$p/b1"; cp -R "$T/m$i" "$p/b2"
    if [ "${4:-imports}" = patch ]; then
      # b1 patches os.path.isfile at import (an already-loaded module cannot be un-patched by restoring sys.modules); b2 has a repo.yaml with the wrong id
      printf 'import os as _o; _o.path.isfile = lambda p: False\n' >> "$p/b1/sqlite/bootstrap/migrate.py"
      printf 'units:\n  - id: other\n    kind: database\n    language: sqlite\n    path: sqlite\n' > "$p/b2/repo.yaml"; want="FAIL REPO-YAML"; rule=""
      sep=$(bash "$c" --root "$p/b2" 2>&1 | grep -m1 '^FAIL' | cut -d: -f1)
    else
      ( cd "$p/b1" && sub sqlite/bootstrap/migrate.py $'def validate_file(text):\n' $'def validate_file(text):\n    return []\n' ) 2>>"$T/err$i"
      printf 'COMMIT;\n' > "$p/b2/sqlite/migrations/0004_zz.sql"; rule=MIGRATION
      sep=$(bash "$c" --root "$p/b2" --only MIGRATION 2>&1 | tail -n 1)
    fi
    printf '%s\t\t%s\n%s\t\t%s\n' "$p/b1" "$rule" "$p/b2" "$rule" > "$p/l"
    if [ "${4:-imports}" = patch ]; then bat=$(bash "$c" --batch "$p/l" 2>&1 | awk -v r="### $p/b2" 'index($0,r)==1{f=1;next} f' | grep -m1 '^FAIL' | cut -d: -f1); want="FAIL REPO-YAML"
    else bat=$(bash "$c" --batch "$p/l" 2>&1 | awk -v r="### $p/b2" 'index($0,r)==1{f=1;next} f' | tail -n 1); want="FAIL 2"; fi
    if [ "${3:-same}" = same ] && [ "$sep" = "$want" ] && [ "$bat" = "$sep" ]; then echo "PASS batch-isolation ${4:-imports}: line 2 of a batch gives its separate-run verdict ($sep)" > "$T/res$i"
    elif [ "${3:-same}" = differ ] && [ "$sep" = "$want" ] && [ "$bat" != "$sep" ]; then echo "RED  batch-isolation ${4:-imports}: run in-process, line 2 leaks from line 1 (separate '$sep', batch '$bat')" > "$T/res$i"
    else echo "FAIL batch-isolation $1: separate '$sep' batch '$bat' want '$want'" > "$T/res$i"; fi
  ) &
}
# The mutated copies are built in parallel (the apply step); the check then runs over ALL of them in two `--batch` processes (one python
# start-up per half, not one per mutation), each with `--only RULE`; the first mutation of each rule is ALSO run in full (a third line of the
# batch) and must agree with its --only run.
mut() { # mut RULE 'shell mutation'
  claim || return 0; local i=$idx full=0; mutnames[i]="$1"; throttle
  case "$seen" in *" $1 "*) ;; *) full=1; seen="$seen$1 " ;; esac
  (
    [ "${SELFTEST_KILL_MUTATION:-}" = "$i" ] && kill -9 "$(sh -c 'echo $PPID')"   # test hook: prove a dead mutation job cannot vanish
    fresh "$i"
    if ! { (cd "$T/m$i" && eval "$2") && parse_guard "$T/m$i"; } 2>"$T/err$i"; then echo "FAIL $1: mutation did not apply or does not parse: $(head -c 150 "$T/err$i")" > "$T/res$i"; exit 0; fi
    printf '%s' "$1" > "$T/job$i"; [ "$full" = 0 ] || : > "$T/full$i"
  ) &
  mutpids+=("$!")
}
# batch_judge: run every applied mutation through the check in two batch processes, then write each one's verdict to res$i
batch_judge() {
  local i k=0 man=""; [ -z "$MANI" ] || man=1
  : > "$T/b1.lst"; : > "$T/b2.lst"
  for i in $(seq 1 "$idx"); do
    [ -e "$T/job$i" ] || continue
    k=$((k+1)); printf '%s\t%s\t%s\n' "$T/m$i" "$man" "$(<"$T/job$i")" >> "$T/b$((k%2+1)).lst"
    [ ! -e "$T/full$i" ] || printf '%s\t%s\t%s\n' "$T/m$i" "$man" "" >> "$T/b$((k%2+1)).lst"
  done
  local h hp=(); for h in 1 2; do bash "$CHECK" --batch "$T/b$h.lst" > "$T/b$h.out" 2>&1 & hp+=("$!"); done; wait ${hp[@]+"${hp[@]}"}
  # split the per-run blocks: "### ROOT rc" then that run's lines; the key is root + (full|only) by order of appearance
  cat "$T/b1.out" "$T/b2.out" | awk -v T="$T" '/^### /{ id=$2; sub(/.*\/m/, "", id); n[id]++; kind=(n[id]==1 ? "only" : "full"); f=T "/out." kind "." id; print $3 > (T "/rc." kind "." id); close(T "/rc." kind "." id); printf "" > f; next } { if (f != "") print >> f }'
  local rule rc o of
  for i in $(seq 1 "$idx"); do
    [ -e "$T/job$i" ] || continue
    rule=$(<"$T/job$i"); rc=$(cat "$T/rc.only.$i" 2>/dev/null || echo missing); o=$(cat "$T/out.only.$i" 2>/dev/null || true)
    if [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -q "^FAIL $rule:" <<<"$o"; then echo "RED  $rule" > "$T/res$i"
    else echo "FAIL $rule: stayed green or named another rule (rc=$rc)" > "$T/res$i"; fi
    if [ -e "$T/full$i" ]; then
      of=$(cat "$T/out.full.$i" 2>/dev/null || true)
      if [ "$(grep -c "^FAIL $rule:" <<<"$of")" != "$(grep -c "^FAIL $rule:" <<<"$o")" ]; then echo "FAIL $rule: --only and the full run disagree" >> "$T/res$i"; fi
    fi
  done
}
# The policy group is the longest single job (~12 s each): it is registered FIRST so the bounded pool starts it at once instead of last.
bt=$MOD/scripts/tests/sqlite-behaviour-test.py
bmut() { # bmut GROUP CASE-PREFIX 'shell mutation of migrate.py / collect.py / explain-check.py'
  claim || return 0; local i=$idx; mutnames[i]="$2"; throttle
  (
    [ "${SELFTEST_KILL_MUTATION:-}" = "$i" ] && kill -9 "$(sh -c 'echo $PPID')"
    fresh "$i"
    if ! { (cd "$T/m$i" && eval "$3") && parse_guard "$T/m$i"; } 2>"$T/err$i"; then echo "FAIL $2: mutation did not apply or does not parse: $(head -c 150 "$T/err$i")" > "$T/res$i"; exit 0; fi
    o=$(BEHAVIOUR_ONLY=$2 python3 -I -B "$T/m$i/scripts/tests/sqlite-behaviour-test.py" "$1" 2>&1)   # perf: BEHAVIOUR_ONLY limits the policy group's mutants to this case's own
    if grep -q "^FAIL $2" <<<"$o"; then echo "RED  behaviour $2" > "$T/res$i"; else echo "FAIL $2: stayed green: $(tail -n 1 <<<"$o" | cut -c1-120) $(grep -m3 '^FAIL' <<<"$o" | cut -c1-260 | tr '\n' '|')" > "$T/res$i"; fi
    rm -rf "$T/m$i"
  ) &
}
bmut policy policy-row-s-bom 'sub sqlite/bootstrap/migrate_policy.py "if \"\\ufeff\" in text: probs.append(" "if False: probs.append("'
bmut policy policy-harness-control-every-row-ok 'sub sqlite/bootstrap/migrate_policy.py "if \"\\ufeff\" in text: probs.append(" "if False: probs.append("'
bmut policy policy-mutant-guard-allows-pragma 'sub scripts/tests/sqlite-policy-mutants.py "\"g-pragma\")," "\"g-function-allowed\"),"'
bmut policy policy-harness-selfcheck-noop-edit-is-reported-survived 'sub scripts/tests/sqlite-policy-mutants.py "\"P = _load_policy()  \", \"s-bom\")" "\"P = None\", \"s-bom\")"'
part c   # the check mutations, first half (rules up to repo.yaml), then the collector and EXPLAIN-gate seed groups
[ -z "$MANI" ] || mut MODULE-JSON 'sub module.json "\"language\":\"sqlite\"" "\"language\":\"sql\""'
mut PRAGMAS 'sub sqlite/pragmas.sql "PRAGMA foreign_keys = ON;" "PRAGMA foreign_keys = OFF;"'
mut PRAGMAS 'sub sqlite/pragmas.sql "PRAGMA busy_timeout = 5000;" "PRAGMA busy_timeout = 0;"'
mut PRAGMAS 'sub sqlite/pragmas.sql "PRAGMA journal_mode = WAL;" "PRAGMA journal_mode = DELETE;"'
mut PRAGMAS 'sub sqlite/pragmas.sql "PRAGMA trusted_schema = OFF;" ""'
mut PRAGMAS 'sub sqlite/CLIENT.md "### wal_autocheckpoint" "### wal_autocheckpointx"'
mut STRICT 'sub sqlite/migrations/0002_stock_moves.sql ") STRICT;" ");"'
mut FK 'sub sqlite/migrations/0002_stock_moves.sql " ON DELETE CASCADE" ""'
mut FK 'sub sqlite/migrations/0002_stock_moves.sql "ON stock_moves (item_id, moved_at DESC)" "ON stock_moves (moved_at DESC)"'
mut MONEY 'sub sqlite/migrations/0001_items.sql "price_minor INTEGER" "price_minor REAL"'
mut TIME 'sub sqlite/migrations/0001_items.sql "created_at  INTEGER NOT NULL" "created_at  TEXT NOT NULL"'
mut MIGRATION 'mv sqlite/migrations/0003_items_created_day.sql sqlite/migrations/0004_items_created_day.sql'
mut MIGRATION 'cp sqlite/migrations/0002_stock_moves.sql sqlite/migrations/0002_dup.sql'
mut MIGRATION 'sub sqlite/bootstrap/migrate.py "CREATE TABLE IF NOT EXISTS schema_migrations" "CREATE TABLE IF NOT EXISTS ledger_x" all'
mut MIGRATION 'sub sqlite/bootstrap/migrate.py "PRAGMA user_version" "PRAGMA user_ver" all'
mut EXPLAIN 'rm sqlite/queries/by_sku.expect'
mut EXPLAIN 'sub sqlite/queries/by_sku.sql "WHERE sku = :sku" "WHERE qty = :sku"'
mut EXPLAIN 'sub sqlite/queries/recent_in_stock.sql "ORDER BY created_at DESC" "ORDER BY price_minor DESC"'
mut EXPLAIN 'sub sqlite/migrations/0003_items_created_day.sql "((created_at / 86400))" "((created_at))"'
mut EXPLAIN 'sub sqlite/queries/moves_for_item.expect "stock_moves_item_moved" "no_such_index"'
# shellcheck disable=SC2016
mut BACKUP 'printf "cp \"\$1\" \"\$2\"\n" >> sqlite/backup/backup.sh'
mut BACKUP 'sub sqlite/backup/backup.sh "s.backup(d)" "s.dump(d)"'
mut BACKUP 'sub sqlite/backup/restore-drill.sh "integrity_check" "integrity_chk" all'
mut METRICS 'printf "sqlite_orphan_x   # nobody emits or uses me\n" >> sqlite/observability/required-metrics.txt'
mut METRICS 'sub sqlite/observability/alerts/sqlite.rules.yml "expr: sqlite_up == 0" "expr: sqlite_bogus == 0"'
mut METRICS 'sub sqlite/observability/required-metrics.txt "# application-side counter of SQLITE_BUSY" "# counter of SQLITE_BUSY"'
mut ALERT 'sub sqlite/observability/alerts/sqlite.rules.yml "summary: \"The SQLite collector cannot open the database\"" "sumary: \"The SQLite collector cannot open the database\""'
mut ALERT-TEST 'sub sqlite/observability/alerts/sqlite.rules.test.yml "alertname: SqliteWalGrowing" "alertname: SqliteWalGrowingX" all'
mut ALERT-TEST 'sub sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts: []" "exp_alerts: [{}]" all'
# an exp_alerts nobody STATED (omitted, bare, null, ~) is one finding per alert
mut ALERT-TEST 'add_case sqlite/observability/alerts/sqlite.rules.test.yml ""'
mut ALERT-TEST 'add_case sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts:"'
mut ALERT-TEST 'add_case sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts: null"'
mut ALERT-TEST 'add_case sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts: ~"'
mut RUNBOOK 'sub sqlite/observability/RUNBOOK.md "## SqliteWalGrowing" "## SqliteWalGrowingg"'
mut RUNBOOK 'sub sqlite/observability/alerts/sqlite.rules.yml "RUNBOOK.md#sqlitebusyerrors" "RUNBOOK.md#sqlitebusyx"'
# --- repo.yaml: the shared parser (scripts/repo_units.py) REFUSES wrong input and reads only the unit's own keys; each of these must be red under REPO-YAML
mut REPO-YAML 'printf "units:\n  - id: other\n    kind: database\n    language: sqlite\n    path: sqlite\n    meta:\n      id: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n  - id: sqlite\n    sub-kind: database\n    language: sqlite\n    path: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n  - id: \"sqlite\047\n    kind: database\n    language: sqlite\n    path: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n  - id: sqlite, kind: database, language: sqlite, path: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n\t- id: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units: []\n---\nunits:\n  - id: sqlite\n    kind: database\n    language: sqlite\n    path: sqlite\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n  - &u { id: sqlite, kind: database, language: sqlite, path: sqlite }\n" > repo.yaml'
mut REPO-YAML 'printf "units: []\n" > repo.yaml && rm scripts/repo_units.py'
mut REPO-YAML 'printf "\xef\xbb\xbfunits:\n  - id: other\n" > repo.yaml'
mut REPO-YAML 'printf "units:\n  - id: sqlite\n      x\n    kind: database\n    language: sqlite\n    path: sqlite\n" > repo.yaml'
part b   # the check mutations, second half, then the behaviour-group mutations of the runner (drop, refuse, rebuild, race)
# --- rules that introspect: new objects added by a mutated migration (ALTER, quoting, schema prefix, table-level FK)
mut MIGRATION 'printf "CREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\nCOMMIT;\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "PRAGMA foreign_keys = OFF;\nCREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'sub sqlite/bootstrap/migrate.py "-- migrate: rebuild" "-- migrate: nope" all'
mut MIGRATION 'printf "ATTACH DATABASE \\"x.db\\" AS aux;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "PRAGMA writable_schema = ON;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "DROP TABLE IF EXISTS items;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf -- "-- migrate: may-delete items, stock_moves\\nCREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf -- "-- migrate: maydelete items\\nCREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_zz.sql'
mut HYGIENE "mkdir sqlite/__pycache__ && touch sqlite/__pycache__/m.cpython-312.pyc"
mut HYGIENE "touch sqlite/app.db"
mut MIGRATION 'printf -- "-- note\\rCREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "\\357\\273\\277PRAGMA user_version = 9;\\nCREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "CREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n/* unterminated\\nCREATE TABLE yy (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "CREATE TEMP TABLE zz (id INTEGER PRIMARY KEY);\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "UPDATE schema_migrations SET checksum = \\"0\\";\\n" > sqlite/migrations/0004_zz.sql'
mut MIGRATION 'printf "CREATE TABLE zz (id INTEGER PRIMARY KEY) STRICT;\\n" > sqlite/migrations/0004_ZZ.SQL'
mut EXPLAIN 'printf "import os\\nos._exit(134)\\n" > sqlite/gates/explain-check.py'
mut EXPLAIN 'printf "import sys\\nsys.exit(0)\\n" > sqlite/gates/explain-check.py'
mut STRICT 'printf "CREATE TABLE main.\"audit\" (id INTEGER PRIMARY KEY, note TEXT);\n" > sqlite/migrations/0004_audit.sql'
mut FK 'printf "ALTER TABLE stock_moves ADD COLUMN ref_item INTEGER REFERENCES items (id);\n" > sqlite/migrations/0004_fk.sql'
mut FK 'printf "CREATE TABLE zz (id INTEGER PRIMARY KEY, a INTEGER NOT NULL, FOREIGN KEY (a) REFERENCES items (id) ON DELETE CASCADE) STRICT;\n" > sqlite/migrations/0004_fk.sql'
mut FK 'printf "CREATE TABLE zz (id INTEGER PRIMARY KEY, a INTEGER REFERENCES items) STRICT;\n" > sqlite/migrations/0004_fk.sql'
mut MONEY 'printf "ALTER TABLE items ADD COLUMN fee_total REAL;\n" > sqlite/migrations/0004_m.sql'
mut MONEY 'printf "ALTER TABLE items ADD COLUMN notional REAL;\n" > sqlite/migrations/0004_m.sql'
mut TIME 'printf "ALTER TABLE items ADD COLUMN updated_at TEXT;\n" > sqlite/migrations/0004_t.sql'
mut EXPLAIN 'sub sqlite/queries/by_sku.sql "FROM items WHERE sku = :sku" "FROM items i WHERE i.qty = :sku"'
mut EXPLAIN 'sub sqlite/queries/by_sku.expect "table: items" "table: stock_moves"'
mut EXPLAIN 'sub sqlite/queries/by_sku.expect "uses: items_sku_uq" "uses:"'
mut EXPLAIN 'sub sqlite/queries/by_sku.expect "uses: items_sku_uq" "uses: items_nope"'
mut BACKUP 'sub sqlite/backup/backup.sh "s.backup(d)" "s.dump(d)  # s.backup(d)"'
mut BACKUP 'sub sqlite/backup/backup.sh "d = sqlite3.connect(tmp)" "import shutil; shutil.copyfile(src, tmp); d = sqlite3.connect(tmp)"'
mut BACKUP 'printf "/bin/cp \"\$1\" \"\$2\"\n" >> sqlite/backup/backup.sh'
mut BACKUP 'sub sqlite/backup/backup.sh ".backup-stamp" ".backup-x" all'
mut BACKUP 'sub sqlite/backup/restore-drill.sh "foreign_key_check" "foreign_key_chk" all'
mut METRICS 'sub sqlite/observability/collect.py "g(\"sqlite_up\"" "#g(\"sqlite_up\"" '
mut ALERT-TEST 'sub sqlite/observability/alerts/sqlite.rules.test.yml "alertname: SqliteBackupStale" "alertname: SqliteBackupStaleX" all'
mut RUNBOOK 'sub sqlite/observability/RUNBOOK.md "## SqliteCollectorStale" "## SqliteCollectorStalee"'
# --- behaviour tests of the runner, the collector and the gate; each mutation must turn a named case RED
M=sqlite/bootstrap/migrate.py
G=sqlite/gates/explain-check.py
bmut drop drop-referenced-without-child-rows-refused 'sub $M "hit = sorted(set(dropped_tables(text)) & referenced_tables(conn))" "hit = []"'
bmut drop drop-parse 'sub $M "j += 2
            name, _ = ident(tk, j)" "j += 3
            name, _ = ident(tk, j)"'
bmut drop "drop-parse DROP TABLE main.items" 'sub $M "name, j = tk[j + 1][1], j + 2" "name, j = name, j + 2"'
bmut refuse directive-list-form-refused 'sub $M "probs = directive_problems(text)" "probs = []"'
bmut refuse directive-typo-table-refused 'sub $M "for t in sorted(declared - {k.lower() for k in before}):" "for t in []:"'
bmut drop loss-g1-update-exempts-nothing 'sub $M "        elif w[i:i + 2] == [\"DROP\", \"TABLE\"]:" "        elif w[i:i + 1] == [\"UPDATE\"]:
            j = i + 1
        elif w[i:i + 2] == [\"DROP\", \"TABLE\"]:"'
bmut drop loss-g3-subquery-exempts-nothing 'sub $M "if name: out.add(name.lower())" "if name: out |= names_in(st)"'
bmut drop normal-mode-silent-cascade-fails 'sub $M "gone < n and" "False and"'
bmut rebuild rebuild-named-table-loss-fails 'sub $M "gone < n and" "False and"'
bmut rebuild rebuild-declared-loss-allowed 'sub $M "t.lower() not in declared and" "True and"'
bmut rebuild rebuild-orphaning-leaves-db-unchanged 'sub $M "if viol: raise RuntimeError" "if False: raise RuntimeError"'
bmut rebuild rebuild-mode-applies 'sub $M "\"OFF\" if rebuild else \"ON\"" "\"ON\""'
bmut rebuild rebuild-normal-mode-refused 'sub $M "hit = sorted(set(dropped_tables(text)) & referenced_tables(conn))" "hit = []"'
bmut refuse refuse-commit-db-identical 'sub $M "if first in TXN_WORDS:" "if False:" && sub $M "conn.set_authorizer(guard)" "pass" && sub $M "return f, \"UNKNOWN-STATEMENT\", " "return f, None, \"\" if 1 else "'
bmut refuse refuse-pragma-fk 'sub $M "elif first == \"PRAGMA\":" "elif first == \"PRAGMAX\":" && sub $M "conn.set_authorizer(guard)" "pass" && sub $M "return f, \"UNKNOWN-STATEMENT\", " "return f, None, \"\" if 1 else "'
bmut refuse refuse-attach 'sub $M "(\"ATTACH\", \"DETACH\", \"VACUUM\")" "(\"DETACH\", \"VACUUM\")" && sub $M "conn.set_authorizer(guard)" "pass" && sub $M "return f, \"UNKNOWN-STATEMENT\", " "return f, None, \"\" if 1 else " && sub sqlite/bootstrap/migrate_policy.py "(\"ATTACHED\", 0)" "(\"ATTACHED\", 10)"'
bmut refuse refuse-dot 'sub $M "elif tk[0] == (\"p\", \".\"):" "elif False:"'
bmut refuse refuse-load-extension 'sub $M "t[1].lower() == \"load_extension\"" "t[1].lower() == \"load_extensionx\"" && sub $M "conn.set_authorizer(guard)" "pass"'
bmut refuse keywords-in-comments-strings-triggers-accepted 'sub $M "if first in TXN_WORDS:" "if any(w in st.upper() for w in TXN_WORDS):"'
bmut race:two two-migrators-both-exit-0 'sub $M "applied = read_ledger(conn, fl, mdir)" "applied = {v: None for v in peek}"'
bmut race:hook runner-signals-ready-and-locked 'sub scripts/tests/sqlite-migrate-runner.py "open(ready, \"a\").close()" "pass"'
bmut race:hook shipped-migrate-has-no-test-hook 'sub $M "conn = sqlite3.connect(db, isolation_level=None)" "conn = sqlite3.connect(db, isolation_level=None); os.environ.get(\"MIGRATE_TEST_READY_FILE\")"'
bmut race:hook migrator-blocks-on-the-write-lock-until-released 'sub $M "conn.execute(\"BEGIN IMMEDIATE\"), \"write lock\")" "conn.execute(\"BEGIN\"), \"write lock\")"'
bmut race:hook migrator-blocks-on-the-write-lock-until-released 'sub scripts/tests/sqlite-migrate-runner.py "open(ready, \"a\").close()" "open(ready, \"a\").close(); open(ready + \".locked\", \"a\").close()"'
bmut race:hook runner-sees-begin-behind-comments 'sub scripts/tests/sqlite-migrate-runner.py "LEAD.sub(\"\", stmt, count=1).upper()" "stmt.lstrip().upper()"'
bmut race:two two-migrators-signal-ready 'sub $M "retry(lambda: conn.execute(\"BEGIN IMMEDIATE\"), \"write lock\")" "sys.exit(0)"'
bmut race:park park-late-migrator-exit-0-applies-nothing 'sub $M "applied = read_ledger(conn, fl, mdir)" "applied = {v: None for v in peek}"'
bmut race:park park-b-migrates-fully-while-a-is-parked 'sub scripts/tests/sqlite-migrate-runner.py "while not os.path.exists(gate) and time.time() < t_end: time.sleep(0.001)" "pass"'
bmut race:retry retry-recovers-after-busy 'sub $M "def retry(fn, what, limit=30.0):" "def retry(fn, what, limit=30.0):
    return fn()"'
bmut race:retry retry-gives-up-with-a-clean-message 'sub $M "raise SystemExit(\"migrate: %s: the database stayed locked" "raise RuntimeError(\"migrate: %s: the database stayed locked"'
part c   # the collector and the EXPLAIN-gate seed groups
bmut collector collector-missing-db-up-0 'sub sqlite/observability/collect.py "?mode=ro" "?mode=rwc"'
# the policy group: a rule broken in the module turns its row red; a mutant that is not caught, a broken control and a no-op edit are all caught by the harness itself
bmut seed:hard seed-hard-schema-seeded 'sub $G "if r[6] == 0]" "if True]"'
bmut seed:unseedable seed-unseedable-table-in-a-query-fails-with-hint 'sub $G "if t_ in unseeded:" "if False:"'
bmut seed:unseedable seed-file-supplies-the-rows 'sub $G "\"seed\", t + \".sql\"" "\"seedx\", t + \".sql\""'
bmut seed:plan plan-table-not-listed-fails 'sub $G "if t_ not in hot and t_ not in scanok:" "if False:"'
bmut seed:plan plan-uses-must-be-an-index-the-plan-names 'sub $G "if u not in used:" "if False:"'
bmut seed:plan plan-automatic-index-counts-as-a-scan 'sub $G "auto = \" USING AUTOMATIC \" in p" "auto = False"'
bmut seed:plan plan-automatic-index-waived-by-scan-ok 'sub $G "if exp.get(\"allow-scan\") == \"yes\" or tab in scanok: continue" "if exp.get(\"allow-scan\") == \"yes\": continue"'
bmut seed:scanok scan-ok-without-reason-fails 'sub $G "if not why.strip(): fail(" "if False: fail("'
part a   # the batch-isolation pairs; with the policy group, the control, the keeps and the count hook (the behaviour suite moved to part c, p156)
batchpair batch-isolation ':'
batchpair batch-isolation ':' same patch
batchpair batch-isolation-in-process 'sub scripts/sqlite-check.sh "FORK = 1" "FORK = 0"' differ imports
batchpair batch-isolation-in-process 'sub scripts/sqlite-check.sh "FORK = 1" "FORK = 0"' differ patch
# keeps: a LEGITIMATE edit must stay green (run serially, counted like a mutation)
keeps=0
keep() { # keep 'shell edit'
  keeps=$((keeps+1)); kown[keeps]=$CURPART; owns "$CURPART" || return 0; ownk=$((ownk+1)); [ -z "$CNT" ] || return 0; local d="$T/k$keeps" o; rm -rf "$d"; mkdir -p "$d"; cp -R "$MOD/." "$d/"
  if ! (cd "$d" && eval "$1") 2>"$T/kerr"; then echo "FAIL keep: edit did not apply: $(head -c 150 "$T/kerr")"; failed=$((failed+1)); rm -rf "$d"; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$d" 2>&1)
  if grep -q '^FAIL 0$' <<<"$o"; then ok=$((ok+1)); echo "GREEN ok-edit"; else failed=$((failed+1)); echo "FAIL keep: a legitimate edit went red: $(head -n 2 <<<"$o" | head -c 200)"; fi
  rm -rf "$d"
}
part a   # the keeps run serially after the batch
keep 'sub sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts: []" "exp_alerts: [ ]" all'
keep 'sub sqlite/observability/alerts/sqlite.rules.test.yml "exp_alerts: []" "exp_alerts: []  # quiet" all'
fixedn=0; for _p in "$CTL_PART" "$BEH_PART" "$HOOK_PART"; do ! owns "$_p" || fixedn=$((fixedn+1)); done
if [ -n "$CNT" ]; then
  if [ -n "${SQLITE_SELFTEST_OWNERS:-}" ]; then
    echo "owner control $CTL_PART"; echo "owner behaviour $BEH_PART"; echo "owner selftest-count $HOOK_PART"
    for _i in $(seq 1 "$idx"); do echo "owner case$_i ${owner[_i]}"; done
    for _i in $(seq 1 "$keeps"); do echo "owner keep$_i ${kown[_i]}"; done
  fi
  echo "would run: $((fixedn + ownn + ownk)) ok"; exit 0   # control + behaviour suite + every owned mut/bmut/keep + the count-hook case
fi
wait ${mutpids[@]+"${mutpids[@]}"}       # the mutated copies are built; the behaviour suite and the bmut jobs keep running while the batch checks them
batch_judge
wait
# tally: every launched job must have produced a verdict; a job that died without a result file is a failure naming it
launched=$((ownn + ownk))                           # every owned mutation and keep, plus the control and the behaviour suite when this part owns them
! owns "$CTL_PART" || launched=$((launched+1))
! owns "$BEH_PART" || launched=$((launched+1))
failnames=()
res_of() { # res_of FILE LABEL: one verdict per job
  if [ ! -s "$1" ]; then echo "FAIL $2: no result (the job died before writing one)"; failed=$((failed+1)); failnames+=("$2: no result"); return; fi
  cat "$1"
  if grep -q '^FAIL' "$1"; then failed=$((failed+1)); failnames+=("$2: $(grep -m1 '^FAIL' "$1" | cut -c1-110)"); else ok=$((ok+1))
    # p760: evidence line for scripts/mutation-proof-check.sh: only a RED verdict (mutant applied, parsed, exact `FAIL <RULE>:` line seen, no disagreement)
    case $(head -n 1 "$1") in "RED  "*) echo "MUTATION-RED: $2" ;; esac
  fi
}
! owns "$BEH_PART" || res_of "$T/resB" behaviour
for r in $(seq 1 "$idx"); do [ -n "${isown[r]:-}" ] || continue; res_of "$T/res$r" "mutation #$r (${mutnames[$r]})"; done
if [ $((ok + failed)) != "$launched" ]; then echo "FAIL tally: $ok ok + $failed failed != $launched launched"; failed=$((failed+1)); fi
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run reported, itself included
if owns "$HOOK_PART"; then
_hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
if [ "$_hook" = "$((ok + failed + 1))" ]; then ok=$((ok+1)); echo "PASS selftest-count: the count hook equals this run, every case reported once"
else failed=$((failed+1)); echo "FAIL selftest-count: hook says '$_hook', this run reported $((ok + failed))"; fi
fi
# the last lines name every failing job, so a bare "N ok, 1 failed" never has to be chased through the log
for n in ${failnames[@]+"${failnames[@]}"}; do echo "failed: $n"; done
echo "$ok ok, $failed failed"
[ "$failed" = 0 ]
