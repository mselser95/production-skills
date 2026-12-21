#!/usr/bin/env bash
# fetch-pinned-selftest.sh -- scripts/fetch-pinned.sh against a curl SHIM (hermetic: no network, no real sleep: the backoff command is
# injected through FETCH_PINNED_SLEEP and only recorded). The shim honours curl's real contract for `-fsSL -o OUT -w %{http_code}`: an
# HTTP error exits 22 with `curl: (22) The requested URL returned error: N` on stderr and the code on stdout; a network failure exits
# 6 / 7 / 28 with the code 000; a success writes OUT and prints 200. Proves: 504 then 200 is GREEN after 2 attempts (1 backoff);
# 504 x4 is RED after exactly 4 attempts and 3 backoffs (5 10 20); a checksum mismatch is RED on the FIRST attempt with no retry and
# no file left; 404 is RED with no retry; 429 and curl exits 6/7/28 are retried; a cache hit fetches nothing; a bad usage is exit 2;
# and three mutants (no retry, retry everything, skip the checksum) must each turn at least one case RED.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="$here/scripts/fetch-pinned.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fetch-pinned-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

GOOD=$(printf 'the pinned archive' | sha256sum | cut -d' ' -f1)
mkdir -p "$tmp/bin"
# SHIM_SCRIPT: one line per call: `ok` (writes the good payload), `bad` (writes another payload), `http N`, or `exit N`.
cat >"$tmp/bin/curl" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$SHIM_CALLS"
out=""; while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; esac; shift; done
n=$(wc -l <"$SHIM_CALLS")
line=$(sed -n "${n}p" "$SHIM_SCRIPT"); [ -n "$line" ] || line=$(tail -n 1 "$SHIM_SCRIPT")
set -- $line
case "$1" in
  ok)   printf 'the pinned archive' >"$out"; printf 200; exit 0 ;;
  bad)  printf 'a tampered archive' >"$out"; printf 200; exit 0 ;;
  http) printf '%s' "$2"; echo "curl: (22) The requested URL returned error: $2" >&2; exit 22 ;;
  exit) printf 000; echo "curl: ($2) network failure" >&2; exit "$2" ;;
esac
SHIM
chmod +x "$tmp/bin/curl"
printf '#!/usr/bin/env bash\necho "$*" >>"$NAP_CALLS"\n' >"$tmp/nap"; chmod +x "$tmp/nap"

# run SCRIPT SCRIPTLINES... -> sets rc, out, ncurl, nnap; the output file is $tmp/o/archive
run() {
  local sc="$1"; shift
  printf '%s\n' "$@" >"$tmp/shim.script"; : >"$tmp/calls"; : >"$tmp/naps"; rm -rf "$tmp/o"
  out=$(PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_SCRIPT="$tmp/shim.script" NAP_CALLS="$tmp/naps" \
    FETCH_PINNED_SLEEP="$tmp/nap" bash "$sc" "https://example.invalid/a.tgz" "$GOOD" "$tmp/o/archive" 2>&1); rc=$?
  ncurl=$(wc -l <"$tmp/calls" | tr -d ' '); nnap=$(wc -l <"$tmp/naps" | tr -d ' ')
}

cases() { # cases PREFIX SCRIPT
  local p="$1" sc="$2"
  run "$sc" 'http 504' ok
  check "$p 504 then 200: GREEN after 2 attempts, 1 backoff, file verified" "$([ $rc = 0 ] && [ $ncurl = 2 ] && [ $nnap = 1 ] && [ -f "$tmp/o/archive" ] && echo 0 || echo 1)" "rc=$rc curls=$ncurl naps=$nnap"
  run "$sc" 'http 504'
  check "$p 504 x4: RED after exactly 4 attempts, 3 backoffs, clear message" \
    "$([ $rc != 0 ] && [ $ncurl = 4 ] && [ $nnap = 3 ] && grep -q 'still failing after 4 attempts' <<<"$out" && [ ! -f "$tmp/o/archive" ] && echo 0 || echo 1)" "rc=$rc curls=$ncurl naps=$nnap"
  check "$p backoff is bounded (5 10 20, 35 s in all)" "$([ "$(tr '\n' ' ' <"$tmp/naps")" = '5 10 20 ' ] && echo 0 || echo 1)"
  run "$sc" bad ok
  check "$p checksum mismatch: RED on the first attempt, no retry, no file left" \
    "$([ $rc != 0 ] && [ $ncurl = 1 ] && [ $nnap = 0 ] && grep -q 'MISMATCH' <<<"$out" && [ ! -f "$tmp/o/archive" ] && echo 0 || echo 1)" "rc=$rc curls=$ncurl naps=$nnap"
  run "$sc" 'http 404' ok
  check "$p 404: RED, no retry" "$([ $rc != 0 ] && [ $ncurl = 1 ] && [ $nnap = 0 ] && grep -q 'not retried' <<<"$out" && echo 0 || echo 1)" "rc=$rc curls=$ncurl naps=$nnap"
  run "$sc" 'http 429' ok
  check "$p 429 is retried" "$([ $rc = 0 ] && [ $ncurl = 2 ] && echo 0 || echo 1)"
  local code
  for code in 6 7 28; do
    run "$sc" "exit $code" ok
    check "$p curl exit $code (network) is retried" "$([ $rc = 0 ] && [ $ncurl = 2 ] && [ $nnap = 1 ] && echo 0 || echo 1)"
  done
  run "$sc" 'exit 3' ok
  check "$p curl exit 3 (malformed URL) is not retried" "$([ $rc != 0 ] && [ $ncurl = 1 ] && echo 0 || echo 1)"
  run "$sc" 'http 403' ok
  check "$p 403: RED, no retry" "$([ $rc != 0 ] && [ $ncurl = 1 ] && echo 0 || echo 1)"
  # cache hit: the file already matches the pin
  printf '%s\n' ok >"$tmp/shim.script"; : >"$tmp/calls"; mkdir -p "$tmp/o"; printf 'the pinned archive' >"$tmp/o/archive"
  PATH="$tmp/bin:$PATH" SHIM_CALLS="$tmp/calls" SHIM_SCRIPT="$tmp/shim.script" bash "$sc" "https://example.invalid/a.tgz" "$GOOD" "$tmp/o/archive" >/dev/null 2>&1; rc=$?
  check "$p cache hit: nothing fetched" "$([ $rc = 0 ] && [ ! -s "$tmp/calls" ] && echo 0 || echo 1)"
  bash "$sc" only-one >/dev/null 2>&1; rc=$?
  check "$p usage error is exit 2" "$([ $rc = 2 ] && echo 0 || echo 1)"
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
  if ! edit "$d/scripts/fetch-pinned.sh" "$2" "$3"; then fail "mutant $1 did not apply"; return; fi
  local b0=$bad o0=$ok
  cases "mutant-$1:" "$d/scripts/fetch-pinned.sh" >"$d/out" 2>&1
  local red; red=$(grep -c '^FAIL' "$d/out")
  bad=$b0; ok=$o0
  if [ "$red" -gt 0 ]; then pass "mutant $1 is RED ($red cases)"; else fail "mutant $1 stayed GREEN"; fi
  if [ "$red" -gt 0 ]; then echo "MUTATION-RED: $1"; fi
}
mutant no-retry 'if [ "$attempt" -ge 4 ]; then' 'if [ "$attempt" -ge 1 ]; then'
mutant retry-everything 'if [ "$transient" != 1 ]; then' 'if false; then'
mutant skip-checksum 'if echo "$want  $out" | sha256sum -c - >/dev/null 2>&1; then echo "fetch-pinned: $url attempt' 'if true; then echo "fetch-pinned: $url attempt'

echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
