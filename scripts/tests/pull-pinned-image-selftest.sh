#!/usr/bin/env bash
# pull-pinned-image-selftest.sh -- scripts/pull-pinned-image.sh against a docker SHIM on PATH (hermetic: no Docker, no network, no
# real sleep: the backoff command is injected through PULL_PINNED_SLEEP and only recorded; verdicts are ATTEMPT COUNTS and the order
# of sources, never elapsed time). The shim answers one scripted line per `docker pull` call (`ok` or the stderr text of a failure).
# Proves: the mirror succeeds (1 pull, from mirror.gcr.io by digest, tagged after); the mirror fails permanently and docker.io
# succeeds; a transient failure then success (retried, 1 backoff); a permanent failure on both sources exits after exactly 2 pulls and
# no backoff; a digest mismatch on both fails and is never retried; 3 transient failures on a source stop at 3 attempts with backoff
# 3 6; a non-Hub image never touches the mirror; a ref that is not digest-pinned is refused. Mutants: no retry, retry everything,
# no mirror fallthrough, mirror skipped, quota not classified (the mirror is retried). Each must turn at least one case RED.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="$here/scripts/pull-pinned-image.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pullpinned-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

D=sha256:1111111111111111111111111111111111111111111111111111111111111111
HUB="postgres:18.7-alpine@$D"
mkdir -p "$tmp/bin"
cat >"$tmp/bin/docker" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$SHIM_CALLS"
[ "${1:-}" = pull ] || exit 0
n=$(grep -c '^pull' "$SHIM_CALLS")
line=$(sed -n "${n}p" "$SHIM_SCRIPT"); [ -n "$line" ] || line=$(tail -n 1 "$SHIM_SCRIPT")
if [ "$line" = ok ]; then echo "${*: -1}"; exit 0; fi
echo "$line" >&2
exit 1
SHIM
chmod +x "$tmp/bin/docker"
printf '#!/usr/bin/env bash\necho "$*" >>"$NAP_CALLS"\n' >"$tmp/nap"; chmod +x "$tmp/nap"

TRANSIENT='Error response from daemon: error from registry: failed to resolve reference "docker.io/library/postgres@sha256:1111": dial tcp 1.2.3.4:443: i/o timeout'
R503='Error response from daemon: received unexpected HTTP status: 503 Service Unavailable'
UNKNOWN='Error response from daemon: manifest for mirror.gcr.io/library/postgres@sha256:1111 not found: manifest unknown: manifest unknown'
QUOTA="ERROR: error from registry: Quota exceeded for quota metric 'Requests per project in the US multi-region' of service 'artifactregistry.googleapis.com'"
RESEX='Error response from daemon: rpc error: code = ResourceExhausted desc = RESOURCE_EXHAUSTED: too many requests'
MISMATCH='Error response from daemon: error pulling image configuration: Digest did not match, expected sha256:1111, got sha256:2222'

# run SCRIPT REF SCRIPTLINES... -> sets rc, out, ndock (pulls), nnap (backoffs)
run() {
  local sc="$1" ref="$2"; shift 2
  printf '%s\n' "$@" >"$tmp/shim.script"; : >"$tmp/calls"; : >"$tmp/naps"
  out=$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_SCRIPT="$tmp/shim.script" NAP_CALLS="$tmp/naps" \
    PULL_PINNED_SLEEP="$tmp/nap" PULL_PINNED_LOCAL_TAG="${PULL_PINNED_LOCAL_TAG:-}" bash "$sc" "$ref" 2>&1); rc=$?
  ndock=$(grep -c '^pull' "$tmp/calls"); nnap=$(wc -l <"$tmp/naps" | tr -d ' ')
}
pull_n() { grep '^pull' "$tmp/calls" | sed -n "${1}p"; }

cases() { # cases PREFIX SCRIPT
  local p="$1" sc="$2"
  run "$sc" "$HUB" ok
  check "$p mirror succeeds: GREEN, exactly 1 pull, from mirror.gcr.io by digest, no backoff" \
    "$([ $rc = 0 ] && [ $ndock = 1 ] && [ $nnap = 0 ] && [ "$(pull_n 1)" = "pull --quiet mirror.gcr.io/library/postgres@$D" ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  check "$p mirror success tags repo:tag for the tag@digest reference" "$(grep -q "^tag mirror.gcr.io/library/postgres@$D postgres:18.7-alpine" "$tmp/calls" && echo 0 || echo 1)"
  run "$sc" "$HUB" "$UNKNOWN" ok
  check "$p mirror lacks it (manifest unknown), docker.io succeeds: GREEN, 2 pulls, mirror first, no backoff" \
    "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 0 ] && [ "$(pull_n 2)" = "pull --quiet $HUB" ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$TRANSIENT" ok
  check "$p transient mirror failure then success: GREEN, 2 pulls, 1 backoff, retried on the SAME source" \
    "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 1 ] && [ "$(pull_n 1)" = "$(pull_n 2)" ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$R503" ok
  check "$p HTTP 503 is transient" "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 1 ] && echo 0 || echo 1)"
  run "$sc" "$HUB" "$QUOTA" ok
  check "$p quota exceeded on the mirror: docker.io succeeds, exactly 2 pulls, mirror pulled ONCE (not retried), no backoff" \
    "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 0 ] && [ "$(grep -c 'mirror.gcr.io' "$tmp/calls")" = 1 ] && [ "$(pull_n 2)" = "pull --quiet $HUB" ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$RESEX" ok
  check "$p RESOURCE_EXHAUSTED on the mirror moves to docker.io at once: 2 pulls, no backoff" \
    "$([ $rc = 0 ] && [ $ndock = 2 ] && [ $nnap = 0 ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$QUOTA" "$QUOTA"
  check "$p quota on the LAST source is still retried: mirror 1 pull, docker.io 3 pulls, backoff 3 6" \
    "$([ $rc != 0 ] && [ $ndock = 4 ] && [ "$(tr '\n' ' ' <"$tmp/naps")" = '3 6 ' ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$(tr '\n' ' ' <"$tmp/naps")"
  run "$sc" "$HUB" "$UNKNOWN" "$UNKNOWN"
  check "$p permanent failure on both sources: RED fast, exactly 2 pulls, no backoff" \
    "$([ $rc != 0 ] && [ $ndock = 2 ] && [ $nnap = 0 ] && grep -q 'permanent failure, not retried' <<<"$out" && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$MISMATCH"
  check "$p digest mismatch on both sources: RED, 2 pulls, never retried" \
    "$([ $rc != 0 ] && [ $ndock = 2 ] && [ $nnap = 0 ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$nnap"
  run "$sc" "$HUB" "$TRANSIENT"
  check "$p transient everywhere: RED, 3 attempts per source (6 pulls), backoff 3 6 per source, total backoff <= 30 s" \
    "$([ $rc != 0 ] && [ $ndock = 6 ] && [ "$(tr '\n' ' ' <"$tmp/naps")" = '3 6 3 6 ' ] && echo 0 || echo 1)" "rc=$rc pulls=$ndock naps=$(tr '\n' ' ' <"$tmp/naps")"
  run "$sc" "quay.io/prometheus/prometheus:v3.0.0@$D" ok
  check "$p a non-Hub image never touches the mirror" \
    "$([ $rc = 0 ] && [ $ndock = 1 ] && ! grep -q mirror.gcr.io "$tmp/calls" && echo 0 || echo 1)"
  run "$sc" "timescale/timescaledb:2.32.1-pg18@$D" ok
  check "$p a namespaced Hub image maps to mirror.gcr.io/<ns>/<name>@digest" \
    "$([ "$(pull_n 1)" = "pull --quiet mirror.gcr.io/timescale/timescaledb@$D" ] && echo 0 || echo 1)"
  PULL_PINNED_LOCAL_TAG=localhost/x:pinned run "$sc" "$HUB" "$QUOTA" ok
  check "$p PULL_PINNED_LOCAL_TAG tags the image from the docker.io fallback source" "$(grep -q "^tag $HUB localhost/x:pinned" "$tmp/calls" && echo 0 || echo 1)"
  run "$sc" "postgres:18.7-alpine"
  check "$p a ref without a digest is refused (exit 2), nothing pulled" "$([ $rc = 2 ] && [ $ndock = 0 ] && echo 0 || echo 1)"
}

cases real "$script"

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
  if ! edit "$d/scripts/pull-pinned-image.sh" "$2" "$3"; then fail "mutant $1 did not apply"; return; fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$d/scripts/pull-pinned-image.sh" 2>/dev/null; then fail "mutant $1 does not parse"; return; fi # p692 parse guard
  local b0=$bad o0=$ok
  cases "mutant-$1:" "$d/scripts/pull-pinned-image.sh" >"$d/out" 2>&1
  local red; red=$(grep -c '^FAIL' "$d/out")
  # p692 positive requirement: a mutant that ran leaves untouched cases green; every case failing is a crash, not a catch
  if ! grep -q '^ok ' "$d/out"; then bad=$b0; ok=$o0; fail "mutant $1 crashed: no case passed"; return; fi
  bad=$b0; ok=$o0
  if [ "$red" -gt 0 ]; then pass "mutant $1 is RED ($red cases)"; else fail "mutant $1 stayed GREEN"; fi
  if [ "$ok" -gt "$o0" ]; then echo "MUTATION-RED: $1"; fi
}
mutant no-retry 'if [ "$attempt" -ge 3 ]; then' 'if [ "$attempt" -ge 1 ]; then'
mutant retry-everything 'if [ "$class" != transient ]; then' 'if false; then'
mutant no-fallthrough 'if [ "$si" -lt "$n" ]; then echo "pull-pinned-image: $src: permanent, falling back to the next source" >&2; break; fi' 'echo x >&2; exit 1'
mutant no-quota-skip 'if [ "$class" = transient ] && is_quota "$err" && [ "$si" -lt "$n" ]; then' 'if false; then'
mutant mirror-skipped 'if [ -n "$hub_path" ] && [ -n "$mirror" ]; then' 'if false; then'

echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
