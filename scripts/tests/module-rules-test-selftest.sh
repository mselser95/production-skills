#!/usr/bin/env bash
# module-rules-test-selftest.sh -- scripts/module-rules-test.sh against a docker SHIM on PATH (hermetic: no Docker, no network; needs
# python3 + PyYAML, as the script does). Proves: discovery finds every module with rules; zero discovered is non-zero; a rules file
# without a test, a test without rules, any other YAML under observability/alerts/ is non-zero; the seven holes promtool's exit code
# cannot see (empty `tests`, no `tests` key, empty alert_rule_test, rule_files pointing elsewhere, no alert at all, an alert nobody
# tests, an alert expected only as `exp_alerts: []`) are each non-zero and name the module; a failing promtool, a hung one and a killed
# script are handled (non-zero / container removed by name); the image reference comes from the module's own image.lock, and a lock
# that is not exactly one pinned image (duplicate key, both key families, no tag, bad digest) is a FAIL; the container is locked down;
# and every guard of the script is mutated and must turn at least one case RED (mutants run in parallel, each in its own directory).
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
# shellcheck disable=SC2319,SC2016  # check() reads the status of the [ ] test before it; the mutation expressions are literal
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="$here/scripts/module-rules-test.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mrt-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

D1=sha256:1111111111111111111111111111111111111111111111111111111111111111
D2=sha256:2222222222222222222222222222222222222222222222222222222222222222

mkdir -p "$tmp/bin"
cat >"$tmp/bin/docker" <<'SHIM'
#!/usr/bin/env bash
# records every call; fails a `run` whose mount path contains $SHIM_FAIL; sleeps when $SHIM_SLEEP is set
echo "$*" >>"$SHIM_CALLS"
[ "${1:-}" = run ] || exit 0
if [ -n "${SHIM_SLEEP:-}" ]; then exec sleep "$SHIM_SLEEP"; fi
if [ -n "${SHIM_FAIL:-}" ] && [[ "$*" == *"$SHIM_FAIL"* ]]; then echo "FAILED: shim says boom"; exit 1; fi
echo "SUCCESS"
SHIM
chmod +x "$tmp/bin/docker"

# edit FILE OLD NEW: exactly one occurrence is replaced, else non-zero (a mutation that did not apply is a failure, never a pass)
edit() { python3 -I - "$1" "$2" "$3" <<'PY'
import sys
p, a, b = sys.argv[1:4]; s = open(p).read()
sys.exit(1) if s.count(a) != 1 else open(p, "w").write(s.replace(a, b))
PY
}

# synthetic tree: alpha (lock in observability/, prometheus.* keys), beta (lock in the unit dir, promtool.* keys), gamma (like alpha);
# every module has two alerts, both expected firing
mkmod() { # root name unit
  local a="$1/prod-new/modules/mod-$2/$3/observability/alerts" cap
  cap="$(tr '[:lower:]' '[:upper:]' <<<"${2:0:1}")${2:1}"
  mkdir -p "$a"
  printf 'groups:\n  - name: g\n    rules:\n      - alert: %sDown\n        expr: up == 0\n      - alert: %sLag\n        expr: lag > 1\n' "$cap" "$cap" >"$a/$3.rules.yml"
  printf 'rule_files:\n  - %s.rules.yml\ntests:\n  - interval: 1m\n    input_series: []\n    alert_rule_test:\n      - {eval_time: 1m, alertname: %sDown, exp_alerts: [{exp_labels: {a: b}}]}\n      - {eval_time: 1m, alertname: %sLag, exp_alerts: [{exp_labels: {a: b}}]}\n' "$3" "$cap" "$cap" >"$a/$3.rules.test.yml"
}
mktree() {
  local r="$1" m="$1/prod-new/modules"
  rm -rf "$r"
  mkmod "$r" alpha one; mkmod "$r" beta two; mkmod "$r" gamma three
  printf '# c\nprometheus.image = quay.io/p/prom\nprometheus.tag = v1\nprometheus.digest = %s\n' "$D1" >"$m/mod-alpha/one/observability/image.lock"
  printf '# c\npromtool.image = quay.io/p/prom\npromtool.tag = v2\npromtool.digest = %s\n' "$D2" >"$m/mod-beta/two/image.lock"
  printf 'prometheus.image = quay.io/p/prom\nprometheus.tag = v1\nprometheus.digest = %s\n' "$D1" >"$m/mod-gamma/three/observability/image.lock"
}
# run the script $1 on root $2 with the shim; env passes through; sets out, rc; calls land in $w/calls
go() { : >"$w/calls"; out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$w/calls" bash "$1" --root "$2" 2>&1)"; rc=$?; }

# A hole: apply one mutation to a module's test/rules/lock file, the script must go non-zero and name the module, the others stay PASS.
hole() { # name file old new want-regex   (a mutant run keeps only the case it aims at: $only is a substring of the case name)
  [[ -z "${only:-}" || "$1" == *"$only"* ]] || return 0
  local f="$r/prod-new/modules/mod-beta/two/$2"
  mktree "$r"
  edit "$f" "$3" "$4" || { fail "hole [$1]: the mutation did not apply (anchor missing)"; return; }
  go "$s" "$r"
  local b0=$bad
  [ "$rc" -ne 0 ] && grep -Eq "^FAIL mod-beta: .*$5" <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "hole [$1]: non-zero, names mod-beta ($5), the others stay PASS" $? "rc=$rc $out"
  if [ "$bad" -eq "$b0" ]; then echo "MUTATION-RED: hole $1"; fi
}

sel() { [ "$grp" = all ] || [ "$grp" = "$1" ]; }
cases() { # script workdir hang|nohang group   (a mutant runs only the group of cases that watch its guard: cheap by construction)
  s="$1"; w="$2"; r="$w/t"; local hang="${3:-hang}" m line f missing; grp="${4:-all}"; only="${5:-}"
  mkdir -p "$w"; mktree "$r"; m="$r/prod-new/modules"

  if sel disc; then
  go "$s" "$r"
  [ "$rc" -eq 0 ] && [ "$(grep -c '^PASS ' <<<"$out")" -eq 3 ] && grep -q '3 pass, 0 fail' <<<"$out" && [ "$(grep -c 'alerts 2 / tested 2' <<<"$out")" -eq 3 ]; check "discovery: three modules, three PASS lines each saying alerts 2 / tested 2, rc 0" $? "rc=$rc $out"
  [ "$(grep -c ' check rules ' "$w/calls")" -eq 3 ] && [ "$(grep -c ' test rules ' "$w/calls")" -eq 3 ]; check "each module gets one promtool check rules and one promtool test rules" $? "$(cat "$w/calls")"
  grep -q "mod-alpha.*quay.io/p/prom:v1@$D1" "$w/calls" && grep -q "mod-beta.*quay.io/p/prom:v2@$D2" "$w/calls"; check "image reference = the module's own lock (observability/image.lock and unit image.lock, prometheus.* and promtool.* keys)" $? "$(cat "$w/calls")"
  line="$(grep ' test rules ' "$w/calls" | head -n 1)"; missing=""
  for f in "--network none" "--read-only" "--user 65534:65534" "--cpus 1" "--memory " "--pids-limit " "--entrypoint promtool" ":/a:ro" "--tmpfs /tmp:" "--rm"; do
    case "$line" in *"$f"*) ;; *) missing="$missing [$f]" ;; esac
  done
  [ -z "$missing" ]; check "container flags: no network, read-only root, non-root, cpu/memory/pids limits, read-only mount" $? "missing:$missing in $line"

  rm -rf "$m/mod-gamma"; go "$s" "$r"
  [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "discovery follows the tree: a module removed, two PASS lines" $? "$out"

  fi
  if sel lock; then
  # the lock IS the pin
  mktree "$r"; edit "$m/mod-alpha/one/observability/image.lock" "$D1" "$D2" || fail "lock mutation did not apply"
  go "$s" "$r"; grep -q "mod-alpha.*quay.io/p/prom:v1@$D2" "$w/calls" && ! grep -q "mod-alpha.*@$D1" "$w/calls"; check "lock mutation: alpha's digest changed in its lock, the docker command line follows" $? "$(cat "$w/calls")"
  mktree "$r"; edit "$m/mod-alpha/one/observability/image.lock" "prometheus.tag = v1" "prometheus.tag = v9" || fail "lock mutation did not apply"
  go "$s" "$r"; grep -q "mod-alpha.*quay.io/p/prom:v9@$D1" "$w/calls"; check "lock mutation: alpha's tag changed in its lock, the docker command line follows" $? "$(cat "$w/calls")"
  lockbad() { # name old new
    [[ -z "${only:-}" || "$1" == *"$only"* ]] || return 0
    mktree "$r"; edit "$m/mod-alpha/one/observability/image.lock" "$2" "$3" || { fail "lock case [$1]: mutation did not apply"; return; }
    go "$s" "$r"
    [ "$rc" -ne 0 ] && grep -q '^FAIL mod-alpha: no single pinned prometheus image' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ] && ! grep -q mod-alpha "$w/calls"; check "lock [$1]: FAIL naming the module, docker not called for it, the others PASS" $? "rc=$rc $out"
  }
  lockbad "no digest" "prometheus.digest = $D1" "prometheus.x = y"
  lockbad "digest one hex short" "$D1" "${D1%1}"
  lockbad "digest not hex" "$D1" "sha256:zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
  lockbad "no tag" "prometheus.tag = v1" "prometheus.x = y"
  lockbad "duplicate key (last must not win silently)" "prometheus.tag = v1" "prometheus.tag = v1
prometheus.tag = v2"
  lockbad "both key families mixed" "prometheus.tag = v1" "prometheus.tag = v1
promtool.tag = v1"

  fi
  if sel guards; then
  # discovery guards
  mktree "$r"; rm -rf "$m"; mkdir -p "$m"; go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q 'no rules file found' <<<"$out" && [ ! -s "$w/calls" ]; check "zero rules files discovered is non-zero (and docker is never called)" $? "rc=$rc $out"
  mktree "$r"; rm "$m/mod-beta/two/observability/alerts/two.rules.test.yml"; go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-beta: rules file two.rules.yml has NO test file' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "a rules file with NO test file is non-zero and names the module" $? "rc=$rc $out"
  mktree "$r"; rm "$m/mod-gamma/three/observability/alerts/three.rules.yml"; go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-gamma: test file three.rules.test.yml has NO rules file' <<<"$out"; check "a test file with NO rules file is non-zero and names the module" $? "rc=$rc $out"
  mktree "$r"; mv "$m/mod-beta/two/observability/alerts/two.rules.yml" "$m/mod-beta/two/observability/alerts/two.rules.yaml"; go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-beta: unknown file two.rules.yaml' <<<"$out"; check "a misnamed rules file (.rules.yaml) is an unknown file: non-zero, names the module" $? "rc=$rc $out"
  mktree "$r"; : >"$m/mod-beta/two/observability/alerts/alerts.yml"; go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-beta: unknown file alerts.yml' <<<"$out"; check "an extra alerts.yml is an unknown file: non-zero, names the module" $? "rc=$rc $out"

  fi
  if sel holes; then
  # what promtool's exit code cannot see
  T=observability/alerts/two.rules.test.yml; R=observability/alerts/two.rules.yml
  hole "tests: []" "$T" "tests:
  - interval: 1m" "tests: []
x:
  - interval: 1m" "no test with a non-empty alert_rule_test"
  hole "no tests key" "$T" "tests:" "xtests:" "no test with a non-empty alert_rule_test"
  hole "alert_rule_test: []" "$T" "alert_rule_test:" "alert_rule_test: []
    x:" "no test with a non-empty alert_rule_test"
  hole "rule_files points to another file" "$T" "  - two.rules.yml" "  - other.rules.yml" "rule_files .* do not resolve"
  hole "rule_files key absent" "$T" "rule_files:" "xrule_files:" "rule_files None do not resolve"
  hole "no alert in the rules file" "$R" "      - alert: BetaDown
        expr: up == 0
      - alert: BetaLag
        expr: lag > 1" "      - record: x
        expr: up" "defines no alert"
  hole "a new alert with no test case" "$R" "      - alert: BetaLag" "      - alert: BetaNew
        expr: up == 3
      - alert: BetaLag" "alerts 3 / tested 2: no firing expectation for BetaNew"
  hole "an alert expected only as exp_alerts: []" "$T" "alertname: BetaLag, exp_alerts: [{exp_labels: {a: b}}]" "alertname: BetaLag, exp_alerts: []" "alerts 2 / tested 1: no firing expectation for BetaLag"
  hole "unparseable YAML" "$T" "tests:" "tests: [" "unparseable YAML"

  fi
  if sel fail; then
  # a failing promtool
  mktree "$r"; : >"$w/calls"; out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$w/calls" SHIM_FAIL=mod-beta bash "$s" --root "$r" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] && grep -qE '^FAIL mod-beta: promtool (check|test) rules' <<<"$out" && grep -q 'shim says boom' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ] && grep -q '2 pass, 1 fail' <<<"$out"; check "a failing promtool is non-zero, names the module and its message, the others stay PASS" $? "rc=$rc $out"

  fi
  if sel kill; then
  # killed script: the named containers are removed
  local pid i
  : >"$w/calls"; PATH="$tmp/bin:$PATH" SHIM_CALLS="$w/calls" SHIM_SLEEP=3 bash "$s" --root "$r" >"$w/kill.out" 2>&1 & pid=$!
  for i in $(seq 1 40); do grep -q '^run ' "$w/calls" && break; sleep 0.1; done
  kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rc=$?
  [ "$rc" -eq 130 ] && grep -q '^rm -f mrt-' "$w/calls"; check "a SIGTERM to the script removes the named containers (rm -f mrt-...) and exits 130" $? "rc=$rc $(cat "$w/calls")"

  fi
  # a hanging promtool (skipped on mutant runs: it costs a second and no mutant is aimed at it)
  [ "$hang" = hang ] && [ "$grp" = all ] || return 0
  : >"$w/calls"; out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$w/calls" SHIM_SLEEP=5 MRT_TIMEOUT=1 bash "$s" --root "$r" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-alpha: promtool check rules (rc 124' <<<"$out" && grep -q 'rm -f mrt-' "$w/calls"; check "a hung promtool is killed at the timeout: FAIL rc 124 and its container is removed by name" $? "rc=$rc $out"
}

# --- the real script on the synthetic tree
( cases "$script" "$tmp/real" hang >"$tmp/real.out" 2>&1 ) &   # concurrent with the mutants: separate directories

# --- this repository's own modules
want="$(find "$here/prod-new/modules" -type f -path '*/observability/alerts/*.rules.yml' | wc -l | tr -d ' ')"
w="$tmp/repo"; mkdir -p "$w"; go "$script" "$here"
[ "$want" -ge 9 ] && [ "$rc" -eq 0 ] && [ "$(grep -c '^PASS ' <<<"$out")" -eq "$want" ]; check "this repository: $want rules files found independently = $want PASS lines" $? "want=$want rc=$rc $(tail -n 3 <<<"$out")"
[ "$(grep -cE '@sha256:[0-9a-f]{64}' "$w/calls")" -eq $((want * 2)) ]; check "this repository: every docker call carries a digest-pinned image taken from a lock" $? "$(head -n 2 "$w/calls")"
nomiss=0; for mm in db-sqlite db-mongo db-mysql db-clickhouse db-opensearch db-cassandra db-sqlserver db-dynamodb db-oracle broker-nats broker-rabbitmq broker-pulsar cache-redis broker-kafka broker-sqs cache-memcached db-postgres; do
  grep -q "^PASS $mm: .*alerts [0-9]* / tested" <<<"$out" || { nomiss=1; fail "this repository: module $mm is not discovered with its alerts / tested numbers" "$out"; }
done
[ "$nomiss" = 0 ] && pass "this repository: the five modules the defect named and the four others are all discovered, with alerts / tested"
[ "$(grep -c 'alerts \([0-9]*\) / tested \1 ' <<<"$out")" -eq "$want" ]; check "this repository: every module tests every alert (alerts N / tested N)" $? "$out"

# --- mutants of the script: every guard removed, each must turn at least one case RED. Parallel, one directory each.
i=0
mutant() { # name, sed expression, case group
  local name="$1" expr="$2" g="$3" o="${4:-}" d m
  i=$((i + 1)); d="$tmp/m$i"; mkdir -p "$d"; m="$d/mut.sh"
  cp "$script" "$m"; sed -i.bak "$expr" "$m"; rm -f "$m.bak"
  echo "$name" >"$d/name"
  if cmp -s "$script" "$m"; then echo anchor >"$d/anchor"; return; fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$m" 2>/dev/null; then echo noparse >"$d/noparse"; return; fi
  ( cases "$m" "$d/w" nohang "$g" "$o" >"$d/out" 2>&1 ) &
}
mutant "the zero-discovered guard is removed" 's/"${#rules_files\[@\]}" -eq 0/"${#rules_files[@]}" -eq 99999/' guards
mutant "the missing-test-file guard is removed" 's/if \[ ! -f "${r%.yml}.test.yml" \]/if false/' guards
mutant "the image is a hard-coded digest, not the lock's" 's|"\$ref" \$sub|"quay.io/p/prom:v1@'"$D1"'" $sub|' disc
mutant "the network is not cut" 's/ --network none//' disc
mutant "a failing promtool no longer fails the script" 's/^\[ "\$fail" -eq 0 \]$/true/' fail
mutant "the test-file-without-rules check is removed" 's/if \[ ! -f "${t%.test.yml}.yml" \]/if false/' guards
mutant "the digest format check is loosened" 's/\^sha256:\[0-9a-f\]{64}\$/^sha256:.*$/' lock "one hex short"
mutant "the duplicate-key check is removed" 's/case "\$seen_p" in \*" \$k "\*) echo "duplicate key \$k in \$lock"; return 1 ;; esac;//' lock "duplicate"
mutant "the mixed-family check is removed" 's/if \[ "\$seen_p" != " " \] \&\& \[ "\$seen_t" != " " \]; then/if false; then/' lock "mixed"
mutant "the tag requirement is removed" 's/ || \[ -z "\$tag" \]//' lock "no tag"
mutant "the rule_files resolution check is removed" 's/^    if got != {want}:/    if False:/' holes "points to another"
mutant "the non-empty alert_rule_test check is removed" 's/^    if not arts:/    if False:/' holes "alert_rule_test: []"
mutant "the every-alert-fires check is removed" 's/^    if miss:/    if False:/' holes "new alert"
mutant "the at-least-one-alert check is removed" 's/^    if not names:/    if False:/' holes "no alert in"
mutant "the unknown-file collection is removed" 's/\*) unknown+=("\$f") ;;/*) ;;/' guards
mutant "the signal trap is removed" 's/^trap on_signal INT TERM HUP$/:/' kill
wait
cat "$tmp/real.out"; ok=$((ok + $(grep -c "^ok " "$tmp/real.out"))); bad=$((bad + $(grep -c "^FAIL " "$tmp/real.out")))
for d in "$tmp"/m[0-9]*; do
  name="$(cat "$d/name")"
  if [ -f "$d/anchor" ]; then fail "mutant anchor not found: $name"; continue; fi
  if [ -f "$d/noparse" ]; then fail "mutant does not parse (a syntax error is not a caught mutant): $name"; continue; fi
  if grep -qE 'Traceback|syntax error|unbound variable|command not found' "$d/out"; then fail "mutant crashed (a crash is not a rule break): $name"; continue; fi
  nb="$(grep -c '^FAIL ' "$d/out")"
  if [ "$nb" -gt 0 ]; then pass "mutant RED: $name ($nb cases)"; else fail "mutant stayed green: $name"; fi
  if [ "$nb" -gt 0 ]; then echo "MUTATION-RED: $name"; fi
done

echo "$ok ok, $bad failed"
[ "$bad" -eq 0 ]
