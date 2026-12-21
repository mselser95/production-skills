#!/usr/bin/env bash
# shellcheck disable=SC2016  # the mutation anchors are literal text, never expanded
# dynamodb-selftest.sh - hermetic: drives scripts/dynamodb-check.sh over a scratch copy of the real module, ONE OR MORE MUTATIONS PER RULE.
# Each mutation is asserted APPLIED (an absent anchor is a failure, never a silent pass) and must make the check exit non-zero with a
# `FAIL <RULE>:` line naming its rule. The unmutated control must be green, and GREEN mutations (a Scan marked as an offline job with a reason in dynamodb/offline/, a call written with keyword arguments) prove the gate is not simply refusing everything. Bash + python3 + coreutils only; no docker, no emulator.
# Prints `N ok, M failed`; exit 1 on any failure.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/dynamodb-check.sh
if [ -f "$MOD/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` and exit. N is counted by the SAME helpers that drive the full run (every verdict, mutation, behaviour case and recorder
# case adds one to `would` instead of running), under the SAME --manifest condition, so the hook and the real "N ok" cannot drift apart.
CNT=${SELFTEST_COUNT_ONLY:-}; would=0
cnt() { [ "$CNT" = 1 ] || return 1; would=$((would+1)); return 0; }
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/dynamodb-selftest.XXXXXX")
cleanup() {
  local p
  for p in "${JP[@]:-}"; do [ -z "$p" ] || kill "$p" 2>/dev/null; done   # a run cut short leaves no job behind
  case $SCRATCH in */dynamodb-selftest.*) rm -rf -- "$SCRATCH" ;; esac
}
trap cleanup EXIT
ok=0; failed=0; idx=0
# BEHAVIOUR_CASES is hard-coded on purpose: a suite that silently loses or gains a test fails here until the number is updated.
BEHAVIOUR_CASES=9

# ---- the job pool. Every case (a mutation, the control, a list check, a recorder case) is a JOB: a background subshell with its OWN scratch directory ($JD/j<n>, removed when it ends) and
# its own copy of the module, so no two jobs write the same path. A job prints to <n>.out and writes its tally (`ok failed`) to <n>.tmp, renamed to <n>.res as its LAST act; the parent replays
# the outputs IN CALL ORDER (identical to the serial run) and adds the tallies to its own. A job that ends without a .res (crash, `exit`, SIGKILL) is a FAIL, and so is a .res that does not parse.
# SELFTEST_JOBS=<n> is the width (default nproc, at most 4; 1 = serial). SELFTEST_ONLY=<regex> runs only the cases whose call text (rule and label) matches, and fails when it matches none.
# The pool is a FIFO of tokens (no `wait -n`); a job's EXIT trap returns its token. SELFTEST_COUNT_ONLY=1 spawns nothing: the case helpers only count.
# On a bash without BASHPID (3.2) the control takeover does not fire: a dead control owner ends in the 300 s "did not finish" message, loud and not silent.
# The control lock is a noclobber redirect because `mkdir` from uutils coreutils (the Ubuntu 26.04 CI image) can report success to several racing callers.
JD=$SCRATCH/jobs; CTL_D=; JN=0; JP=(); JDESC=(); QK=(); QV=(); QP=0; CTLD=$JD/ctl
if [ "$CNT" != 1 ]; then
  mkdir -p "$CTLD"
  width=${SELFTEST_JOBS:-}
  if [[ ! $width =~ ^[1-9][0-9]*$ ]]; then
    width=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
    [[ $width =~ ^[1-9][0-9]*$ ]] || width=2
    [ "$width" -le 4 ] || width=4
  fi
  mkfifo "$JD/tok" && exec 3<>"$JD/tok" || { echo "FAIL harness: the job-pool fifo could not be made" >&2; exit 2; }
  rm -f "$JD/tok"
  for ((tokn = 0; tokn < width; tokn++)); do printf x >&3; done
fi
# emit TEXT: a line of the PARENT (a harness failure), queued so it prints in call order with the jobs' output
emit() { QK+=(T); QV+=("$1"); drain 0; }
# drain BLOCK: print the finished prefix of the queue; BLOCK=1 waits for every job
drain() {
  local block=$1 k v a b
  while [ "$QP" -lt "${#QK[@]}" ]; do
    k=${QK[QP]}; v=${QV[QP]}
    if [ "$k" = T ]; then printf '%s\n' "$v"
    else
      if [ ! -e "$JD/$v.res" ]; then
        [ "$block" = 1 ] || return 0
        [ -z "${JP[v]:-}" ] || wait "${JP[v]}" 2>/dev/null
      fi
      if [ -e "$JD/$v.res" ] && read -r a b <"$JD/$v.res" && [[ $a =~ ^[0-9]+$ && $b =~ ^[0-9]+$ ]]; then
        cat "$JD/$v.out"; ok=$((ok + a)); failed=$((failed + b))
      else
        cat "$JD/$v.out" 2>/dev/null
        failed=$((failed + 1)); echo "FAIL harness: the job for '${JDESC[v]}' ended without a result (crashed, exited, or its result did not parse)"
      fi
      unset "JP[$v]"
    fi
    QP=$((QP + 1))
  done
}
# take_token: one pool token. A job killed with SIGKILL cannot return its token: when the read times out and no job is alive any more the token is lost for good; say so and put a new one in
take_token() {
  local v
  until read -r -n 1 -t 5 -u 3 _; do
    for v in "${!JP[@]}"; do kill -0 "${JP[v]}" 2>/dev/null && continue 2; unset "JP[$v]"; done
    failed=$((failed + 1)); emit "FAIL harness: the pool lost a token (a job was killed without returning it)"; printf x >&3
  done
}
# job_body N FN ARGS: runs in the job, with its own scratch directory and tally
job_body() {
  local n=$1 jt=$JD/j$1; shift
  ok=0; failed=0; SCRATCH=$jt; export TMPDIR=$jt/tmp; mkdir -p "$TMPDIR"
  "$@"
  rm -rf -- "$jt"
  if [ "${SELFTEST_PLANT:-}" = drop ] && [ "$n" = 0 ]; then return 0; fi   # selftest-of-the-selftest (_collect_meta): this job's result never arrives
  printf '%s %s\n' "$ok" "$failed" >"$JD/$n.tmp" && mv "$JD/$n.tmp" "$JD/$n.res"
}
# dispatch DESC FN ARGS: start FN as a pooled job (blocks while the pool is full)
dispatch() {
  local desc=$1 n=$JN; shift
  [ -z "${SELFTEST_ONLY:-}" ] || [[ $desc =~ $SELFTEST_ONLY ]] || return 0
  JN=$((n + 1)); QK+=(J); QV+=("$n"); JDESC[n]=$desc
  drain 0
  take_token
  mkdir -p "$JD/j$n"
  ( trap 'printf x >&3' EXIT; job_body "$n" "$@" >"$JD/$n.out" 2>&1 ) &   # the EXIT trap returns the token on exit, failure and SIGTERM
  JP[n]=$!
}
# flush_jobs: wait for every job, print what is left, and fail a SELFTEST_ONLY that matched nothing
flush_jobs() {
  drain 1
  if [ -n "${SELFTEST_ONLY:-}" ] && [ "$JN" = 0 ]; then failed=$((failed + 1)); echo "FAIL harness: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; fi
}
# ctl KEY RUNFN ARGS: the control, asked ONCE per KEY across all jobs. The first job to ask runs RUNFN (and records its pid); the others wait for the verdict in $CTLD ($d/why holds the reason).
# A job that owns the control and dies without a verdict is replaced: one waiter takes it over.
# lock_take FILE: an atomic first-one-wins (a noclobber redirect opens with O_EXCL; no external tool, no mkdir)
lock_take() { ( set -C; : >"$1" ) 2>/dev/null; }
ctl() {
  local k=$1 h d i me=${BASHPID:-$$} op; shift
  h=$(printf '%s' "$k" | cksum); h=${h// /-}; d=$CTLD/$h; CTL_D=$d
  mkdir -p "$d"
  if lock_take "$d/lock"; then echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
  for ((i = 0; i < 3000; i++)); do
    [ -e "$d/ok" ] && return 0
    [ -e "$d/bad" ] && return 1
    op=$(cat "$d/pid" 2>/dev/null)
    if [ -n "$op" ] && ! kill -0 "$op" 2>/dev/null && lock_take "$d/claim-$op"; then [ -e "$d/ok" ] && return 0; [ -e "$d/bad" ] && return 1; echo "$me" >"$d/pid.$me" && mv "$d/pid.$me" "$d/pid"; ctl_run "$d" "$@"; return; fi
    /bin/sleep 0.1
  done
  echo "control $k did not finish within 300 s (its job is slow or hung)" >"$d/why.late"; return 1
}
ctl_run() { local d=$1; shift; if "$@" >"$d/why.tmp" 2>&1; then : >"$d/ok"; return 0; fi; mv "$d/why.tmp" "$d/why"; : >"$d/bad"; return 1; }

# edit DIR FILE OLD NEW [OLD NEW ...]: literal first-occurrence replacements, every anchor must exist (exit 1 otherwise).
edit() {
  python3 -I -B - "$@" <<'PY'
import sys
d, f, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
p = d + "/" + f
s = open(p).read()
for i in range(0, len(rest), 2):
    if rest[i] not in s:
        sys.exit("anchor not found in %s: %s" % (f, rest[i]))
    s = s.replace(rest[i], rest[i + 1], 1)
open(p, "w").write(s)
PY
}
# edit1 DIR FILE OLD NEW [OLD NEW ...]: like edit, but each OLD must occur EXACTLY ONCE and not inside a comment (the text before it on its line has no `#`); anything else is an exit 1.
edit1() {
  python3 -I -B - "$@" <<'PY'
import sys
d, f, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
p = d + "/" + f
s = open(p).read()
for i in range(0, len(rest), 2):
    if s.count(rest[i]) != 1:
        sys.exit("anchor occurs %d times (want exactly once) in %s: %s" % (s.count(rest[i]), f, rest[i]))
    at = s.index(rest[i])
    if "#" in s[s.rfind("\n", 0, at) + 1:at]:
        sys.exit("anchor sits in a comment in %s: %s" % (f, rest[i]))
    s = s.replace(rest[i], rest[i + 1], 1)
open(p, "w").write(s)
PY
}
# jedit DIR FILE 'python statements editing d': loads the JSON file as d, runs the statements, writes it back.
jedit() {
  python3 -I -B - "$1" "$2" "$3" <<'PY'
import json, sys
p = sys.argv[1] + "/" + sys.argv[2]
d = json.load(open(p))
exec(sys.argv[3])
json.dump(d, open(p, "w"), indent=1)
PY
}
fresh() { local d=$SCRATCH/m$1; mkdir -p "$d"; cp -R "$MOD/." "$d/"; echo "$d"; }
verdict() { # verdict LABEL RULE WANT(red|green) DIR
  local out rc
  out=$(bash "$4/scripts/dynamodb-check.sh" ${MANI:+"$MANI"} --root "$4" --only "$2" 2>&1); rc=$?
  if [ "$3" = red ]; then
    if [ "$rc" != 0 ] && [[ $out == *"FAIL $2:"* ]]; then ok=$((ok+1)); echo "RED  $1  -> $(head -n 1 <<<"$out" | cut -c1-150)"; else failed=$((failed+1)); echo "FAIL $1: expected FAIL $2, got rc=$rc: $(head -n 2 <<<"$out")"; fi
    [ "$rc" != 0 ] && [[ $out == *"FAIL $2:"* ]] && echo "MUTATION-RED: $1"
  else
    if [ "$rc" = 0 ] && [[ $out == *"FAIL 0"* ]]; then ok=$((ok+1)); echo "GREEN $1"; else failed=$((failed+1)); echo "FAIL $1: expected green, got rc=$rc: $(head -n 2 <<<"$out")"; fi
  fi
}
# _mutate WANT KIND IDX RULE LABEL ARGS...: the job body of every mutation helper. KIND edit (FILE OLD NEW ...) | jedit (FILE 'python') | sh ('shell run in the copy')
_mutate() {
  local want=$1 kind=$2 i=$3 r=$4 l=$5 d err; shift 5
  d=$(fresh "$i")
  case $kind in
    edit) err=$(edit "$d" "$@" 2>&1) ;;
    edit1) err=$(edit1 "$d" "$@" 2>&1) ;;
    jedit) err=$(jedit "$d" "$@" 2>&1) ;;
    sh) err=$(cd "$d" && eval "$1" 2>&1) ;;
  esac || { failed=$((failed+1)); echo "FAIL $l: mutation did not apply: $err"; return; }
  verdict "$r: $l" "$r" "$want" "$d"
}
# mut RULE LABEL FILE OLD NEW [OLD NEW ...]   |   jmut RULE LABEL FILE 'code'   |   shmut RULE LABEL 'shell in the copy'   |   gmut/gshmut: like mut/shmut, expect green
mut()    { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate red edit "$idx" "$@"; }
mut1()   { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate red edit1 "$idx" "$@"; }
gmut1()  { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate green edit1 "$idx" "$@"; }
gmut()   { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate green edit "$idx" "$@"; }
jmut()   { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate red jedit "$idx" "$@"; }
gshmut() { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate green sh "$idx" "$@"; }
shmut()  { cnt && return; idx=$((idx+1)); dispatch "$1 $2" _mutate red sh "$idx" "$@"; }

_control() {
  local out rc
  out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$MOD" 2>&1); rc=$?
  if [ "$rc" = 0 ] && [[ $out == *"FAIL 0"* ]]; then ok=$((ok+1)); echo "PASS control: the real module is green"; else failed=$((failed+1)); echo "FAIL control: $(head -n 6 <<<"$out")"; fi
  _purity
}
# _purity: every rule runs three times over ONE context (forward, backward, shuffled) and must answer the same each time: a rule that edits what it was handed, or leaves state the next
# rule reads, fails here. Run on the real module AND on a wrecked copy (every file emptied), so "identical" is not "identically silent": the wrecked copy must yield at least 20 findings.
_purity() {
  local out rc d n
  out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$MOD" --purity 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == "PURE 22 rules, 0 findings, 3 runs" ]] || { failed=$((failed+1)); echo "FAIL control purity (real module): rc=$rc $(head -n 3 <<<"$out")"; return; }
  d=$(fresh purity); find "$d" -type f ! -path '*/.git/*' -exec sh -c ': > "$1"' _ {} \;
  out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$d" --purity 2>&1); rc=$?
  n=$(sed -n 's/^PURE 22 rules, \([0-9]*\) findings, 3 runs$/\1/p' <<<"$out")
  if [ "$rc" = 0 ] && [ "${n:-0}" -ge 20 ]; then echo "PASS control purity: 22 rules, 3 orders, $n findings on a wrecked copy, identical every time"; else failed=$((failed+1)); echo "FAIL control purity (wrecked copy): rc=$rc n=${n:-none} $(head -n 3 <<<"$out")"; fi
}
_listcheck() { # _listcheck LABEL TESTFILE WANT
  local n
  n=$(python3 -I -B "$MOD/scripts/tests/$2" --list 2>&1 | wc -l | tr -d ' ')
  if [ "$n" = "$3" ]; then ok=$((ok+1)); echo "PASS $1: $n tests"; else failed=$((failed+1)); echo "FAIL $1: $n tests, expected $3"; fi
}
if cnt; then :; else dispatch "control" _control; fi
if cnt; then :; else dispatch "behaviour list" _listcheck "behaviour list" dynamodb-behaviour-test.py "$BEHAVIOUR_CASES"; fi

BT=scripts/tests/dynamodb-behaviour-test.py
C=dynamodb/compose.yml
P=dynamodb/access/patterns.json
T=dynamodb/schemas/orders.table.json
# HYGIENE / FILES / MODULE-JSON
shmut HYGIENE "a .pyc in the tree" 'touch dynamodb/bootstrap/ddb.pyc'
shmut HYGIENE "a __pycache__ directory" 'mkdir scripts/__pycache__'
shmut FILES "a stray file" 'touch dynamodb/stray.txt'
shmut FILES "a missing policy" 'rm dynamodb/iam/migrator.policy.json'
[ -z "$MANI" ] || mut MODULE-JSON "language changed" module.json '"language":"dynamodb"' '"language":"zz"'
# REPO-YAML (an assembled repository)
shmut REPO-YAML "repo.yaml registers another unit" 'printf "units:\n  - id: other\n    kind: database\n    language: dynamodb\n    path: dynamodb\n" > repo.yaml'
shmut REPO-YAML "repo.yaml without the shared reader" 'printf "units:\n  - id: dynamodb\n    kind: database\n    language: dynamodb\n    path: dynamodb\n" > repo.yaml; rm scripts/repo_units.py'
# IMAGE-PIN
mut IMAGE-PIN "compose digest differs from the lock" $C 'sha256:6ada' 'sha256:6adb'
mut IMAGE-PIN "compose tag latest" $C 'dynamodb-local:3.3.2@sha256' 'dynamodb-local:latest@sha256'
mut IMAGE-PIN "lock digest malformed" dynamodb/image.lock 'dynamodb.digest = sha256:6ada' 'dynamodb.digest = sha256:zz'
mut IMAGE-PIN "verified_utc 2020" dynamodb/image.lock 'verified_utc = 2026-12-07' 'verified_utc = 2020-01-01'
mut IMAGE-PIN "wrong image name" dynamodb/image.lock 'dynamodb.image = amazon/dynamodb-local' 'dynamodb.image = other/dynamodb'
# COMPOSE
mut COMPOSE "read_only removed" $C '    read_only: true
' ''
mut COMPOSE "root user" $C 'user: "1000:1000"' 'user: "0:0"'
mut COMPOSE "privileged" $C '    read_only: true' '    privileged: true
    read_only: true'
mut COMPOSE "port on every interface" $C '    read_only: true' '    ports: ["0.0.0.0:8000:8000"]
    read_only: true'
mut COMPOSE "port without a loopback bind" $C '    read_only: true' '    ports: ["8000:8000"]
    read_only: true'
mut COMPOSE "cap_drop removed" $C '    cap_drop: [ALL]
' ''
mut COMPOSE "telemetry left on" $C '"-disableTelemetry", ' ''
mut COMPOSE "tmpfs without nosuid" $C 'exec,nosuid,nodev' 'exec,nodev'
mut COMPOSE "healthcheck removed" $C '    healthcheck:' '    healthcheckx:'
mut COMPOSE "pids limit removed" $C '    pids_limit: 256
' ''
mut COMPOSE "host network" $C '    read_only: true' '    network_mode: host
    read_only: true'
# TABLE
jmut TABLE "ttl disabled" $T 'd["ttl"]["enabled"] = False'
jmut TABLE "pitr off" $T 'd["point_in_time_recovery"] = False'
jmut TABLE "deletion protection off" $T 'd["deletion_protection"] = False'
jmut TABLE "provisioned without capacity" $T 'd["billing_mode"] = "PROVISIONED"'
jmut TABLE "billing mode missing" $T 'del d["billing_mode"]'
jmut TABLE "date-like partition key" $T 'd["key_schema"][0]["AttributeName"] = "created_date"; d["attribute_definitions"][0]["AttributeName"] = "created_date"'
jmut TABLE "gsi projection ALL" $T 'd["global_secondary_indexes"][0]["Projection"] = {"ProjectionType": "ALL"}'
jmut TABLE "second gsi" $T 'g = dict(d["global_secondary_indexes"][0]); g["IndexName"] = "gsi2"; d["global_secondary_indexes"].append(g)'
jmut TABLE "gsi key attribute undefined" $T 'd["attribute_definitions"] = [a for a in d["attribute_definitions"] if a["AttributeName"] != "GSI1SK"]'
jmut TABLE "item size cap changed" $T 'd["item_size_max_bytes"] = 4096000'
jmut TABLE "billing decision rule dropped" $T 'd["billing_decision"] = "on demand"'
jmut TABLE "key schema without a sort key" $T 'd["key_schema"] = d["key_schema"][:1]'
mut TABLE "apply never sets point-in-time recovery" dynamodb/bootstrap/apply_tables.py 'call("UpdateContinuousBackups"' 'call("NoUpdateContinuousBackups"'
mut TABLE "apply never sends deletion protection" dynamodb/bootstrap/apply_tables.py '"DeletionProtectionEnabled": schema["deletion_protection"]}' '"DeletionProtectionOff": schema["deletion_protection"]}' '{"TableName": name, "DeletionProtectionEnabled": schema["deletion_protection"]}' '{"TableName": name}'
mut TABLE "apply swallows every DdbError" dynamodb/bootstrap/apply_tables.py '            raise   # only' '            pass   # only'
# ACCESS: data
jmut ACCESS "operation Scan" $P 'd["patterns"][1]["operation"] = "Scan"'
jmut ACCESS "gsi pattern asks for a consistent read" $P 'd["patterns"][2]["consistent_read"] = True'
jmut ACCESS "pattern names a missing test" $P 'd["patterns"][0]["test"] = "test_nothing"'
jmut ACCESS "pattern key condition differs from test and README" $P 'd["patterns"][1]["key_condition"] = "PK = :pk"'
jmut ACCESS "query without a page limit" $P 'del d["patterns"][1]["page_limit"]'
jmut ACCESS "pattern on an undeclared index" $P 'd["patterns"][2]["index"] = "gsi9"'
jmut ACCESS "gsi orphaned" $P 'd["patterns"] = [p for p in d["patterns"] if p["index"] == "table"]'
mut ACCESS "README row disagrees on the operation" dynamodb/README.md '| A2 | list-customer-orders-newest-first | Query |' '| A2 | list-customer-orders-newest-first | GetItem |'
mut ACCESS "README row missing" dynamodb/README.md '| A5 | place-order-with-idempotency-token |' '| A5x | place-order-with-idempotency-token |'
# ACCESS: syntax tree (decoys and dead constants must not satisfy it)
mut ACCESS "decorator removed" $BT '@covers("A2")' ''
mut ACCESS "test queries another key condition" $BT '"KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10' '"KeyConditionExpression": "PK = :pk", "Limit": 10'
mut ACCESS "test drops the Limit" $BT '"Limit": 10,
' ''
mut ACCESS "test reads the wrong index" $BT '"IndexName": "gsi1_order_id", "KeyConditionExpression": "GSI1PK = :gpk",
                                            "Limit": 1' '"IndexName": "gsi9", "KeyConditionExpression": "GSI1PK = :gpk",
                                            "Limit": 1'
TOK='"ConditionExpression": "attribute_not_exists(PK) OR expires_at < :now", "ExpressionAttributeValues"'
mut ACCESS "decoy: real condition changed, the old text kept in a comment" $BT "$TOK" '"ConditionExpression": "attribute_not_exists(PK)",  # "ConditionExpression": "attribute_not_exists(PK) OR expires_at < :now"
                 "ExpressionAttributeValues"'
mut ACCESS "dead constant: the right literal sits in an unused dict, the call changed" $BT "$TOK" '"ConditionExpression": "attribute_not_exists(PK)", "ExpressionAttributeValues"' 'TABLE = "app_orders"' 'TABLE = "app_orders"
_UNUSED = {"ConditionExpression": "attribute_not_exists(PK) OR expires_at < :now"}'
A2Q='"KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,
                                  "ScanIndexForward"'
mut ACCESS "the right Query only under if False" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    if False:
        call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut ACCESS "the right Query only under if 1 == 2" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    if 1 == 2:
        call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut ACCESS "the right Query in the else of a try that raises" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    try:
        raise ValueError("x")
    except ValueError:
        pass
    else:
        call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut ACCESS "the right Query after a break" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    for _i in range(1):
        break
        call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut ACCESS "the right Query under if not True" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    if not True:
        call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut NO-SCAN "a direct HTTP call around ddb.call" $BT 'def main(argv):' 'def _bad():
    import urllib.request
    urllib.request.urlopen("http://dynamodb:8000")


def main(argv):'
mut NO-SCAN "a raw socket" $BT 'def main(argv):' 'def _bad():
    import socket
    socket.create_connection(("dynamodb", 8000))


def main(argv):'
mut NO-SCAN "a forged record in a test" $BT 'def main(argv):' 'def _bad():
    SENT.append(("x", "Query", TABLE, "gsi1_order_id"))


def main(argv):'
mut NO-SCAN "the record cleared by a test" $BT 'def test_item_over_400kb_is_refused():' 'def test_item_over_400kb_is_refused():
    SENT.clear()'
mut NO-SCAN "the record written by the reader function" $BT '    sent = {(t, op, ix or "table", ex) for t, op, _tbl, ix, ex in SENT}' '    SENT.clear()
    sent = {(t, op, ix or "table", ex) for t, op, _tbl, ix, ex in SENT}'
mut NO-SCAN "the test name set by a test" $BT 'def test_item_over_400kb_is_refused():' 'def test_item_over_400kb_is_refused():
    begin_test("test_gsi_read_is_eventual_never_read_your_writes")'
mut NO-SCAN "the recorder touched from another module" dynamodb/bootstrap/apply_tables.py 'from ddb import DdbError, call  # noqa: E402' 'from ddb import DdbError, call  # noqa: E402
from ddb import SENT'
mut NO-SCAN "the endpoint reached through http.client in apply" dynamodb/bootstrap/apply_tables.py 'import json' 'import json
import http.client'
mut ACCESS "the right Query after assert False" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    assert False
    call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut ACCESS "the right Query after an if-True-return in the same block" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    if True:
        return
    call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
mut NO-SCAN "os.system in a test" $BT 'def main(argv):' 'def _bad():
    os.system("true")


def main(argv):'
mut NO-SCAN "setattr on the client module in a test" $BT 'def main(argv):' 'def _bad():
    import ddb as _d
    setattr(_d, "call", None)


def main(argv):'
mut NO-SCAN "sys.modules in a test" $BT 'def main(argv):' 'def _bad():
    sys.modules["ddb"] = None


def main(argv):'
gmut NO-SCAN "a store on sys (dont_write_bytecode) is not the client module" $BT 'def main(argv):' 'def _ok():
    sys.dont_write_bytecode = True


def main(argv):'
mut ACCESS "a call inside an assert does not count" $BT 'page = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,' 'page = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk", "Limit": 10,' 'def main(argv):' 'def _decoy():
    assert call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})


def main(argv):'
mut NO-SCAN "an attribute store on an imported module in a test" $BT 'def main(argv):' 'def _bad():
    import ddb
    ddb.call = lambda *a, **k: {}


def main(argv):'
mut NO-SCAN "import pty" $BT 'def main(argv):' 'def _bad():
    import pty


def main(argv):'
mut NO-SCAN "import multiprocessing" $BT 'def main(argv):' 'def _bad():
    import multiprocessing


def main(argv):'
mut NO-SCAN "from os import system" $BT 'def main(argv):' 'def _bad():
    from os import system


def main(argv):'
mut NO-SCAN "__dict__ of a module" $BT 'def main(argv):' 'def _bad():
    return sys.__dict__


def main(argv):'
mut LIVE "the behaviour command inside a function nobody calls" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-behaviour-test.py' 'never_called() {
  run_client scripts/tests/dynamodb-behaviour-test.py
}'
mut README "the not-a-sandbox statement dropped" dynamodb/README.md 'NOT a sandbox' 'a sandbox'
mut ACCESS "the right Query in a helper nothing calls" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' 'def main(argv):' 'def _never_called():
    call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})


def main(argv):'
mut ACCESS "the right Query after a return" $BT "$A2Q" '"KeyConditionExpression": "PK = :pk", "Limit": 10,
                                  "ScanIndexForward"' '    for total in (50, 53):' '    return
    call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10})
    for total in (50, 53):'
gmut ACCESS "a real call written with keyword arguments is read" $BT 'page = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,' 'page = call(op="Query", payload={"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,'
mut ACCESS "TableName not the pinned constant" $BT 'call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "edge"' 'call("PutItem", {"TableName": "other", "Item": order_item(cid, "edge"'
jmut ACCESS "A1 declares an eventual read while its test reads consistently" $P 'd["patterns"][0]["consistent_read"] = False'
mut ACCESS "the recorder call is dropped from ddb.call" dynamodb/bootstrap/ddb.py '    SENT.append((_current_test, op, payload.get("TableName"), payload.get("IndexName"), _expressions(payload, [])))
' ''
mut ACCESS "the recorder check is not run by main" $BT '        bad += check_recorded_operations()' '        bad += 0'
mut ACCESS "decoy: the call is moved behind a variable" $BT 'page = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,' 'req_ = {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,' '":prefix": s("ORDER#")}})
            pages += 1' '":prefix": s("ORDER#")}}
            page = call("Query", req_)
            pages += 1'
mut ACCESS "index query outside eventually()" $BT 'got = eventually(lambda: call("Query", {"TableName": TABLE, "IndexName": "gsi1_order_id", "KeyConditionExpression": "GSI1PK = :gpk",
                                            "Limit": 1, "ExpressionAttributeValues": {":gpk": s("ORDER#" + oid)}})["Items"])' 'got = call("Query", {"TableName": TABLE, "IndexName": "gsi1_order_id", "KeyConditionExpression": "GSI1PK = :gpk",
                                            "Limit": 1, "ExpressionAttributeValues": {":gpk": s("ORDER#" + oid)}})["Items"]'
mut ACCESS "a test tags a pattern that does not exist" $BT '@covers("A3")' '@covers("A3", "A99")'
# NO-SCAN
mut NO-SCAN "a Scan call in a test" $BT 'def main(argv):' 'def _bad():
    call("Scan", {"TableName": TABLE})


def main(argv):'
mut NO-SCAN "a scan() helper call" $BT 'def main(argv):' 'def _bad(client):
    client.scan(TableName=TABLE)


def main(argv):'
mut NO-SCAN "a dynamic operation name" $BT 'def main(argv):' 'def _bad():
    op = "Sc" + "an"
    call(op, {"TableName": TABLE})


def main(argv):'
mut NO-SCAN "a Scan with a reason too short" $BT 'def main(argv):' 'def _bad():
    call("Scan", {"TableName": TABLE})  # offline-job: x


def main(argv):'
mut NO-SCAN "a Scan in the apply script" dynamodb/bootstrap/apply_tables.py 'def main(argv):' 'def _bad():
    return call("Scan", {"TableName": "t"}, None)


def main(argv):'
mut NO-SCAN "a Scan in shell" scripts/dynamodb-live.sh 'echo "total' 'aws dynamodb scan --table-name app_orders
echo "total'
mut NO-SCAN "a valid offline-job marker in application code" dynamodb/bootstrap/ddb.py 'class DdbError' '# offline-job: nightly audit export to the warehouse
_X = "Scan"


class DdbError'
gshmut NO-SCAN "a Scan marked as an offline job with a reason, in dynamodb/offline/, stays allowed" 'mkdir dynamodb/offline && printf "# offline-job: nightly audit export to the warehouse\nOP = \"Scan\"\n" > dynamodb/offline/export.py'
mut NO-SCAN "keyword arguments with a reversed operation" $BT 'def main(argv):' 'def _bad():
    call(op="nacS"[::-1], payload={"TableName": TABLE})


def main(argv):'
mut NO-SCAN "an alias of call" $BT 'def main(argv):' 'def _bad():
    c = call
    c("nacS"[::-1], {"TableName": TABLE})


def main(argv):'
mut NO-SCAN "call imported under another name" $BT 'from ddb import SENT, DdbError, begin_test, call  # noqa: E402' 'from ddb import SENT, DdbError, begin_test, call  # noqa: E402
from ddb import call as _c'
mut NO-SCAN "getattr to reach call" $BT 'def main(argv):' 'def _bad():
    getattr(sys.modules["ddb"], "call")("x", {})


def main(argv):'
mut NO-SCAN "a starred call" $BT 'def main(argv):' 'def _bad(a):
    call(*a)


def main(argv):'
# EMULATOR-ONLY
mut EMULATOR-ONLY "another host allowed" dynamodb/bootstrap/ddb.py '"127.0.0.1")' '"127.0.0.1", "dynamodb.us-east-1.amazonaws.com")'
mut EMULATOR-ONLY "the host guard is disabled" dynamodb/bootstrap/ddb.py 'if host not in ALLOWED_HOSTS:' 'if host not in ALLOWED_HOSTS and False:'
mut EMULATOR-ONLY "the guard moved after the request" dynamodb/bootstrap/ddb.py '    host = urllib.parse.urlparse(url).hostname
    if host not in ALLOWED_HOSTS:
        raise SystemExit("refusing endpoint host %r: this client talks to the local emulator only (%s)" % (host, ", ".join(ALLOWED_HOSTS)))
' '    host = urllib.parse.urlparse(url).hostname
' 'except urllib.error.HTTPError as e:' 'except urllib.error.HTTPError as e:
        if host not in ALLOWED_HOSTS:
            raise SystemExit("late")'
mut EMULATOR-ONLY "an AWS SDK import" dynamodb/bootstrap/ddb.py 'import json' 'import json
import boto3'
# IAM
jmut IAM "dynamodb:* granted" dynamodb/iam/app.policy.json 'd["Statement"][0]["Action"] = ["dynamodb:*"]'
jmut IAM "Scan on the app role" dynamodb/iam/app.policy.json 'd["Statement"][0]["Action"].append("dynamodb:Scan")'
jmut IAM "a star resource" dynamodb/iam/app.policy.json 'd["Statement"][0]["Resource"] = ["*"]'
jmut IAM "a prefix wildcard action" dynamodb/iam/app.policy.json 'd["Statement"][0]["Action"] = ["dynamodb:Get*"]'
jmut IAM "a Condition block" dynamodb/iam/app.policy.json 'd["Statement"][0]["Condition"] = {"ForAllValues:StringLike": {"dynamodb:LeadingKeys": ["x"]}}'
jmut IAM "Effect Deny" dynamodb/iam/app.policy.json 'd["Statement"][0]["Effect"] = "Deny"'
jmut IAM "the index ARN on a write action" dynamodb/iam/app.policy.json 'd["Statement"][0]["Resource"].append("arn:aws:dynamodb:REGION:ACCOUNT_ID:table/app_orders/index/gsi1_order_id")'
jmut IAM "DeleteItem outside the app allowlist" dynamodb/iam/app.policy.json 'd["Statement"][0]["Action"].append("dynamodb:DeleteItem")'
jmut IAM "another table's ARN" dynamodb/iam/app.policy.json 'd["Statement"][0]["Resource"] = ["arn:aws:dynamodb:REGION:ACCOUNT_ID:table/other"]'
jmut IAM "DeleteTable for the migrator" dynamodb/iam/migrator.policy.json 'd["Statement"][0]["Action"].append("dynamodb:DeleteTable")'
jmut IAM "a non-dynamodb action" dynamodb/iam/offline-job.policy.json 'd["Statement"][0]["Action"].append("s3:GetObject")'
jmut IAM "the app role loses the index" dynamodb/iam/app.policy.json 'd["Statement"][1]["Resource"] = d["Statement"][1]["Resource"][:1]'
jmut IAM "NotPrincipal" dynamodb/iam/app.policy.json 'd["Statement"][0]["NotPrincipal"] = {"AWS": "x"}'
shmut IAM "a duplicate JSON key" 'printf "{\"Version\": \"2012-10-17\", \"Version\": \"2012-10-17\", \"Statement\": []}" > dynamodb/iam/migrator.policy.json'
# LIVE
mut LIVE "client container loses --read-only" scripts/dynamodb-live.sh '--read-only' '--read-write'
mut LIVE "an echo of the behaviour command instead of running it" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-behaviour-test.py' 'echo run_client scripts/tests/dynamodb-behaviour-test.py'
mut LIVE "the behaviour command wrapped in if false" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-behaviour-test.py' 'if false; then
run_client scripts/tests/dynamodb-behaviour-test.py
fi'
mut LIVE "the behaviour command swallowed by a heredoc" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-behaviour-test.py' ': <<NOPE
run_client scripts/tests/dynamodb-behaviour-test.py
NOPE'
mut LIVE "the live run no longer runs the behaviour tests" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-behaviour-test.py' 'true'
mut LIVE "the Makefile stops driving the selftest" dynamodb/Makefile 'dynamodb-selftest.sh' 'dynamodb-selftestx.sh'
# README
mut README "the not-provable section removed" dynamodb/README.md '## Not provable here' '## Elsewhere'
mut README "the alarm dimension rule dropped" dynamodb/README.md '`ThrottledRequests` per TableName AND Operation (one alarm per operation, or a metric-math SUM)' '`ThrottledRequests` per table'
mut README "an alarm dropped" dynamodb/README.md '| capacity headroom | `ConsumedReadCapacityUnits`, `ConsumedWriteCapacityUnits`' '| capacity headroom | `Consumed`' 'are table-level with TableName only and per index with TableName plus GlobalSecondaryIndexName' 'are table-level'
mut README "the access-pattern markers removed" dynamodb/README.md '<!-- access-patterns:begin -->' ''
mut README "the emulator-choice note dropped" dynamodb/README.md '**Emulator choice.**' '**Notes.**'
mut README "the swap point dropped" dynamodb/README.md 'Swap point:' 'Change:'
mut README "the licence-terms statement dropped" dynamodb/README.md "AWS's own terms for DynamoDB Local" "the terms"
mut README "the replay caller contract dropped" dynamodb/README.md '**Caller contract for a replay.**' '**Replay.**'
mut README "the token TTL warning dropped" dynamodb/README.md 'must therefore outlast' 'may be shorter than'
mut README "the concurrency caveat dropped" dynamodb/README.md 'under REAL concurrency' 'under load'
mut README "the ClientRequestToken difference dropped" dynamodb/README.md 'The place-order transaction does NOT send the API' 'The place-order transaction sends the API'
mut README "the no-credentials statement dropped" dynamodb/README.md 'The emulator accepts any credentials: the client sends' 'The emulator takes credentials: the client sends' 'the emulator accepts any credentials and never' 'the emulator takes credentials and never'

# RETRY / BATCH / MIGRATIONS (static rules) and the behaviour of the code they guard.
RT=dynamodb/bootstrap/retry.py
MG=dynamodb/bootstrap/migrate.py
MJ=dynamodb/migrations/0001_baseline.json
mut RETRY "attempts bound far too high" $RT 'MAX_ATTEMPTS = 5' 'MAX_ATTEMPTS = 500'
mut RETRY "attempts bound computed, not a literal" $RT 'MAX_ATTEMPTS = 5' 'MAX_ATTEMPTS = int(len("abc"))'
mut RETRY "total deadline far too long" $RT 'TOTAL_DEADLINE_S = 10.0' 'TOTAL_DEADLINE_S = 1000.0'
mut RETRY "base delay above the cap" $RT 'BASE_DELAY_S = 0.05' 'BASE_DELAY_S = 3.0'
mut RETRY "a conditional-check failure is no longer never-retried" $RT 'NEVER_RETRY = frozenset({"ValidationException", "ConditionalCheckFailedException", ' 'NEVER_RETRY = frozenset({"ValidationException", '
mut RETRY "a code is both retryable and never-retried" $RT 'RETRYABLE = frozenset({"ThrottlingException", ' 'RETRYABLE = frozenset({"ValidationException", "ThrottlingException", '
mut RETRY "the retry loop stops asking whether the write is safe" $RT 'if not is_retryable(e) or not write_is_retry_safe(op, payload, e, idempotent):' 'if not is_retryable(e):'
mut RETRY "the retry loop stops pausing within the deadline" $RT 'if budget.attempts >= budget.max_attempts or not _pause(budget, sleep, rng):' 'if budget.attempts >= budget.max_attempts:'
mut RETRY "a direct time.sleep in the pause" $RT '    sleep(delay)
    return True' '    time.sleep(delay)
    return True'
mut RETRY "the delay loses its cap" $RT 'min(MAX_DELAY_S, BASE_DELAY_S * 2 ** (budget.attempts - 1))' 'BASE_DELAY_S * 2 ** (budget.attempts - 1)'
mut RETRY "write safety no longer reads the idempotency token" $RT '"ClientRequestToken" in payload' '"Token" in payload'
gmut RETRY "a bound moved inside its range stays green" $RT 'MAX_ATTEMPTS = 5' 'MAX_ATTEMPTS = 7'
mut BATCH "batch_write_all returns with items left" $RT 'raise UnprocessedRemaining(pending, rounds)' 'return rounds'
mut BATCH "batch_get_all stops reading UnprocessedKeys" $RT '(out.get("UnprocessedKeys") or {})' '(out.get("Unprocessed") or {})'
mut BATCH "batch_write_all no longer loops" $RT 'while True:
        rounds += 1
        out = call_with_retry("BatchWriteItem"' 'if True:
        rounds += 1
        out = call_with_retry("BatchWriteItem"'
mut BATCH "a test sends a bare BatchWriteItem" $BT 'batch_write_all({TABLE: batch})' 'call("BatchWriteItem", {"RequestItems": {TABLE: batch}})'
mut NO-SCAN "an operation passed to call_with_retry that the check cannot read" $MG 'call_with_retry("DescribeTable", {"TableName": table}, **env.kw)' 'call_with_retry(OPX, {"TableName": table}, **env.kw)'
mut NO-SCAN "call_with_retry imported under another name" $MG 'from retry import call_with_retry  # noqa: E402' 'from retry import call_with_retry as cwr  # noqa: E402'
shmut MIGRATIONS "step numbering starts at 0002" 'mv dynamodb/migrations/0001_baseline.json dynamodb/migrations/0002_baseline.json && sed -i.x "s/0001/0002/" dynamodb/migrations/0002_baseline.json && rm dynamodb/migrations/0002_baseline.json.x'
shmut MIGRATIONS "a gap between steps" 'sed "s/0001/0003/" dynamodb/migrations/0001_baseline.json > dynamodb/migrations/0003_next.json'
shmut MIGRATIONS "no step file" 'rm dynamodb/migrations/0001_baseline.json'
gshmut MIGRATIONS "a second step with no gap stays green" 'sed "s/0001/0002/;s/baseline/next/" dynamodb/migrations/0001_baseline.json > dynamodb/migrations/0002_next.json'
jmut MIGRATIONS "a destructive action not declared destructive" $MJ 'd["action"] = "delete_gsi"'
jmut MIGRATIONS "an unknown action" $MJ 'd["action"] = "drop_table"'
jmut MIGRATIONS "a step with an extra key" $MJ 'd["note"] = "x"'
mut MIGRATIONS "index wait bound far too high" $MG 'GSI_WAIT_ATTEMPTS = 60' 'GSI_WAIT_ATTEMPTS = 100000'
mut MIGRATIONS "index wait becomes unbounded" $MG 'for _ in range(GSI_WAIT_ATTEMPTS):' 'while True:'
mut MIGRATIONS "claim loses its not-exists condition" $MG 'attribute_not_exists(step_id) OR ' ''
FIN=':applied, applied_at = :at",
                                       "ConditionExpression": "claim_token = :tok AND #st = :started"'
mut MIGRATIONS "record names the runner, not the claim token" $MG "$FIN" ':applied, applied_at = :at",
                                       "ConditionExpression": "runner = :me AND #st = :started"'
mut MIGRATIONS "record loses its claim token condition" $MG "$FIN" ':applied, applied_at = :at",
                                       "ConditionExpression": "#st = :started"'
mut RETRY "write safety trusts a bare condition" $RT 'return idempotent or "ClientRequestToken" in payload' 'return idempotent or "ConditionExpression" in payload or "ClientRequestToken" in payload'
mut RETRY "a cancelled transaction with no named reason is retryable" $RT 'return bool(codes) and all(c in CONFLICT_REASONS for c in codes)' 'return all(c in CONFLICT_REASONS for c in codes)'
mut RETRY "a not-applied code outside the retryable set" $RT 'NOT_APPLIED = frozenset({"ThrottlingException", ' 'NOT_APPLIED = frozenset({"NovelException", "ThrottlingException", '
mut RETRY "call_with_retry without a Budget" $RT 'budget = budget or Budget(clock, max_attempts, deadline_s)' 'budget = budget or object()'
mut MIGRATIONS "the claim is no longer rechecked before the action" $MG '            _still_mine(ledger, st, token, env)
' ''
mut MIGRATIONS "a failed action no longer releases the claim" $MG '            _release(ledger, st, token, env)
            raise' '            raise'
mut1 MIGRATIONS "release removed from the action path only" $MG '            _release(ledger, st, token, env)
            raise
        try:
            _finish(ledger, st, token, env)' '            raise
        try:
            _finish(ledger, st, token, env)'
mut1 MIGRATIONS "release removed from the finish path only" $MG '            _release(ledger, st, token, env)
            raise
        out.append(' '            raise
        out.append('
mut1 MIGRATIONS "_finish moved outside its try" $MG '        try:
            _finish(ledger, st, token, env)
        except Exception:' '        _finish(ledger, st, token, env)
        try:
            pass
        except Exception:'
mut1 MIGRATIONS "the action path releases only in a narrow except" $MG '            actions[st["action"]](st["params"], table, env)
        except Exception:
            _release(ledger, st, token, env)
            raise' '            actions[st["action"]](st["params"], table, env)
        except KeyError:
            _release(ledger, st, token, env)
            raise'
mut1 MIGRATIONS "the finish path releases only in a narrow except" $MG '            _finish(ledger, st, token, env)
        except Exception:' '            _finish(ledger, st, token, env)
        except KeyError:'
gmut1 MIGRATIONS "a narrow handler plus a broad one that releases stays green" $MG '            _finish(ledger, st, token, env)
        except Exception:' '            _finish(ledger, st, token, env)
        except KeyError:
            raise
        except Exception:'
gmut1 MIGRATIONS "an except tuple naming Exception stays green" $MG '            _finish(ledger, st, token, env)
        except Exception:' '            _finish(ledger, st, token, env)
        except (ValueError, Exception):'
gmut1 MIGRATIONS "the two handlers merged into one except stay green" $MG '            actions[st["action"]](st["params"], table, env)
        except Exception:
            _release(ledger, st, token, env)
            raise
        try:
            _finish(ledger, st, token, env)
        except Exception:' '            actions[st["action"]](st["params"], table, env)
            _finish(ledger, st, token, env)
        except Exception:'
gmut1 MIGRATIONS "one finally releasing for both stays green" $MG '            actions[st["action"]](st["params"], table, env)
        except Exception:
            _release(ledger, st, token, env)
            raise
        try:
            _finish(ledger, st, token, env)
        except Exception:' '            actions[st["action"]](st["params"], table, env)
            _finish(ledger, st, token, env)
        except Exception:' '            _release(ledger, st, token, env)
            raise
        out.append(' '            raise
        finally:
            _release(ledger, st, token, env)
        out.append('
mut MIGRATIONS "apply_schema lets SystemExit through" $MG 'except SystemExit as e:' 'except KeyError as e:'
mut MIGRATIONS "the fingerprint stops hashing referenced files" $MG 'for name, path in sorted(step_files(st).items()):' 'for name, path in []:'
mut MIGRATIONS "a conditional-check failure on the claim is no longer resolved by a read" $MG 'rec = _record(ledger, st["step"], env)   # our first attempt may have landed behind a lost response' 'rec = None   # our first attempt may have landed behind a lost response'
mut MIGRATIONS "destructive refusal loses its flag test" $MG 'if bad and not allow_destructive:' 'if bad:'
mut MIGRATIONS "an unconditioned ledger write appears" $MG 'def _record(ledger, step_id, env):' 'def _stray(ledger, env):
    call_with_retry("PutItem", {"TableName": ledger, "Item": {}}, **env.kw)


def _record(ledger, step_id, env):'
# IAM for the ledger
jmut IAM "migrator may write items in the data table" dynamodb/iam/migrator.policy.json 'd["Statement"][0]["Action"].append("dynamodb:PutItem")'
jmut IAM "migrator may alter the ledger table" dynamodb/iam/migrator.policy.json 'd["Statement"][1]["Action"].append("dynamodb:UpdateTable")'
jmut IAM "the app role reaches the ledger table" dynamodb/iam/app.policy.json 'd["Statement"][0]["Resource"].append("arn:aws:dynamodb:REGION:ACCOUNT_ID:table/app_orders_ledger")'
mut LIVE "the live run no longer runs the migration tests" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-migrations-test.py || rc=1' 'true'
mut LIVE "the live run no longer runs the retry tests" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-retry-test.py || rc=1' 'true'

# OBSERVABILITY: alerts, series lists, runbook, rule-test image. mut1/gmut1: every anchor must occur exactly once and outside a comment (an absent or repeated anchor is a failure);
# the two CLOUD cases on the metric lists use mut (anchor present): the statement they delete IS a header comment of a file that holds nothing else.
AL=dynamodb/observability/alerts; OBS=dynamodb/observability
RU=$AL/dynamodb.rules.yml; TU=$AL/dynamodb.rules.test.yml; CR=$AL/dynamodb-cloud-unverified.rules.yml; CU=$AL/dynamodb-cloud-unverified.rules.test.yml
RB=$OBS/RUNBOOK.md; RM=$OBS/required-metrics.txt; CM=$OBS/contract-metrics.txt; KM=$OBS/cloud-metrics.txt; IL=$OBS/image.lock
shmut FILES "the probe is missing" 'rm dynamodb/bootstrap/probe.py'
shmut FILES "the runbook is missing" 'rm dynamodb/observability/RUNBOOK.md'
shmut FILES "a stray rules file appears beside the two" 'touch dynamodb/observability/alerts/extra.rules.yml'
shmut FILES "the probe test is missing" 'rm scripts/tests/dynamodb-probe-test.py'
mut1 ALERTS "an expr spread over lines" $RU 'expr: dynamodb_probe_up == 0
' 'expr: |
          dynamodb_probe_up == 0
'
mut1 ALERTS "an alert without a for" $RU 'expr: dynamodb_probe_up == 0
        for: 5m
' 'expr: dynamodb_probe_up == 0
'
mut1 ALERTS "a severity that is neither warning nor critical" $RU 'expr: dynamodb_probe_up == 0
        for: 5m
        labels:
          severity: critical' 'expr: dynamodb_probe_up == 0
        for: 5m
        labels:
          severity: page'
mut1 ALERTS "an alert without a description" $RU '          description: "dynamodb_probe_up has been 0 for 5m' '          descr: "dynamodb_probe_up has been 0 for 5m'
mut1 ALERTS "a runbook anchor that is not the alert name" $RU 'RUNBOOK.md#dynamodbprobedown"' 'RUNBOOK.md#dynamodb-probe-down"'
mut1 ALERTS "two alerts with one name" $RU '- alert: DynamoDBProbeAbsent' '- alert: DynamoDBProbeDown'
gmut1 ALERTS "a for written in seconds is a duration" $RU 'expr: dynamodb_probe_up == 0
        for: 5m' 'expr: dynamodb_probe_up == 0
        for: 300s'
gmut1 ALERTS "an extra annotation is allowed" $RU 'RUNBOOK.md#dynamodbprobedown"' 'RUNBOOK.md#dynamodbprobedown"
          team: "db"'
mut1 PARITY "an alert reads a series no list names" $RU 'expr: dynamodb_probe_up == 0' 'expr: dynamodb_probe_upp == 0'
mut1 PARITY "a required series no alert reads and not dashboard-only" $RM 'dynamodb_migration_orphan_rows              # alert DynamoDBMigrationHistoryEdited' 'dynamodb_migration_orphan_rows              # alert DynamoDBMigrationHistoryEdited
dynamodb_orphan_series                      # nothing reads this'
mut1 PARITY "dashboard-only dropped from a series no alert reads" $RM '# dashboard-only: ItemCount' '# ItemCount'
mut1 PARITY "a required name the probe does not export" $RM 'dynamodb_migration_orphan_rows              # alert DynamoDBMigrationHistoryEdited' 'dynamodb_migration_orphan_rows              # alert DynamoDBMigrationHistoryEdited
dynamodb_ghost_series                       # dashboard-only: not exported'
mut1 PARITY "the probe exports a series required-metrics.txt does not list" dynamodb/bootstrap/probe.py '    ("dynamodb_migration_orphan_rows", "gauge",' '    ("dynamodb_extra_series", "gauge", "x"),
    ("dynamodb_migration_orphan_rows", "gauge",'
mut1 PARITY "the probe names a series outside FAMILIES" dynamodb/bootstrap/probe.py 'out.append(("dynamodb_table_present", lab, 0))' 'out.append(("dynamodb_table_presentt", lab, 0))'
mut1 PARITY "a contract name no alert reads" $CM 'dynamodb_client_requests_total                      # every request' 'dynamodb_client_unused_total                        # nothing reads this
dynamodb_client_requests_total                      # every request'
mut1 PARITY "dashboard-only on a contract name" $CM '# every request sent' '# dashboard-only: every request sent'
mut1 PARITY "a cloud alert reads a name outside cloud-metrics.txt" $CR 'aws_dynamodb_system_errors_sum) > 0' 'aws_dynamodb_system_errorz_sum) > 0'
mut1 PARITY "a series listed twice" $RM 'dynamodb_probe_up                           # probe read ok' 'dynamodb_probe_up                           # probe read ok
dynamodb_probe_up                           # again'
gmut1 PARITY "a reworded why in required-metrics.txt is fine" $RM '# probe read ok;' '# the probe read ok;'
mut1 TESTS "a quiet case with a bare exp_alerts" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown
        exp_alerts:'
mut1 TESTS "a quiet case with a null exp_alerts" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown
        exp_alerts: null'
mut1 TESTS "a quiet case with a ~ exp_alerts" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown
        exp_alerts: ~'
mut1 TESTS "a quiet case with the key omitted" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown'
gmut1 TESTS "a quiet case written [ ] is quiet" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown
        exp_alerts: [ ]'
gmut1 TESTS "a quiet case with a trailing comment is quiet" $TU 'alertname: DynamoDBProbeDown
        exp_alerts: []' 'alertname: DynamoDBProbeDown
        exp_alerts: [] # quiet on purpose'
mut1 TESTS "the firing case names another alert" $TU 'alertname: DynamoDBProbeDown
        exp_alerts:
' 'alertname: DynamoDBProbeDowns
        exp_alerts:
'
mut1 TESTS "the test file loads another rules file" $TU 'rule_files:
  - dynamodb.rules.yml' 'rule_files:
  - other.rules.yml'
mut1 TESTS "a cloud quiet case with a bare exp_alerts" $CU 'alertname: DynamoDBCloudSystemErrors
        exp_alerts: []' 'alertname: DynamoDBCloudSystemErrors
        exp_alerts:'
mut1 RUNBOOK "an alert with no runbook section" $RB '## DynamoDBProbeStale' '## DynamoDBProbeStalex'
mut1 RUNBOOK "a section without its Fix part" $RB '**Fix.** Restore the endpoint or the permission' '**Cure.** Restore the endpoint or the permission'
mut1 RUNBOOK "a section heading repeated" $RB '## DynamoDBProbeStale' '## DynamoDBProbeAbsent'
mut1 RUNBOOK "the stuck-migration section stops saying what never to re-run" $RB '**Do not.** Do not edit the ledger row or delete it. Do not run a destructive step with `--allow-destructive` to unblock; do not start two migrators by hand.' '**Do not.** Do not edit the ledger row or delete it; do not start two migrators by hand.'
mut1 RUNBOOK "a documentation-only section that does not say UNVERIFIED" $RB 'UNVERIFIED (names from documentation knowledge, not run here). `aws_dynamodb_system_errors_sum` above 0 for 5 minutes.' '`aws_dynamodb_system_errors_sum` above 0 for 5 minutes.'
mut1 RUNBOOK "the never-re-run rule leaves the preamble" $RB 'never re-run a migration step whose outcome is uncertain' 'rerun a migration step whose outcome is uncertain'
mut1 PROM-PIN "a short digest" $IL 'sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd' 'sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773c'
mut1 PROM-PIN "a floating tag" $IL 'prometheus.tag = v3.16.0' 'prometheus.tag = latest'
mut1 PROM-PIN "an unpinned exporter key appears" $IL 'prometheus.tag = v3.16.0' 'prometheus.tag = v3.16.0
exporter.image = percona/dynamodb_exporter'
mut1 PROM-PIN "a stale verification date" $IL 'verified_utc = 2026-12-07' 'verified_utc = 2020-01-01'
mut1 PROM-PIN "the Makefile no longer runs the cloud rule tests" dynamodb/Makefile '$(PROM) test rules /a/dynamodb-cloud-unverified.rules.test.yml' '$(PROM) check rules /a/dynamodb-cloud-unverified.rules.test.yml'
gmut1 PROM-PIN "a reworded comment in image.lock is fine" $IL '# (promtool check/test rules); scripts/module-rules-test.sh reads it from here.' '# (promtool check and test rules); scripts/module-rules-test.sh reads it from here.'
mut1 CLOUD "the documentation-only file loses its NOT RUN HERE header" $CR '# NOT RUN HERE: names from documentation knowledge. Alert rules' '# Alert rules'
mut1 CLOUD "a cloud alert that does not say UNVERIFIED" $CR '"UNVERIFIED: DynamoDB reports system errors"' '"DynamoDB reports system errors"' '"UNVERIFIED, names from documentation knowledge, not run here: SystemErrors above 0' '"names from documentation knowledge, not run here: SystemErrors above 0'
mut1 CLOUD "a cloud alert without the DynamoDBCloud prefix" $CR '- alert: DynamoDBCloudSystemErrors' '- alert: DynamoDBSystemErrorsX'
mut1 CLOUD "a cloud alert in the probe file" $RU '- alert: DynamoDBProbeStale' '- alert: DynamoDBCloudProbeStale'
mut CLOUD "contract-metrics.txt stops saying it is untested against a scrape" $CM 'promtool on synthetic series only' 'promtool'
mut CLOUD "cloud-metrics.txt loses its NOT RUN HERE statement" $KM 'NOT RUN HERE: names from documentation knowledge' 'run here: names from documentation'
mut1 README "an alert with no row in the alert table" dynamodb/README.md '| DynamoDBProbeStale | hermetic | `dynamodb_probe_scrape_timestamp_seconds` | 5m | warning |
' ''
mut1 README "a client alert claimed live" dynamodb/README.md '| DynamoDBClientThrottling | contract |' '| DynamoDBClientThrottling | live |'
mut1 README "a documentation-only alert claimed live" dynamodb/README.md '| DynamoDBCloudSystemErrors | docs |' '| DynamoDBCloudSystemErrors | live |'
mut1 README "the table says another for" dynamodb/README.md '`dynamodb_migration_steps{state="pending"}` | 1h | warning |' '`dynamodb_migration_steps{state="pending"}` | 2h | warning |'
mut1 README "the table lists an alert no rule defines" dynamodb/README.md '| DynamoDBProbeStale | hermetic |' '| DynamoDBProbeStaleX | hermetic |'
mut1 README "the probe-series section removed" dynamodb/README.md '## Probe series' '## Probe seriez'
mut1 README "the no-live-proof statement dropped" dynamodb/README.md 'no live proof exists' 'live proof exists'
mut1 README "the PITR-not-reported observation dropped" dynamodb/README.md 'point-in-time recovery is NOT reported' 'point-in-time recovery is reported'
mut1 README "the observability limits section removed" dynamodb/README.md '## What the observability pass does not prove' '## Observability caveats'
mut1 LIVE "the live run no longer runs the probe tests" scripts/dynamodb-live.sh 'run_client scripts/tests/dynamodb-probe-test.py || rc=1' 'true'

# BEHAVIOUR of retry.py / migrate.py: the hermetic suites run on an unmutated copy (control: green) and on the mutated copy (must be RED on a named test)
RTT=dynamodb-retry-test.py
MTT=dynamodb-migrations-test.py
RETRY_CASES=16
MIG_CASES=40
PROBE_CASES=28
for spec in "$RTT:$RETRY_CASES" "$MTT:$MIG_CASES" "dynamodb-probe-test.py:$PROBE_CASES"; do
  cnt && continue
  dispatch "${spec%%:*} list" _listcheck "${spec%%:*} list" "${spec%%:*}" "${spec##*:}"
done
# the control of a hermetic suite (the unmutated copy must be green) is the same for every mutation of that suite: asked once per (TESTFILE, FLAG), see ctl
_tctl() { local c out rc; c=$(fresh "c$1"); out=$(python3 -I -B "$c/scripts/tests/$2" ${3:+"$3"} 2>&1); rc=$?; tail -n 2 <<<"$out"; return "$rc"; }
_tmut() { # _tmut IDX LABEL TESTFILE FLAG MODFILE OLD NEW
  local i=$1 l=$2 tf=$3 fl=$4 d out rc err; shift 4
  if ! ctl "$tf|$fl" _tctl "$i" "$tf" "$fl"; then
    failed=$((failed+1)); echo "FAIL $l: the unmutated control is not green: $(cat "$CTL_D/why" "$CTL_D/why.late" 2>/dev/null | tail -n 2 | tr '\n' ' ')"; return
  fi
  d=$(fresh "$i")
  if ! err=$(edit "$d" "$@" 2>&1); then failed=$((failed+1)); echo "FAIL $l: mutation did not apply: $err"; return; fi
  out=$(DDB_TEST_FAILFAST=1 python3 -I -B "$d/scripts/tests/$tf" ${fl:+"$fl"} 2>&1); rc=$?   # a mutant is dead at its FIRST red test: the run stops there (the control above runs every test)
  if [ "$rc" != 0 ] && [[ $out == *"FAIL test_"* ]]; then ok=$((ok+1)); echo "RED  behaviour: $l -> $(grep -m1 '^FAIL' <<<"$out" | cut -c1-110)"; else failed=$((failed+1)); echo "FAIL $l: the suite stayed green or died without a named test: rc=$rc $(tail -n 2 <<<"$out")"; fi
  [ "$rc" != 0 ] && [[ $out == *"FAIL test_"* ]] && echo "MUTATION-RED: behaviour $l"
}
tmut() { cnt && return; idx=$((idx+1)); dispatch "behaviour $1" _tmut "$idx" "$@"; }
tmut "retry: attempts unbounded" $RTT "" $RT 'if budget.attempts >= budget.max_attempts or not _pause' 'if not _pause'
tmut "retry: deadline ignored" $RTT "" $RT 'if budget.clock() - budget.started + delay > budget.deadline_s:' 'if False:'
tmut "retry: any unknown error code is retried" $RTT "" $RT 'return err.code in RETRYABLE' 'return err.code not in NEVER_RETRY'
tmut "retry: an ambiguous failure of an unprotected write is retried" $RTT "" $RT 'return idempotent or "ClientRequestToken" in payload' 'return True'
tmut "retry: a bare condition counts as retry-safe" $RTT "" $RT 'return idempotent or "ClientRequestToken" in payload' 'return idempotent or "ConditionExpression" in payload or "ClientRequestToken" in payload'
tmut "retry: a throttled write is not retried" $RTT "" $RT 'if op not in WRITE_OPS or request_not_applied(err):' 'if op not in WRITE_OPS:'
tmut "retry: a failed condition beside a conflict is retried (all becomes any)" $RTT "" $RT 'return bool(codes) and all(c in CONFLICT_REASONS for c in codes)' 'return bool(codes) and any(c in CONFLICT_REASONS for c in codes)'
tmut "retry: a cancellation naming no reason is retried" $RTT "" $RT 'return bool(codes) and all(c in CONFLICT_REASONS for c in codes)' 'return all(c in CONFLICT_REASONS for c in codes)'
tmut "retry: a batch round starts a fresh budget" $RTT "" $RT 'idempotent=True, budget=budget)' 'idempotent=True)'
tmut "retry: UnprocessedItems dropped" $RTT "" $RT 'pending = {t: v for t, v in (out.get("UnprocessedItems") or {}).items() if v}' 'pending = {}'
tmut "retry: UnprocessedKeys dropped" $RTT "" $RT 'pending = {t: v for t, v in (out.get("UnprocessedKeys") or {}).items() if v.get("Keys")}' 'pending = {}'
tmut "retry: leftover batch work returned as done" $RTT "" $RT 'raise UnprocessedRemaining(pending, rounds)' 'return rounds'
tmut "retry: an attempt is not bounded by what is left of the deadline" $RTT "" $RT 'timeout=max(DEADLINE_OVERSHOOT_S, min(ATTEMPT_TIMEOUT_S, left))' 'timeout=ATTEMPT_TIMEOUT_S'
tmut "retry: the per-send timeout has no floor" $RTT "" $RT 'timeout=max(DEADLINE_OVERSHOOT_S, min(ATTEMPT_TIMEOUT_S, left))' 'timeout=min(ATTEMPT_TIMEOUT_S, left)'
tmut "retry: the end of the budget raises the bare last error" $RTT "" $RT 'raise BudgetExhausted(op, last, budget.attempts, budget.clock() - budget.started, ambiguous) from last' 'raise last'
tmut "retry: the budget end drops its cause" $RTT "" $RT 'budget.clock() - budget.started, ambiguous) from last' 'budget.clock() - budget.started, ambiguous) from None'
tmut "retry: a transport error is not retried" $RTT "" $RT 'except TRANSPORT_ERRORS as e:' 'except KeyError as e:'
tmut "retry: a transport error of a write that may not repeat is retried" $RTT "" $RT 'return op not in WRITE_OPS or idempotent or "ClientRequestToken" in payload' 'return True'
tmut "retry: any exception is treated as a transport error" $RTT "" dynamodb/bootstrap/ddb.py 'TRANSPORT_ERRORS = (OSError,' 'TRANSPORT_ERRORS = (Exception,'
tmut "retry: a transport error is not marked ambiguous" $RTT "" $RT 'last, ambiguous = e, True' 'last, ambiguous = e, False'
tmut "retry: no jitter" $RTT "" $RT 'delay = rng() * min(' 'delay = 1.0 * min('
tmut "retry: no delay cap" $RTT "" $RT 'min(MAX_DELAY_S, BASE_DELAY_S * 2 ** (budget.attempts - 1))' 'BASE_DELAY_S * 2 ** (budget.attempts - 1)'
tmut "retry: a transaction conflict is not retried" $RTT "" $RT '"TransactionConflict", ' ''
tmut "migrate: index wait is not bounded as declared" $MTT --hermetic $MG 'for _ in range(GSI_WAIT_ATTEMPTS):' 'for _ in range(GSI_WAIT_ATTEMPTS * 2):'
tmut "migrate: a short lease is not renewed before the action" $MTT --hermetic $MG 'if left <= ACTION_BOUND_S:' 'if False:'
tmut "migrate: a refused renewal lets the action start" $MTT --hermetic $MG 'if not (_mine(rec, token) and rec["state"]["S"] == "STARTED" and int(rec["lease_until"]["N"]) >= new):' 'if False:'
tmut "migrate: the renewal is not conditional on the claim token" $MTT --hermetic $MG 'claim_token = :tok AND #st = :started AND lease_until > :now' '#st = :started AND lease_until > :now'
tmut "migrate: a missing schema file crashes with a traceback" $MTT --hermetic $MG 'except OSError as e:' 'except KeyError as e:'
tmut "migrate: a step file that is not JSON crashes with a traceback" $MTT --hermetic $MG '    except ValueError as e:   # JSONDecodeError and UnicodeDecodeError' '    except KeyError as e:   # JSONDecodeError and UnicodeDecodeError'
tmut "migrate: the claim loses its condition" $MTT --hermetic $MG 'attribute_not_exists(step_id) OR ' ''
tmut "migrate: the record names the runner, not the claim token" $MTT --hermetic $MG "$FIN" ':applied, applied_at = :at",
                                       "ConditionExpression": "runner = :me AND #st = :started"'
tmut "migrate: the fingerprint ignores the schema file" $MTT --hermetic $MG 'return {os.path.basename(SCHEMA_PATH): SCHEMA_PATH} if st["action"] == "apply_schema" else {}' 'return {}'
tmut "migrate: an ambiguous claim failure is reported as busy" $MTT --hermetic $MG '        if _mine(rec, token):
            return token
        if not rec' '        if False:
            return token
        if not rec'
tmut "migrate: an uncertain claim with no record is reported as busy" $MTT --hermetic $MG 'if not rec and _landed_unknown(e):' 'if False:'
tmut "migrate: a transport error on the claim is not read back" $MTT --hermetic $MG 'if e.code != "ConditionalCheckFailedException" and not _landed_unknown(e):' 'if e.code != "ConditionalCheckFailedException":'
tmut "migrate: a transport error on the record is not read back" $MTT --hermetic $MG 'if _landed_unknown(e) and _mine(rec, token) and rec["state"]["S"] == "STARTED":
            raise   # still ours and not recorded' 'if False:
            raise   # still ours and not recorded'
tmut "migrate: the action bound counts only the sleeps of the index wait" $MTT --hermetic $MG 'ACTION_BOUND_S = GSI_WAIT_ATTEMPTS * (GSI_WAIT_DELAY_S + POLL_CALL_BOUND_S)' 'ACTION_BOUND_S = GSI_WAIT_ATTEMPTS * GSI_WAIT_DELAY_S'
tmut "migrate: the lease no longer outlasts the action bound" $MTT --hermetic $MG 'LEASE_S = 900' 'LEASE_S = 300'
tmut "migrate: a failed record leaves the claim held for the whole lease" $MTT --hermetic $MG '        except Exception:
            # The action is APPLIED but not recorded.' '        except KeyError:
            # The action is APPLIED but not recorded.'
tmut "migrate: a failed release says nothing" $MTT --hermetic $MG '        print("migrate: step %s: could not release' '        (lambda *a, **k: None)("migrate: step %s: could not release'
tmut "migrate: main shows a traceback for a transport error" $MTT --hermetic $MG 'except (DdbError, *retry.TRANSPORT_ERRORS) as e:' 'except DdbError as e:'
tmut "migrate: main shows a traceback for a budget end" $MTT --hermetic $MG 'except (DdbError, *retry.TRANSPORT_ERRORS) as e:' 'except retry.TRANSPORT_ERRORS as e:'
tmut "migrate: a landed record is reported as lost" $MTT --hermetic $MG 'if _mine(rec, token) and rec["state"]["S"] == "APPLIED":' 'if False:'
tmut "migrate: a delete is re-issued while the index is already DELETING" $MTT --hermetic $MG 'if live and live[0].get("IndexStatus") != "DELETING":' 'if live:'
tmut "migrate: a create_gsi re-run writes again when the index exists" $MTT --hermetic $MG '    if live:
        _same_index(live[0], g)
    else:' '    if live:
        _same_index(live[0], g)
    if True:'
tmut "apply_tables: CreateTable answering ResourceInUse fails the run" $MTT --hermetic dynamodb/bootstrap/apply_tables.py 'if e.code != "ResourceInUseException":
                raise   # another runner created it first: carry on and verify it below; anything else is real' 'if True:
                raise'
tmut "migrate: a gap in the numbering is accepted" $MTT --hermetic $MG 'if int(m.group(1)) != i:' 'if False:'
tmut "migrate: a destructive step may be declared harmless" $MTT --hermetic $MG 'if st["destructive"] is not (st["action"] in DESTRUCTIVE_ACTIONS):' 'if False:'

mut README "the retry contract section removed" dynamodb/README.md '## Retry contract' '## Retries'
mut README "the migrations ledger section removed" dynamodb/README.md '## Migrations ledger' '## Migrations'
mut README "the honest limits of the second pass removed" dynamodb/README.md '## What the second pass does not prove' '## Caveats'
mut README "the destructive flag undocumented" dynamodb/README.md '--allow-destructive' '--yes'
mut README "the idempotent=True caveat dropped" dynamodb/README.md "is the caller's word" 'is fine'
# THE MIGRATION AUDIT (the fail-open classes): one permanent mutation per rule, judged by a STRICTER harness than tmut. Per row:
#   1. the CONTROL (the unmutated suite, run from the same kind of copy: the whole module tree under $SCRATCH) must be green, else the row FAILS as "the mutation harness is broken";
#   2. the edit must apply (the anchor occurs EXACTLY ONCE, outside a comment) AND change the file (compared with the real file);
#   3. the mutant must still RUN to a normal verdict (the suite's last line `<name>: N ok, M failed`): a traceback, a SyntaxError, a hang or an odd exit code is a HARNESS failure naming the row;
#   4. the KILL is the NAMED test failing (`FAIL <test>:`), not "something went red"; a mutant that leaves the suite green is SURVIVED, which fails the row;
#   5. one self-check row applies a no-op edit (a trailing comment) and must be reported SURVIVED, so a harness that cannot tell a dead mutant from a live one is itself red.
# The suites import their neighbours (ddb, retry, migrate, apply_tables) from the copy's own bootstrap directory, so a mutant of one file is seen by the tests of another.
_nverdict() { # _nverdict IDX TESTFILE FLAG MODFILE WANTTEST OLD NEW  -> prints KILLED|SURVIVED|HARNESS <why>
  local i=$1 tf=$2 fl=$3 mf=$4 want=$5 old=$6 new=$7 d out rc err last
  if ! ctl "$tf|$fl" _tctl "$i" "$tf" "$fl"; then echo "HARNESS the unmutated control is not green: $(cat "$CTL_D/why" "$CTL_D/why.late" 2>/dev/null | tail -n 2 | tr '\n' ' ')"; return; fi
  d=$(fresh "$i")
  if ! err=$(edit1 "$d" "$mf" "$old" "$new" 2>&1); then echo "HARNESS the mutation did not apply: $err"; return; fi
  if [[ $(<"$MOD/$mf") == $(<"$d/$mf") ]]; then echo "HARNESS the edit did not change $mf"; return; fi
  out=$(python3 -I -B "$d/scripts/tests/$tf" --only "$want" 2>&1); rc=$?   # the kill is the NAMED test failing: run that test alone (the control above ran the whole suite on the same file)
  last=$(tail -n 1 <<<"$out")
  if [[ ! $last =~ ^[a-z-]+:\ [0-9]+\ ok,\ [0-9]+\ failed ]]; then echo "HARNESS the mutant did not run to a verdict (rc=$rc): $(tail -n 2 <<<"$out" | tr '\n' ' ' | cut -c1-200)"; return; fi
  if [ "$rc" = 0 ]; then echo SURVIVED; return; fi
  if [ "$rc" != 1 ]; then echo "HARNESS unexpected exit code $rc"; return; fi
  if grep -q "^FAIL $want:" <<<"$out"; then echo "KILLED $(grep -m1 "^FAIL $want:" <<<"$out" | cut -c1-120)"; else echo "HARNESS red, but not on $want: $(grep -m1 '^FAIL' <<<"$out" | cut -c1-120)"; fi
}
_nmut() { # _nmut IDX WANTVERDICT LABEL TESTFILE FLAG MODFILE WANTTEST OLD NEW
  local i=$1 wv=$2 l=$3 v; shift 3
  v=$(_nverdict "$i" "$@")
  [ "$wv" = KILLED ] && [[ $v == KILLED* ]] && echo "MUTATION-RED: audit $l"
  case $v in
    "$wv"*) if [ "$wv" = KILLED ] || [ "$wv" = SURVIVED ]; then ok=$((ok+1)); echo "RED  audit: $l -> $v"; fi ;;
    *) failed=$((failed+1)); echo "FAIL audit: $l: expected $wv, got: $v" ;;
  esac
}
nmut() { cnt && return; idx=$((idx+1)); dispatch "audit $1" _nmut "$idx" KILLED "$@"; }
nself() { cnt && return; idx=$((idx+1)); dispatch "audit $1" _nmut "$idx" SURVIVED "$@"; }
MTH=dynamodb-migrations-test.py
AT=dynamodb/bootstrap/apply_tables.py
DD=dynamodb/bootstrap/ddb.py
T_LOAD=test_the_loader_refuses_every_unprovable_file_and_entry
T_PAR=test_the_params_of_every_action_are_a_closed_world
T_TGT=test_the_target_is_a_table_name_never_an_arn_and_the_endpoint_never_leaves_the_emulator
T_APS=test_apply_schema_acts_only_on_the_schemas_own_table
T_SHAPE=test_an_existing_table_index_or_ledger_of_another_shape_is_not_a_converge
T_ROW=test_a_ledger_row_the_runner_did_not_write_is_refused_by_name_not_a_traceback_or_a_silent_busy
T_CLI=test_the_client_never_follows_a_redirect_never_honours_a_proxy_and_never_trusts_a_body
T_OPS=test_an_operation_outside_the_closed_world_is_refused_before_anything_is_sent
T_MAIN=test_main_gives_a_refusal_and_a_self_error_different_exit_codes_and_one_line_each
nself "self-check: a no-op edit (a trailing comment) is reported SURVIVED" $MTH --hermetic $MG $T_LOAD 'if not entries:' 'if not entries:  # no-op'
nmut "loader: a duplicate key is accepted" $MTH --hermetic $MG $T_LOAD '        if k in out:' '        if False:'
nmut "loader: NaN / Infinity are accepted" $MTH --hermetic $MG $T_LOAD 'parse_constant=_refuse_constant, ' ''
nmut "loader: a float is accepted" $MTH --hermetic $MG $T_LOAD 'parse_float=_float)' 'parse_float=float)'
nmut "loader: a 40-digit integer is accepted" $MTH --hermetic $MG $T_LOAD 'if len(text) > 15:' 'if False:'
nmut "loader: no size cap" $MTH --hermetic $MG $T_LOAD 'if len(raw) > MAX_STEP_BYTES:' 'if False:'
nmut "loader: a stray entry is skipped" $MTH --hermetic $MG $T_LOAD '        if not m:
            raise MigrationRefused("%s: a step file is NNNN_name.json (every entry of the directory is one; nothing is skipped)" % f)' '        if not m:
            continue'
nmut "loader: a symlink or a directory is read as a step" $MTH --hermetic $MG $T_LOAD 'if os.path.islink(path) or not os.path.isfile(path):' 'if False:'
nmut "loader: an empty directory is accepted" $MTH --hermetic $MG $T_LOAD 'if not entries:' 'if False:'
nmut "loader: an unreadable directory escapes as an OSError" $MTH --hermetic $MG $T_LOAD '    except OSError as e:
        raise MigrationError("%s: the migrations directory cannot be listed' '    except KeyError as e:
        raise MigrationError("%s: the migrations directory cannot be listed'
nmut "loader: the name need not match the file name" $MTH --hermetic $MG $T_LOAD 'if st["name"] != m.group(2):' 'if False:'
nmut "loader: a UTF-8 BOM / UTF-16 is decoded leniently" $MTH --hermetic $MG $T_LOAD 'text = raw.decode("utf-8")' 'text = raw.decode("utf-8-sig", errors="ignore")'
nmut "params: an unknown or missing key is accepted" $MTH --hermetic $MG $T_PAR 'if not isinstance(d, dict) or not set(keys) <= set(d) <= set(keys) | set(optional):' 'if not isinstance(d, dict):'
nmut "params: an ALL projection is accepted" $MTH --hermetic $MG $T_PAR 'PROJECTIONS = ("KEYS_ONLY", "INCLUDE")' 'PROJECTIONS = ("KEYS_ONLY", "INCLUDE", "ALL")'
nmut "params: a billing mode other than on-demand is accepted" $MTH --hermetic $MG $T_PAR 'if params.get("billing_mode", "PAY_PER_REQUEST") != "PAY_PER_REQUEST":' 'if False:'
nmut "params: an index or attribute name outside its grammar is accepted" $MTH --hermetic $MG $T_PAR 'if not isinstance(v, str) or not rx.fullmatch(v):' 'if not isinstance(v, str):'
nmut "params: run() trusts a step handed to it" $MTH --hermetic $MG $T_PAR '        validate_step(st, "%s_%s.json" % (st["step"], st["name"]))' '        pass'
nmut "target: run() accepts an ARN as the table" $MTH --hermetic $MG $T_TGT '    check_table(table)
    ledger = ensure_ledger(table, env)' '    ledger = ensure_ledger(table, env)'
nmut "target: the table grammar admits ':' and '/'" $MTH --hermetic $MG $T_TGT 'TABLE_NAME = re.compile(r"[A-Za-z0-9_.-]{1,255}")' 'TABLE_NAME = re.compile(r"[A-Za-z0-9_.:/-]{1,255}")'
nmut "target: the ledger name may pass 255 characters" $MTH --hermetic $MG $T_TGT ' or len(table) > LEDGER_NAME_MAX:' ':'
nmut "target: main does not check the endpoint" $MTH --hermetic $MG $T_TGT '        if problem:
            raise MigrationRefused("endpoint: " + problem)' '        if False:
            raise MigrationRefused("endpoint: " + problem)'
nmut "target: the client accepts a file:// or ftp:// endpoint" $MTH --hermetic $DD $T_TGT 'if parts.scheme not in SCHEMES or parts.username' 'if parts.username'
nmut "target: the client accepts credentials in the endpoint URL" $MTH --hermetic $DD $T_TGT 'parts.username is not None or parts.password is not None or ' ''
nmut "apply_schema: acts on a table other than the target" $MTH --hermetic $MG $T_APS 'if schema.get("table_name") != table:' 'if False:'
nmut "shape: create_table converges onto a table of another key schema" $MTH --hermetic $MG $T_SHAPE 'if "KeySchema" in d and d["KeySchema"] != params["key_schema"]:' 'if False:'
nmut "shape: create_gsi converges onto an index with another key schema" $MTH --hermetic $MG $T_SHAPE 'if ("KeySchema" in live and live["KeySchema"] != want["KeySchema"]) or ' 'if '
nmut "shape: create_gsi converges onto an index with another projection" $MTH --hermetic $MG $T_SHAPE ' or ("Projection" in live and live["Projection"].get("ProjectionType") != want["Projection"]["ProjectionType"]):' ':'
nmut "shape: a table of another shape is accepted as the ledger" $MTH --hermetic $MG $T_SHAPE 'if "KeySchema" in d and d["KeySchema"] != [{"AttributeName": "step_id", "KeyType": "HASH"}]:' 'if False:'
nmut "shape: apply_tables keeps an index of another definition" $MTH --hermetic $AT $T_SHAPE 'live["KeySchema"] != g["KeySchema"]' 'False'
nmut "shape: apply_tables pushes a schema with deletion protection off" $MTH --hermetic $AT $T_SHAPE 'if schema.get("deletion_protection") is not True:' 'if False:'
nmut "shape: apply_tables pushes a schema with PITR off" $MTH --hermetic $AT $T_SHAPE 'if schema.get("point_in_time_recovery") is not True:' 'if False:'
nmut "ledger: a garbage state is not refused" $MTH --hermetic $MG $T_ROW 'if st not in ("STARTED", "APPLIED") or ' 'if st is None or '
nmut "ledger: the row past the last step is not validated" $MTH --hermetic $MG $T_ROW '    _check_row(extra, extra_rec)
' ''
nmut "ledger: the rows of the steps are not validated" $MTH --hermetic $MG $T_ROW '        _check_row(sid, rec)
' '        pass
'
nmut "client: a redirect is followed" $MTH --hermetic $DD $T_CLI 'newurl):
        return None' 'newurl):
        return urllib.request.HTTPRedirectHandler.redirect_request(self, req, fp, code, msg, headers, newurl)'
nmut "client: the environment proxy is honoured" $MTH --hermetic $DD $T_CLI 'urllib.request.ProxyHandler({})' 'urllib.request.ProxyHandler()'
nmut "client: a body that is not JSON escapes as a ValueError" $MTH --hermetic $DD $T_CLI '    except ValueError:   # JSONDecodeError' '    except KeyError:   # JSONDecodeError'
nmut "client: a JSON body that is not an object is returned" $MTH --hermetic $DD $T_CLI '    if not isinstance(doc, dict):' '    if False:'
nmut "client: no cap on the response size" $MTH --hermetic $DD $T_CLI '        if size > MAX_RESPONSE_BYTES:' '        if False:'
nmut "client: no wall-clock deadline on the body" $MTH --hermetic $DD $T_CLI '        if time.monotonic() > deadline:' '        if False:'
nmut "client: an operation outside the allowlist is sent" $MTH --hermetic $DD $T_OPS '    if op not in OPERATIONS:' '    if False:'
nmut "client: DeleteTable joins the allowlist" $MTH --hermetic $DD $T_OPS '"UpdateTimeToLive", "UpdateContinuousBackups"})' '"UpdateTimeToLive", "UpdateContinuousBackups", "DeleteTable"})'
nmut "retry: the closed list is the list of writes (a write nobody listed is a read)" $RTT "" $RT test_every_operation_that_is_not_a_known_read_is_a_write_for_the_retry_contract '        return op not in READ_OPS' '        return op in ("PutItem", "UpdateItem", "DeleteItem", "TransactWriteItems", "BatchWriteItem")'
nmut "exit codes: a refusal and a self-error share a code" $MTH --hermetic $MG $T_MAIN 'EXIT_REFUSED, EXIT_FAILED, EXIT_USAGE = 1, 3, 2' 'EXIT_REFUSED, EXIT_FAILED, EXIT_USAGE = 1, 1, 2'
nmut "exit codes: main lets a loader OSError through" $MTH --hermetic $MG $T_MAIN '    except MigrationError as e:     # the run could not finish' '    except KeyError as e:     # the run could not finish'
# the module check reads the same code and the same grants
gshmut MIGRATIONS "ONE PATH: with the loader call cut out of the check, a stray step file is no longer seen (the loader IS what refuses it)" 'touch dynamodb/migrations/0002_x.sql && edit1 "$PWD" scripts/dynamodb-check.sh "try: MIGMOD.load_steps(M + \"/migrations\")" "try: pass"'
mut MIGRATIONS "the runner's own loader refuses the shipped step (one path)" $MG 'STEP_KEYS = {"step", "name", "action", "destructive", "params"}' 'STEP_KEYS = {"step", "name", "action", "destructive", "params", "extra"}'
mut MIGRATIONS "migrate.py does not import" $MG 'import hashlib' 'import hashlib_does_not_exist'
shmut MIGRATIONS "a stray file in migrations/" 'touch dynamodb/migrations/0002_x.sql'
shmut MIGRATIONS "a step numbered with a gap" 'cp dynamodb/migrations/0001_baseline.json dynamodb/migrations/0003_baseline.json'
mut MIGRATIONS "a step with an unknown param key" dynamodb/migrations/0001_baseline.json '"params": {}' '"params": {"x": 1}'
mut MIGRATIONS "a step with a duplicate key" dynamodb/migrations/0001_baseline.json '"name": "baseline",' '"name": "baseline", "name": "baseline",'
mut IAM "a grant the runner never uses (UpdateTimeToLive no longer called)" $AT 'call("UpdateTimeToLive", {"TableName": name,' 'call("DescribeTimeToLive", {"TableName": name,'
mut IAM "a call nobody granted (the policy lost UpdateContinuousBackups)" dynamodb/iam/migrator.policy.json '"dynamodb:UpdateContinuousBackups", ' ''
mut IAM "the client's closed set carries DeleteTable" $DD '"UpdateTimeToLive", "UpdateContinuousBackups"})' '"UpdateTimeToLive", "UpdateContinuousBackups", "DeleteTable"})'
mut IAM "the client's closed set is not a literal" $DD 'OPERATIONS = frozenset({' 'OPERATIONS = frozenset(set() | {'

# FOLLOW-UPS of the audit review: the real deadline (a watchdog on the sockets), the live protections, the IAM drift rule that cannot pass on nothing, the emulator-only statement
T_DRIP=test_a_server_that_drips_the_body_or_the_headers_ends_at_the_deadline_and_a_write_is_never_resent
T_LOW=test_apply_schema_refuses_to_lower_a_protection_of_the_live_table_whatever_the_file_says
nmut "deadline: the watchdog is never started (a server that drips headers holds the call)" $MTH --hermetic $DD $T_DRIP '    watch.timer.start()' '    pass'
nmut "deadline: a body the watchdog cut is read as a short answer" $MTH --hermetic $DD $T_DRIP '            if watch.fired.is_set():   # an end of body that the watchdog caused' '            if False:   # an end of body that the watchdog caused'
nmut "deadline: a watchdog cut is not reported as a timeout" $MTH --hermetic $DD $T_DRIP '        if watch.fired.is_set():   # the watchdog shut the socket' '        if False:   # the watchdog shut the socket'
nmut "deadline: the watchdog does not shut the socket" $MTH --hermetic $DD $T_DRIP '                sk.shutdown(socket.SHUT_RDWR)' '                pass'
nmut "deadline: an uncertain write is sent again" $MTH --hermetic $RT $T_DRIP '    return op not in WRITE_OPS or idempotent or "ClientRequestToken" in payload' '    return True'
nmut "protections: the runner lets deletion protection down" $MTH --hermetic $AT $T_LOW 'if live.get("DeletionProtectionEnabled") and schema.get("deletion_protection") is not True:' 'if False:'
nmut "protections: the runner lets point-in-time recovery down" $MTH --hermetic $AT $T_LOW 'if pitr_status in ("ENABLED", "ENABLING") and' 'if False and'
nmut "protections: the runner lets SSE down" $MTH --hermetic $AT $T_LOW 'if live.get("SSEDescription", {}).get("Status") in ("ENABLED", "ENABLING") and' 'if False and'
nmut "protections: the runner switches the billing mode" $MTH --hermetic $AT $T_LOW 'if mode is not None and mode != schema.get("billing_mode"):' 'if False:'
nmut "protections: apply() never asks for the lowerings" $MTH --hermetic $AT $T_LOW '    low = lowerings(schema, cur, pre_pitr)' '    low = []'
nmut "protections: the live PITR status is never read" $MTH --hermetic $AT $T_LOW 'None if fresh else _backups(name, endpoint)' 'None'
mut IAM "an operation added to the runner but not to the policy" $AT 'def _backups(name, endpoint):' 'def _extra(name, endpoint):
    return call("ListTables", {}, endpoint)


def _backups(name, endpoint):'
mut IAM "an operation sent through an ATTRIBUTE call is still counted" $MG 'def _describe(table, env):' 'def _extra(env):
    return retry.call_with_retry("ListTables", {}, **env.kw)


def _describe(table, env):'
mut IAM "a non-literal operation is a finding naming the line" $AT 'def _backups(name, endpoint):' 'def _extra(op, endpoint):
    return call(op, {}, endpoint)


def _backups(name, endpoint):'
mut IAM "the extraction returns nothing (the comparison would pass on an empty set)" scripts/dynamodb-check.sh 'if callee_ in ("call", "call_with_retry"):' 'if callee_ in ("zzz",):'
shmut IAM "extraction empty AND comparison removed: only the emptiness guard can still fail" 'edit1 "$PWD" scripts/dynamodb-check.sh "if callee_ in (\"call\", \"call_with_retry\"):" "if callee_ in (\"zzz\",):" && edit1 "$PWD" scripts/dynamodb-check.sh "if runner_ops != granted:" "if False:"'
mut README "the migrations section lost its emulator-only statement" dynamodb/README.md '**Emulator-only.**' '**Local only.**'
mut README "the migrations section no longer says the policies are a contract" dynamodb/README.md 'a CONTRACT for a future signing client' 'a description of a client'
mut README "the migrations section no longer says production needs a signing client" dynamodb/README.md 'needs a request-signing client' 'needs a client'

# the per-test recorder, driven without an emulator: SENT is filled by hand and check_recorded_operations() must judge it
# BEHAVIOUR of probe.py: the hermetic part of dynamodb-probe-test.py is green on an unmutated copy (control) and RED on a named test for each mutation of probe.py. Each anchor must occur
# exactly once and outside a comment (edit1). The live tests of the same file are proven by the manual lane (dynamodb-live-mutants.sh, pmutant).
PTT=dynamodb-probe-test.py
PRB=dynamodb/bootstrap/probe.py
_ptmut() { # _ptmut IDX LABEL OLD NEW
  local i=$1 l=$2 d out rc err; shift 2
  if ! ctl "$PTT|--hermetic" _tctl "$i" "$PTT" --hermetic; then
    failed=$((failed+1)); echo "FAIL $l: the unmutated control is not green: $(cat "$CTL_D/why" "$CTL_D/why.late" 2>/dev/null | tail -n 2 | tr '\n' ' ')"; return
  fi
  d=$(fresh "$i")
  if ! err=$(edit1 "$d" "$PRB" "$@" 2>&1); then failed=$((failed+1)); echo "FAIL $l: mutation did not apply: $err"; return; fi
  out=$(DDB_TEST_FAILFAST=1 python3 -I -B "$d/scripts/tests/$PTT" --hermetic 2>&1); rc=$?   # dead at the first red test; the control runs every test
  if [ "$rc" != 0 ] && [[ $out == *"FAIL test_"* ]]; then ok=$((ok+1)); echo "RED  probe: $l -> $(grep -m1 '^FAIL' <<<"$out" | cut -c1-110)"; else failed=$((failed+1)); echo "FAIL $l: the suite stayed green or died without a named test: rc=$rc $(tail -n 2 <<<"$out")"; fi
  [ "$rc" != 0 ] && [[ $out == *"FAIL test_"* ]] && echo "MUTATION-RED: probe $l"
}
ptmut() { cnt && return; idx=$((idx+1)); dispatch "probe $1" _ptmut "$idx" "$@"; }
ptmut "the table is reported ACTIVE whatever its status" '1 if d.get("TableStatus") == "ACTIVE" else 0' '1'
ptmut "every index is reported ACTIVE" '1 if g.get("IndexStatus", "ACTIVE") == "ACTIVE" else 0' '1'
ptmut "a missing table is reported present" 'out.append(("dynamodb_table_present", lab, 0))' 'out.append(("dynamodb_table_present", lab, 1))'
ptmut "the ledger is ignored" '        if not rec:
' '        if True:
'
ptmut "a lease is never expired" 'lease >= now' 'True'
ptmut "a lease ending exactly now counts as expired" 'lease >= now' 'lease > now'
ptmut "a released claim is not told apart" 'lease == 0' 'lease == -1'
ptmut "key-schema drift is never computed" '"key_schema": d.get("KeySchema") != schema["key_schema"],' '"key_schema": False,'
ptmut "billing-mode drift is never computed" '"billing_mode": d.get("BillingModeSummary", {}).get("BillingMode", "PROVISIONED") != schema["billing_mode"],' '"billing_mode": False,'
ptmut "index-set drift is never computed" '"indexes": sorted(map(_ix, live), key=str) != sorted(map(_ix, schema["global_secondary_indexes"]), key=str),' '"indexes": False,'
ptmut "an index is compared by name only" '"indexes": sorted(map(_ix, live), key=str) != sorted(map(_ix, schema["global_secondary_indexes"]), key=str),' '"indexes": sorted(g["IndexName"] for g in live) != sorted(g["IndexName"] for g in schema["global_secondary_indexes"]),'
ptmut "a malformed ledger row crashes the probe" 'except (DdbError, KeyError, ValueError, TypeError, migrate.MigrationError, *retry.TRANSPORT_ERRORS):   # a malformed ledger row or reply is a failed read too' 'except (DdbError, *retry.TRANSPORT_ERRORS):'
ptmut "deletion-protection drift is never computed" '"deletion_protection": bool(d.get("DeletionProtectionEnabled", False)) != schema["deletion_protection"]}' '"deletion_protection": False}'
ptmut "TTL drift is never computed" 'drift["ttl"] = _enabled_ttl(ttl) != want["enabled"] or (want["enabled"] and ttl.get("AttributeName") != want["attribute"])' 'drift["ttl"] = False'
ptmut "any error on the backup read counts as not reported" 'if e.code != "UnknownOperationException":' 'if True:'
ptmut "an edited history is not detected" 'if migrate._changed(rec, st):' 'if False:'
ptmut "an orphan ledger row is not read" '("dynamodb_migration_orphan_rows", lab, 1 if extra else 0)' '("dynamodb_migration_orphan_rows", lab, 0)'
ptmut "a failed read still says up" '("dynamodb_probe_up", {}, 0)' '("dynamodb_probe_up", {}, 1)'
ptmut "a family is rendered without its TYPE line" 'lines.append("# TYPE %s %s" % (fam, typ))' 'pass'
ptmut "the reader would send an operation outside the four reads" 'raise ValueError("the probe reads only' 'return {}  # ("the probe reads only'
rec() { cnt && return; dispatch "recorder $1" _rec "$@"; }
_rec() { # _rec LABEL WANT(0|1) 'python statements filling ddb.SENT'
  local out rc
  out=$(python3 -I -B - "$MOD" "$3" 2>&1 <<'PY'
import importlib.util, io, contextlib, sys
mod, code = sys.argv[1], sys.argv[2]
sys.path.insert(0, mod + "/dynamodb/bootstrap")
spec = importlib.util.spec_from_file_location("bt", mod + "/scripts/tests/dynamodb-behaviour-test.py")
bt = importlib.util.module_from_spec(spec); spec.loader.exec_module(bt)
bt.SENT.clear()
exec(code, {"S": bt.SENT})
with contextlib.redirect_stdout(io.StringIO()):
    rc = bt.check_recorded_operations()
sys.exit(rc)
PY
)
  rc=$?
  if [ "$rc" = "$2" ]; then ok=$((ok+1)); echo "REC  $1 -> $rc"; else failed=$((failed+1)); echo "FAIL recorder $1: want $2 got $rc: $(head -c 200 <<<"$out")"; fi
}
ALL='R = (("test_conditional_write_prevents_lost_update", "GetItem", None, ()), ("test_pagination_returns_every_item_exactly_once", "Query", None, ("PK = :pk AND begins_with(SK, :prefix)",)), ("test_gsi_read_is_eventual_never_read_your_writes", "Query", "gsi1_order_id", ("GSI1PK = :gpk",)), ("test_transaction_is_all_or_nothing", "GetItem", None, ()), ("test_replay_with_same_token_is_refused_and_leaves_no_second_order", "TransactWriteItems", None, ("attribute_not_exists(PK)", "attribute_not_exists(PK) OR expires_at < :now", "version = :expected")), ("test_conditional_write_prevents_lost_update", "UpdateItem", None, ("version = :expected",)))
for t, o, i, e in R: S.append((t, o, "app_orders", i, e))'
rec "every pattern sent by its own test with its expression is accepted" 0 "$ALL"
rec "a pattern exercised only by a decoy in ANOTHER test is refused" 1 "$ALL
S[:] = [x for x in S if x[0] != 'test_gsi_read_is_eventual_never_read_your_writes']
S.append(('test_item_over_400kb_is_refused', 'Query', 'app_orders', 'gsi1_order_id', ('GSI1PK = :gpk',)))"
rec "an operation outside the allowlist is refused" 1 "$ALL
S.append(('test_item_over_400kb_is_refused', 'Scan', 'app_orders', None, ()))"
rec "a Query that lost its sort-key condition leaves its pattern unexercised" 1 "$ALL
S[:] = [x for x in S if x[1] != 'Query' or x[3] is not None]
S.append(('test_pagination_returns_every_item_exactly_once', 'Query', 'app_orders', None, ('PK = :pk',)))"
rec "a conditional write that lost its condition leaves its pattern unexercised" 1 "$ALL
S[:] = [x for x in S if x[1] != 'TransactWriteItems']
S.append(('test_replay_with_same_token_is_refused_and_leaves_no_second_order', 'TransactWriteItems', 'app_orders', None, ()))"
rec "an empty record is refused" 1 "pass"
# selftest-of-the-selftest: a case launched after the last collection (never read, never counted) and a job whose result never arrives must both turn the run RED,
# naming the case. The nested runs plant exactly that (SELFTEST_PLANT, read nowhere else) and run one cheap case.
_planted_late() { ok=$((ok + 1)); }
_collect_meta() { local o me; me="$HERE/$(basename "${BASH_SOURCE[0]}")"
  o="$(SELFTEST_PLANT=late SELFTEST_ONLY='^(planted late case|behaviour list)$' SELFTEST_COUNT_ONLY='' bash "$me" 2>&1)"
  grep -q "FAIL harness: cases launched after the last collection are never counted: 'planted late case'" <<<"$o" || { failed=$((failed + 1)); echo "FAIL a case launched after the last collection did not turn the run red: $(tail -c 300 <<<"$o")"; return; }
  o="$(SELFTEST_PLANT=drop SELFTEST_ONLY='^(behaviour list)$' SELFTEST_COUNT_ONLY='' bash "$me" 2>&1)"
  grep -q "FAIL harness: the job for 'behaviour list' ended without a result" <<<"$o" || { failed=$((failed + 1)); echo "FAIL a result that never arrives did not turn the run red: $(tail -c 300 <<<"$o")"; return; }
  ok=$((ok + 1)); }
if cnt; then :; else dispatch "harness collection: a case launched after the last collection and a result that never arrives are both red" _collect_meta; fi
cnt   # the count-hook case below counts itself in the hook; the full run reports it as one ok
if [ "$CNT" = 1 ]; then echo "would run: $would ok"; exit 0; fi
flush_jobs
if [ "${SELFTEST_PLANT:-}" = late ]; then dispatch "planted late case" _planted_late; fi
# every case launched must have been collected: the queue is drained to its end (a case launched after the last flush_jobs is named, never counted)
_late=""; for ((_q = QP; _q < ${#QK[@]}; _q++)); do [ "${QK[_q]}" != J ] || _late="$_late '${JDESC[${QV[_q]}]}'"; done
if [ -n "$_late" ]; then failed=$((failed + 1)); echo "FAIL harness: cases launched after the last collection are never counted:$_late"; fi
# the count hook is this run: a nested COUNT_ONLY run (it spawns and executes no case) must report as many cases as this run reported, itself included
# (a filtered run reports a subset, so it skips this)
if [ -z "${SELFTEST_ONLY:-}" ]; then
  _hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [ "$_hook" = "$((ok + failed + 1))" ]; then ok=$((ok + 1)); echo "PASS selftest-count: the count hook equals this run, every case reported once"
  else failed=$((failed + 1)); echo "FAIL selftest-count: hook says '$_hook', this run reported $((ok + failed))"; fi
fi
echo "$ok ok, $failed failed"
[ "$failed" = 0 ]
