#!/usr/bin/env bash
# module-rules-test-selftest.sh -- scripts/module-rules-test.sh against a docker SHIM on PATH (hermetic: no Docker, no network).
# Proves: discovery finds every module that ships a rules file (synthetic tree and this repository's own); zero discovered is non-zero;
# a rules file without a test file is non-zero and names the module; a test file without a rules file is non-zero; a failing promtool
# is non-zero and names the module while the others still pass; a timeout is non-zero; the image reference comes from the module's own
# image.lock (change the lock, the command line changes; a lock without a digest is a FAIL); the container is locked down; and five
# mutants of the script itself each turn a case RED.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
# shellcheck disable=SC2319,SC2016  # check() reads the status of the [ ] test before it; the sed expressions are literal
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

# synthetic tree: alpha (lock in observability/, prometheus.* keys), beta (lock in the unit dir, promtool.* keys), gamma (like alpha)
mktree() {
  local r="$1" m u
  rm -rf "$r"
  for m in alpha:one beta:two gamma:three; do
    u="$r/prod-new/modules/mod-${m%%:*}/${m##*:}"
    mkdir -p "$u/observability/alerts"
    : >"$u/observability/alerts/${m##*:}.rules.yml"; : >"$u/observability/alerts/${m##*:}.rules.test.yml"
  done
  printf '# c\nprometheus.image = quay.io/p/prom\nprometheus.tag = v1\nprometheus.digest = %s\n' "$D1" >"$r/prod-new/modules/mod-alpha/one/observability/image.lock"
  printf '# c\npromtool.image = quay.io/p/prom\npromtool.tag = v2\npromtool.digest = %s\n' "$D2" >"$r/prod-new/modules/mod-beta/two/image.lock"
  printf 'prometheus.image = quay.io/p/prom\nprometheus.tag = v1\nprometheus.digest = %s\n' "$D1" >"$r/prod-new/modules/mod-gamma/three/observability/image.lock"
}
# run the script (arg 1) on a root (arg 2); env passes through; sets out, rc, calls
go() {
  : >"$tmp/calls"
  out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" bash "$1" --root "$2" 2>&1)"; rc=$?
}

# every case against the script in $1; prints nothing; returns the number of failed cases through $bad (caller snapshots it)
cases() {
  local s="$1" r="$tmp/t" hang="${2:-hang}"
  mktree "$r"

  go "$s" "$r"
  [ "$rc" -eq 0 ] && [ "$(grep -c '^PASS ' <<<"$out")" -eq 3 ] && grep -q '3 pass, 0 fail' <<<"$out"; check "discovery: three modules with rules, three PASS lines, rc 0" $? "rc=$rc $out"
  [ "$(grep -c ' check rules ' "$tmp/calls")" -eq 3 ] && [ "$(grep -c ' test rules ' "$tmp/calls")" -eq 3 ]; check "each module gets one promtool check rules and one promtool test rules" $? "$(cat "$tmp/calls")"
  grep -q "quay.io/p/prom:v1@$D1" "$tmp/calls" && grep -q "quay.io/p/prom:v2@$D2" "$tmp/calls"; check "image reference = the module's own lock (observability/image.lock and unit image.lock, prometheus.* and promtool.* keys)" $? "$(cat "$tmp/calls")"

  rm -rf "$r/prod-new/modules/mod-gamma"
  go "$s" "$r"
  [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "discovery follows the tree: a module removed, two PASS lines" $? "$out"
  mktree "$r"

  # lock mutation: the digest of alpha changes, the command line changes with it, and no other digest leaks in
  sed -i.bak "s/$D1/$D2/" "$r/prod-new/modules/mod-alpha/one/observability/image.lock"
  go "$s" "$r"
  grep -q "mod-alpha.*quay.io/p/prom:v1@$D2" "$tmp/calls" && ! grep -q "mod-alpha.*@$D1" "$tmp/calls"; check "lock mutation: alpha's digest changed in its lock, the docker command line follows" $? "$(cat "$tmp/calls")"
  mktree "$r"
  sed -i.bak "s/prometheus.tag = v1/prometheus.tag = v9/" "$r/prod-new/modules/mod-alpha/one/observability/image.lock"
  go "$s" "$r"
  grep -q "quay.io/p/prom:v9@$D1" "$tmp/calls"; check "lock mutation: alpha's tag changed in its lock, the docker command line follows" $? "$(cat "$tmp/calls")"
  mktree "$r"
  sed -i.bak '/prometheus.digest/d' "$r/prod-new/modules/mod-alpha/one/observability/image.lock"
  go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-alpha: no pinned prometheus image' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "a lock with no digest is a FAIL naming the module (never a floating tag), docker not called for it" $? "rc=$rc $out"
  mktree "$r"

  # hardening of the container
  go "$s" "$r"
  local line f missing=""
  line="$(grep ' test rules ' "$tmp/calls" | head -n 1)"
  for f in "--network none" "--read-only" "--user 65534:65534" "--cpus 1" "--memory " "--pids-limit " "--entrypoint promtool" ":/a:ro" "--tmpfs /tmp:" "--rm"; do
    case "$line" in *"$f"*) ;; *) missing="$missing [$f]" ;; esac
  done
  [ -z "$missing" ]; check "container flags: no network, read-only root, non-root, cpu/memory/pids limits, read-only mount" $? "missing:$missing in $line"

  # zero discovered
  rm -rf "$r/prod-new/modules"; mkdir -p "$r/prod-new/modules"
  go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q 'no rules file found' <<<"$out" && [ ! -s "$tmp/calls" ]; check "zero rules files discovered is non-zero (and docker is never called)" $? "rc=$rc $out"
  mktree "$r"

  # a rules file with no test file
  rm "$r/prod-new/modules/mod-beta/two/observability/alerts/two.rules.test.yml"
  go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-beta: rules file two.rules.yml has NO test file' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ]; check "a rules file with NO test file is non-zero and names the module" $? "rc=$rc $out"
  mktree "$r"

  # a test file with no rules file
  rm "$r/prod-new/modules/mod-gamma/three/observability/alerts/three.rules.yml"
  go "$s" "$r"
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-gamma: test file three.rules.test.yml has NO rules file' <<<"$out"; check "a test file with NO rules file is non-zero and names the module" $? "rc=$rc $out"
  mktree "$r"

  # a failing promtool
  : >"$tmp/calls"; out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_FAIL=mod-beta bash "$s" --root "$r" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] && grep -qE '^FAIL mod-beta: promtool (check|test) rules' <<<"$out" && grep -q 'shim says boom' <<<"$out" && [ "$(grep -c '^PASS ' <<<"$out")" -eq 2 ] && grep -q '2 pass, 1 fail' <<<"$out"; check "a failing promtool is non-zero, names the module and its message, the others stay PASS" $? "rc=$rc $out"

  # a hanging promtool (skipped on mutant runs: it costs a second and no mutant is aimed at it)
  [ "$hang" = hang ] || return 0
  : >"$tmp/calls"; out="$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_SLEEP=5 MRT_TIMEOUT=1 MRT_JOBS=3 bash "$s" --root "$r" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] && grep -q '^FAIL mod-alpha: promtool check rules (rc 124' <<<"$out" && grep -q 'rm -f mrt-' "$tmp/calls"; check "a hung promtool is killed at the timeout: FAIL rc 124 and its container is removed by name" $? "rc=$rc $out"
}

# --- the real script, on the synthetic tree
before=$bad
cases "$script"

# --- this repository's own modules: every rules file found by an independent find yields one PASS line, with the lock's digest
want="$(find "$here/prod-new/modules" -type f -path '*/observability/alerts/*.rules.yml' | wc -l | tr -d ' ')"
go "$script" "$here"
[ "$want" -ge 9 ] && [ "$rc" -eq 0 ] && [ "$(grep -c '^PASS ' <<<"$out")" -eq "$want" ]; check "this repository: $want rules files found independently = $want PASS lines" $? "want=$want rc=$rc $(tail -n 3 <<<"$out")"
nd="$(grep -c "^PASS " <<<"$out")"; [ "$(grep -cE '@sha256:[0-9a-f]{64}' "$tmp/calls")" -eq $((nd * 2)) ]; check "this repository: every docker call carries a digest-pinned image taken from a lock" $? "$(head -n 2 "$tmp/calls")"
for m in db-sqlite db-mongo db-mysql broker-nats cache-redis broker-kafka broker-sqs cache-memcached db-postgres; do
  grep -q "^PASS $m:" <<<"$out" || fail "this repository: module $m is not discovered" "$out"
done
[ "$bad" -eq "$before" ] && pass "this repository: the five modules the defect named and the four others are all discovered"

# --- mutants of the script: each must turn at least one case RED (a real assertion, not an anchor miss)
mutant() { # name, sed expression; runs every case on the mutated copy with the counters saved and restored
  local name="$1" expr="$2" m="$tmp/mut.sh" sok sbad nb
  cp "$script" "$m"; sed -i.bak "$expr" "$m"; rm -f "$m.bak"
  if cmp -s "$script" "$m"; then fail "mutant anchor not found: $name"; return; fi
  sok=$ok; sbad=$bad
  cases "$m" nohang >"$tmp/mut.out" 2>&1
  nb=$bad; ok=$sok; bad=$sbad
  if [ "$nb" -gt "$sbad" ]; then pass "mutant RED: $name ($((nb - sbad)) cases)"; else fail "mutant stayed green: $name"; fi
}
mutant "the zero-discovered guard is removed" 's/"${#rules_files\[@\]}" -eq 0/"${#rules_files[@]}" -eq 99999/'
mutant "the missing-test-file guard is removed" 's/if \[ ! -f "${r%.yml}.test.yml" \]/if false/'
mutant "the image is a hard-coded digest, not the lock's" 's|"\$ref" \$sub|"quay.io/p/prom:v1@'"$D1"'" $sub|'
mutant "the network is not cut" 's/ --network none//'
mutant "a failing promtool no longer fails the script" 's/^\[ "\$fail" -eq 0 \] && \[ "\$pass" -gt 0 \]$/true/'
mutant "the test-file-without-rules check is removed" 's/if \[ ! -f "${t%.test.yml}.yml" \]/if false/'

echo "$ok ok, $bad failed"
[ "$bad" -eq 0 ]
