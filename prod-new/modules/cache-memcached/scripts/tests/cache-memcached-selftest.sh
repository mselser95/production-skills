#!/usr/bin/env bash
# cache-memcached-selftest.sh - hermetic: drives scripts/cache-memcached-check.sh over a COPY of the real module
# with ONE MUTATION PER RULE, each of which must turn the check RED naming that rule. A green control comes first.
# Needs python3 + PyYAML (ps-ci). Run: docker run --rm -u 1000 -v $PWD:/w:ro -w /w ps-ci:26.04 bash scripts/tests/cache-memcached-selftest.sh
set -uo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
pass=0 total=0 bad=0
# SELFTEST_ONLY=<regex> runs only the cases whose "<RULE> <label>" (a mutation), "GREEN <label>" (an honest variant) or "control" matches, and FAILS when it
# matches none; an unselected case does none of its work. SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case the full run reports, the filter
# ignored) and exits 0 before any case executes. Every case registers through reg_ and reports exactly once; the last case checks that, and the hook.
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N + 1)); [ -z "$CNT" ] || return 1; sel "$1" || return 1; S=$((S + 1)); }
reset() { rm -rf "$work/m"; mkdir "$work/m"; cp -R "$here/memcached" "$here/scripts" "$work/m/"; }
rep() { # file old new : literal replace, refuses a no-op (a mutation that changes nothing proves nothing)
  python3 -I - "$work/m/$1" "$2" "$3" <<'PY' || { echo "SELFTEST-ERROR: mutation did not apply ($1: $2)"; exit 2; }
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
}
run() { bash "$work/m/scripts/cache-memcached-check.sh" "$work/m" 2>&1; }
expect_red() { # rule label
  local out; out="$(run)"; total=$((total + 1))
  if grep -q "^FAIL $1:" <<<"$out"; then pass=$((pass + 1)); echo "RED   $1  ($2)"
  else bad=$((bad + 1)); echo "NOT-RED $1  ($2)"; echo "$out" | tail -3; fi
  grep -q "^FAIL $1:" <<<"$out" && echo "MUTATION-RED: $1/$2"
}
mut() { reg_ "$1 $2" || return 0; reset; rep "$3" "$4" "$5"; expect_red "$1" "$2"; } # rule label file old new

if reg_ "control"; then
  reset
  out="$(run)"; total=$((total + 1))
  last=$(echo "$out" | tail -1)
  if grep -q ": OK$" <<<"$last"; then pass=$((pass + 1)); echo "GREEN control"; else bad=$((bad + 1)); echo "NOT-GREEN control"; echo "$out" | tail -5; fi
fi

C=memcached/compose.yml T=memcached/compose.tls.yml O=memcached/compose.observability.yml OT=memcached/compose.observability.tls.yml
D=memcached/observability
mut PIN-IMAGE "dev compose uses :latest" $C 'memcached:1.6.45-alpine@sha256:084fb554292d1447bc2c68b80c2331b98834514f56c866bc21a61be3c2ee376d' 'memcached:latest'
mut PIN-IMAGE "prod overlay uses another digest" $T 'sha256:084fb55' 'sha256:184fb55'
mut PIN-PLATFORM "lock pins the amd64 digest as the index" memcached/image.lock 'memcached.digest = sha256:084fb554292d1447bc2c68b80c2331b98834514f56c866bc21a61be3c2ee376d' 'memcached.digest = sha256:4c212724c5f8a4db867cf61626dff2d4447a0474d5a103093fe61d663e535f64'
mut PIN-TAG "lock tag latest" memcached/image.lock 'memcached.tag = 1.6.45-alpine' 'memcached.tag = latest'
mut FLAG-MISSING "no -U" $C '"-U", "0", ' ''
mut FLAG-MISSING "no -I in prod" $T '"-I", "1m", ' ''
mut FLAG-VALUE "-U 11211 (UDP on)" $C '"-U", "0"' '"-U", "11211"'
mut FLAG-VALUE "-B auto" $T '"-B", "ascii"' '"-B", "auto"'
mut FLAG-FORBIDDEN "-A (shutdown command)" $C '"-t", "4"' '"-t", "4", "-A"'
mut FLAG-FORBIDDEN "-vv logs every request" $T '"-t", "4"' '"-t", "4", "-vv"'
mut FLAG-FORBIDDEN "-Y clear-text auth file" $C '"-t", "4"' '"-t", "4", "-Y", "/x"'
mut SAME-FLAGS "-c differs in the overlay" $T '"-c", "1024"' '"-c", "2048"'
mut TLS-ENABLE "no -Z in prod" $T '"-Z", ' ''
mut TLS-VERIFY "ssl_verify_mode=1" $T ',ssl_verify_mode=2,' ',ssl_verify_mode=1,'
mut TLS-MINVERSION "ssl_min_version=0 (tlsv1.0)" $T ',ssl_min_version=2"' ',ssl_min_version=0"'
mut TLS-FILES "key from /etc" $T 'ssl_key=/run/secrets/mc_server_key' 'ssl_key=/etc/mc.key'
mut PORTS "publishes 0.0.0.0:11211" $C '    restart: unless-stopped
    networks: [mc]
    healthcheck:' '    ports: ["0.0.0.0:11211:11211"]
    restart: unless-stopped
    networks: [mc]
    healthcheck:'
mut HARDEN "rootfs writable" $C 'read_only: true' 'read_only: false'
mut HARDEN "caps not dropped" $C 'cap_drop: [ALL]' 'cap_drop: []'
mut HARDEN "runs as root" $C 'user: "11211:11211"' 'user: "0:0"'
mut NETWORK "network not internal" $C 'internal: true' 'internal: false'
mut MEMLIMIT "container limit below -m" $C 'mem_limit: 144m' 'mem_limit: 64m'
mut EXPORTER-PIN "exporter by tag only" $O '@sha256:1458b31d4cae1a6618e85c8d31ecc49c4ebdcee3c8530be8d80d93e8792c4a58' ''
mut EXPORTER-HARDEN "exporter writable" $O 'read_only: true' 'read_only: false'
mut EXPORTER-SLAB "per-slab series on" $O ', "--no-collector.slab"' ''
mut EXPORTER-TLS "exporter skips verification" $OT '"--memcached.tls.enable"' '"--memcached.tls.enable", "--memcached.tls.insecure-skip-verify"'
mut GITIGNORE ".env not ignored" memcached/.gitignore '.env
' ''
mut RING "ring has no nodes" memcached/ring.json '"nodes": [' '"nodez": ['
mut RING "hash modula-crc32" memcached/ring.json '"ketama-md5"' '"modula-crc32"'
mut RING "weight 0" memcached/ring.json '"weight": 1' '"weight": 0'
mut RING "address differs from compose" memcached/ring.json '"memcached:11211"' '"cache:11211"'
mut RING ".env.example MEMCACHED_SERVERS differs" memcached/.env.example 'MEMCACHED_SERVERS=memcached:11211' 'MEMCACHED_SERVERS=other:11211'
mut README "README drops the paper" memcached/README.md 'Scaling
Memcache at Facebook' 'a paper'
mut CLIENT-DOC "CLIENT.md drops a contract link" memcached/CLIENT.md 'contracts/swr.md' 'contracts/swrx.md'
mut CLIENT-DOC "CLIENT.md drops the whole-seconds TTL rule" memcached/CLIENT.md 'WHOLE SECONDS' 'UNITS'
mut CLIENT-DOC "CLIENT.md drops the two-key limit" memcached/CLIENT.md 'TWO keys' 'some keys'
mut CLIENT-DOC "CLIENT.md no longer names its live proof" memcached/CLIENT.md 'cache-memcached-guards-live.sh' 'the live script'
mut README "README has no Not done section" memcached/README.md '## Not done' '## Later'
if reg_ "README README never points to CLIENT.md"; then
reset; python3 -I - "$work/m/memcached/README.md" <<'PY' || exit 2
import sys
p = sys.argv[1]
s = open(p).read()
open(p, "w").write(s.replace("CLIENT.md", "the client guide"))
PY
expect_red README "README never points to CLIENT.md"
fi
if reg_ "CLIENT-DOC CLIENT.md deleted"; then reset; rm "$work/m/memcached/CLIENT.md"; expect_red CLIENT-DOC "CLIENT.md deleted"; fi
if reg_ "CLIENT-DOC guards live script deleted"; then reset; rm "$work/m/scripts/cache-memcached-guards-live.sh"; expect_red CLIENT-DOC "guards live script deleted"; fi
if reg_ "CLIENT-DOC guards probe deleted"; then reset; rm "$work/m/scripts/cache-memcached-guards-probe.py"; expect_red CLIENT-DOC "guards probe deleted"; fi
mut UNKNOWN-METRIC "alert uses an unlisted metric" $D/alerts/memcached.rules.yml 'expr: memcached_up == 0' 'expr: memcached_bogus_total == 0'
mut ORPHAN-METRIC "required metric no alert uses" $D/required-metrics.txt 'memcached_current_items                        # dashboard-only' 'memcached_current_items                        # why'
mut ANNOTATION "alert without summary" $D/alerts/memcached.rules.yml 'summary: "memcached {{ $labels.instance }} is down or unreachable"' 'x: y'
mut RUNBOOK-ANCHOR "runbook heading renamed" $D/RUNBOOK.md '## MemcachedDown' '## Down'
mut LOCK-STALE "lock older than a year" memcached/image.lock 'verified_utc = 2026-12-04' 'verified_utc = 2024-01-01'
mut TEST-ORPHAN "test names an unknown alert" $D/alerts/memcached.rules.test.yml 'alertname: MemcachedDown' 'alertname: MemcachedGone'
# deleting the cases of one alert (needs yaml): firing-only and quiet-only
for kind in fires quiet; do
  if [ "$kind" = fires ]; then reg_ "NO-FIRING-TEST ItemTooLarge firing cases deleted" || continue; else reg_ "NO-QUIET-TEST ItemTooLarge quiet cases deleted" || continue; fi
  reset
  python3 -I - "$work/m/$D/alerts/memcached.rules.test.yml" "$kind" <<'PY'
import sys, yaml
p, kind = sys.argv[1:3]
t = yaml.safe_load(open(p))
keep = []
for c in t["tests"]:
    a = c["alert_rule_test"][0]
    firing = bool(a["exp_alerts"])
    if a["alertname"] == "MemcachedItemTooLarge" and firing == (kind == "fires"):
        continue
    keep.append(c)
t["tests"] = keep
open(p, "w").write(yaml.safe_dump(t, sort_keys=False))
PY
  [ "$kind" = fires ] && expect_red NO-FIRING-TEST "ItemTooLarge firing cases deleted" || expect_red NO-QUIET-TEST "ItemTooLarge quiet cases deleted"
done
I=memcached/tls/tls-init.sh
mut TLS-KEYMODE "keys and certs 0644 together (the original bug)" $I 'chmod 0600 ./*.key' 'chmod 0644 ./*.crt ./*.key'
mut TLS-KEYMODE "keys 0640" $I 'chmod 0600 ./*.key' 'chmod 0640 ./*.key'
mut TLS-KEYMODE "no umask 077" $I 'umask 077
' ''
mut TLS-KEYMODE "directory not 0700" $I 'chmod 0700 "$dir"' 'chmod 0755 "$dir"'
mut TLS-USER "memcached runs as root in the prod overlay" $T '${MEMCACHED_UID:-11211}' '0'
mut TLS-USER "exporter user dropped" $OT 'user: "${MEMCACHED_UID:-65534}:${MEMCACHED_GID:-65534}"' 'user: "${MEMCACHED_UID}:${MEMCACHED_GID}"'
if reg_ "SECRET-FILE a real file in secrets/"; then reset; printf 'x' >"$work/m/memcached/secrets/server.key"; expect_red SECRET-FILE "a real file in secrets/"; fi
if reg_ "SECRET-PEM a private key in the tree"; then reset; printf -- '-----BEGIN %s-----\n' "EC PRIVATE KEY" >"$work/m/memcached/tls/leak.pem"; expect_red SECRET-PEM "a private key in the tree"; fi
# an exp_alerts nobody STATED (omitted, bare, null, ~) is one finding per alert; [ ] and a trailing comment are still a quiet case
Q=$'    exp_alerts: []\n'; X=$'  - eval_time: 1m\n    alertname: MemcachedDown\n'
mut NO-QUIET-TEST "a case with exp_alerts omitted" memcached/observability/alerts/memcached.rules.test.yml "$Q" "$Q$X"
mut NO-QUIET-TEST "a case with a bare exp_alerts" memcached/observability/alerts/memcached.rules.test.yml "$Q" "$Q$X"$'    exp_alerts:\n'
mut NO-QUIET-TEST "a case with exp_alerts null" memcached/observability/alerts/memcached.rules.test.yml "$Q" "$Q$X"$'    exp_alerts: null\n'
mut NO-QUIET-TEST "a case with exp_alerts ~" memcached/observability/alerts/memcached.rules.test.yml "$Q" "$Q$X"$'    exp_alerts: ~\n'
green() { # green label file old new: a LEGITIMATE respelling; the check must stay green
  reg_ "GREEN $1" || return 0; reset; rep "$2" "$3" "$4"; local out last; out="$(run)"; total=$((total + 1)); last=$(echo "$out" | tail -1)
  if grep -q ": OK$" <<<"$last"; then pass=$((pass + 1)); echo "GREEN $1"; else bad=$((bad + 1)); echo "NOT-GREEN $1"; echo "$out" | tail -3; fi; }
green "a reworded CLIENT.md retry row" memcached/CLIENT.md '| Retries | none on a read;' '| Retries | none on a read, and'
# every firing entry carries the rule's severity (wrong, omitted exp_labels, null, ~)
mut NO-FIRING-TEST "a firing entry with the wrong severity" memcached/observability/alerts/memcached.rules.test.yml $'    - exp_labels:\n        severity: page\n        instance: mc:9150\n' $'    - exp_labels:\n        severity: warning\n        instance: mc:9150\n'
mut NO-FIRING-TEST "a firing entry with no exp_labels" memcached/observability/alerts/memcached.rules.test.yml $'    - exp_labels:\n        severity: page\n        instance: mc:9150\n' $'    - exp_annotations: {}\n'
mut NO-FIRING-TEST "a firing entry with exp_labels null" memcached/observability/alerts/memcached.rules.test.yml $'    - exp_labels:\n        severity: page\n        instance: mc:9150\n' $'    - exp_labels: null\n'
mut NO-FIRING-TEST "a firing entry with exp_labels ~" memcached/observability/alerts/memcached.rules.test.yml $'    - exp_labels:\n        severity: page\n        instance: mc:9150\n' $'    - exp_labels: ~\n'
green "a quiet case written exp_alerts: [ ]" memcached/observability/alerts/memcached.rules.test.yml 'exp_alerts: []' 'exp_alerts: [ ]'
green "a quiet case with a trailing comment" memcached/observability/alerts/memcached.rules.test.yml 'exp_alerts: []' 'exp_alerts: []  # quiet'

# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered, and every selected
# case must have reported exactly once (a case that reports without reg_, or registers and never reports, turns this red)
if reg_ "selftest-count the count hook equals this run, every case reported once"; then
  total=$((total + 1))
  hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [ "$hook" = "$N" ] && [ "$total" = "$S" ]; then pass=$((pass + 1)); echo "COUNT selftest-count  (the count hook equals this run, every case reported once)"
  else bad=$((bad + 1)); echo "NOT-COUNT selftest-count  (hook says '$hook', this run registered $N; selected $S, reported $((total - 1)))"; fi
fi
[ -z "$CNT" ] || { echo "would run: $N ok"; exit 0; }
if [ -n "${SELFTEST_ONLY:-}" ] && [ "$S" = 0 ]; then echo "cache-memcached-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
echo "cache-memcached-selftest: $pass/$total ok"
[ "$bad" = 0 ] && exit 0 || exit 1
