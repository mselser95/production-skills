#!/usr/bin/env bash
# fetch-pinned.sh URL SHA256 OUT -- download one pinned tool archive and ALWAYS verify its sha256. The download is retried ONLY on a
# transient failure: an HTTP 5xx, 408 or 429 (curl exit 22 with that code), or a network-class curl exit (6 resolve, 7 connect, 28
# timeout, 35 TLS, 52 empty reply, 55/56 send/recv). At most 4 attempts, backoff 5 s, 10 s, 20 s (35 s of waiting). Anything else
# (404, 403, any other curl exit) fails on the FIRST attempt, and a checksum mismatch is never retried: the bad file is removed and
# the script exits 1. An OUT that already matches SHA256 is a cache hit and nothing is fetched. Every attempt is printed.
# Env: FETCH_PINNED_CURL (curl command, default curl), FETCH_PINNED_SLEEP (backoff command, default sleep).
# Exit: 0 verified - 1 failed (HTTP, network, or checksum) - 2 usage.
set -uo pipefail
[ $# -eq 3 ] || { echo "usage: fetch-pinned.sh URL SHA256 OUT" >&2; exit 2; }
url=$1; want=$2; out=$3
curl_cmd="${FETCH_PINNED_CURL:-curl}"; nap="${FETCH_PINNED_SLEEP:-sleep}"

if [ -f "$out" ] && echo "$want  $out" | sha256sum -c - >/dev/null 2>&1; then echo "fetch-pinned: $out: cache hit, sha256 ok"; exit 0; fi
mkdir -p "$(dirname "$out")"
attempt=1; delay=5
while :; do
  rm -f "$out"
  code=$("$curl_cmd" -fsSL -o "$out" -w '%{http_code}' "$url" 2>"$out.err"); rc=$?
  err=$(tr '\n' ' ' <"$out.err" | cut -c1-200); rm -f "$out.err"
  if [ "$rc" = 0 ]; then
    if echo "$want  $out" | sha256sum -c - >/dev/null 2>&1; then echo "fetch-pinned: $url attempt $attempt/4: ok, sha256 verified"; exit 0; fi
    rm -f "$out"; echo "fetch-pinned: $url: sha256 MISMATCH (want $want), not retried" >&2; exit 1
  fi
  transient=0
  case "$rc" in
    22) case "$code" in 5[0-9][0-9]|408|429) transient=1 ;; esac ;;
    6|7|28|35|52|55|56) transient=1 ;;
  esac
  echo "fetch-pinned: $url attempt $attempt/4: curl exit $rc http=$code ($([ $transient = 1 ] && echo transient || echo permanent)) $err" >&2
  rm -f "$out"
  if [ "$transient" != 1 ]; then echo "fetch-pinned: $url: permanent failure, not retried" >&2; exit 1; fi
  if [ "$attempt" -ge 4 ]; then echo "fetch-pinned: $url: still failing after 4 attempts, giving up" >&2; exit 1; fi
  echo "fetch-pinned: retrying in ${delay}s" >&2
  "$nap" "$delay"; attempt=$((attempt + 1)); delay=$((delay * 2))
done
