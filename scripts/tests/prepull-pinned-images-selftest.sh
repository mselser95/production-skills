#!/usr/bin/env bash
# prepull-pinned-images-selftest.sh -- scripts/prepull-pinned-images.sh against a docker SHIM on PATH (hermetic: no Docker, no network,
# no real sleep: the backoff command is injected through PREPULL_SLEEP and only recorded). The shim honours docker's contract: a failed
# pull exits 1 with `Error response from daemon: ...` (or `Get "https://...": ...`) on STDERR and nothing on stdout; a quiet success
# prints the ref and exits 0. Proves: timeout then success is GREEN after 2 attempts (one recorded backoff); 4 timeouts is RED with a
# clear message after exactly 4 attempts and 3 backoffs; `manifest unknown`, a digest mismatch and unauthorized are RED on the FIRST
# attempt with no backoff; HTTP 503 and connection refused are retried; no pinned ref in any lock is RED without a pull; and three
# mutants (retry everything, no retry, no classification) must each turn at least one case RED.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="$here/scripts/prepull-pinned-images.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/prepull-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

D1=sha256:1111111111111111111111111111111111111111111111111111111111111111
mkdir -p "$tmp/bin"
# SHIM_SCRIPT: file with one line per call, `ok` or the stderr text of a failing pull; past its end the last line repeats.
cat >"$tmp/bin/docker" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$SHIM_CALLS"
[ "${1:-}" = pull ] || exit 0
n=$(wc -l <"$SHIM_CALLS")
line=$(sed -n "${n}p" "$SHIM_SCRIPT"); [ -n "$line" ] || line=$(tail -n 1 "$SHIM_SCRIPT")
if [ "$line" = ok ]; then echo "${*: -1}"; exit 0; fi
echo "$line" >&2
exit 1
SHIM
chmod +x "$tmp/bin/docker"
printf '#!/usr/bin/env bash\necho "$*" >>"$NAP_CALLS"\n' >"$tmp/nap"; chmod +x "$tmp/nap"

TIMEOUT='Error response from daemon: Head "https://quay.io/v2/prometheus/prometheus/manifests/sha256:9332": dial tcp 3.33.0.1:443: i/o timeout'
UNKNOWN='Error response from daemon: manifest for quay.io/prometheus/prometheus@sha256:1111 not found: manifest unknown: manifest unknown'
MISMATCH='Error response from daemon: error pulling image configuration: download failed after attempts=1: Digest did not match, expected sha256:1111, got sha256:2222'
UNAUTH='Error response from daemon: unauthorized: authentication required'
R503='Error response from daemon: received unexpected HTTP status: 503 Service Unavailable'
REFUSED='Error response from daemon: Get "https://quay.io/v2/": dial tcp 3.33.0.1:443: connect: connection refused'

# mkrepo DIR [withref]: a repo with one module lock (or none)
mkrepo() {
  mkdir -p "$1/prod-new/modules/db/postgres/observability"
  if [ "${2:-}" = withref ]; then
    printf 'prometheus.image = quay.io/prometheus/prometheus\nprometheus.tag = v3.0.0\nprometheus.digest = %s\n' "$D1" \
      >"$1/prod-new/modules/db/postgres/observability/image.lock"
  fi
}

# run LABEL SCRIPT_FILE REPO SCRIPTLINES... -> sets rc, out, ndock, nnap
run() {
  local sc="$1" repo="$2"; shift 2
  printf '%s\n' "$@" >"$tmp/shim.script"; : >"$tmp/calls"; : >"$tmp/naps"
  out=$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_SCRIPT="$tmp/shim.script" NAP_CALLS="$tmp/naps" \
    PREPULL_ROOT="$repo" PREPULL_SLEEP="$tmp/nap" bash "$sc" 2>&1); rc=$?
  ndock=$(grep -c '^pull' "$tmp/calls"); nnap=$(wc -l <"$tmp/naps" | tr -d ' ')
}

mkrepo "$tmp/r" withref; mkrepo "$tmp/empty"

cases() { # cases PREFIX SCRIPT
  local p="$1" sc="$2"
  run "$sc" "$tmp/r" "$TIMEOUT" ok
  check "$p timeout then success: GREEN after 2 attempts, 1 backoff" "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 1 ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  check "$p the pull is by tag@digest" "$(grep -q "prometheus:v3.0.0@$D1" "$tmp/calls" && echo 0 || echo 1)"
  run "$sc" "$tmp/r" "$TIMEOUT"
  check "$p 4 timeouts: RED after exactly 4 attempts, 3 backoffs, clear message" \
    "$([ $rc != 0 ] && [ $ndock = 4 ] && [ $nnap = 3 ] && grep -q 'still failing after 4 attempts' <<<"$out" && grep -q 'attempt 1/4: failed (network)' <<<"$out" && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  check "$p backoff is exponential and bounded (5 10 20)" "$([ "$(tr '\n' ' ' <"$tmp/naps")" = '5 10 20 ' ] && echo 0 || echo 1)"
  run "$sc" "$tmp/r" "$UNKNOWN"
  check "$p manifest unknown: RED on the first attempt, no retry" "$([ $rc != 0 ] && [ $ndock = 1 ] && [ $nnap = 0 ] && grep -q 'not retried' <<<"$out" && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$tmp/r" "$MISMATCH" ok
  check "$p digest mismatch: RED, no retry (never retried away)" "$([ $rc != 0 ] && [ $ndock = 1 ] && [ $nnap = 0 ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$tmp/r" "$UNAUTH" ok
  check "$p unauthorized: RED, no retry" "$([ $rc != 0 ] && [ $ndock = 1 ] && echo 0 || echo 1)"
  run "$sc" "$tmp/r" "$R503" ok
  check "$p HTTP 503 is retried" "$([ $rc = 0 ] && [ $ndock = 2 ] && echo 0 || echo 1)"
  run "$sc" "$tmp/r" "$REFUSED" ok
  check "$p connection refused is retried" "$([ $rc = 0 ] && [ $ndock = 2 ] && echo 0 || echo 1)"
  run "$sc" "$tmp/empty" ok
  check "$p no refs: RED, nothing pulled" "$([ $rc != 0 ] && [ $ndock = 0 ] && grep -q 'no pinned prometheus image' <<<"$out" && echo 0 || echo 1)"
}

cases real "$script"

# mutants: each must turn at least one case RED (counted from a nested run of the cases against the mutated copy)
edit() { python3 -I - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1: sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
}
mutant() { # mutant NAME OLD NEW
  local d="$tmp/mut-$1"; mkdir -p "$d/scripts"; cp "$script" "$d/scripts/"
  if ! edit "$d/scripts/prepull-pinned-images.sh" "$2" "$3"; then fail "mutant $1 did not apply"; return; fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$d/scripts/prepull-pinned-images.sh" 2>/dev/null; then fail "mutant $1 does not parse"; return; fi # p692 parse guard
  local b0=$bad o0=$ok
  cases "mutant-$1:" "$d/scripts/prepull-pinned-images.sh" >"$d/out" 2>&1
  local red; red=$(grep -c '^FAIL' "$d/out")
  # p692 positive requirement: a mutant that ran leaves untouched cases green; every case failing is a crash, not a catch
  if ! grep -q '^ok ' "$d/out"; then bad=$b0; ok=$o0; fail "mutant $1 crashed: no case passed"; return; fi
  # cases() mutated the counters; restore them and judge the mutant on its own output
  bad=$b0; ok=$o0
  if [ "$red" -gt 0 ]; then pass "mutant $1 is RED ($red cases)"; else fail "mutant $1 stayed GREEN"; fi
  if [ "$ok" -gt "$o0" ]; then echo "MUTATION-RED: $1"; fi
}
mutant retry-everything 'if [ "$class" != network ]; then' 'if false; then'
mutant no-retry 'if [ "$attempt" -ge 4 ]; then' 'if [ "$attempt" -ge 1 ]; then'
mutant no-classification 'class=$(classify "$err")' 'class=network'

echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
