#!/usr/bin/env bash
# stability-run.sh -- run each selftest N times in sequence and classify it: FLAKY (rc varies across runs), NONDETERMINISTIC
# (rc constant, output hash varies), STABLE (neither). A flake is a finding: nothing is ever retried or re-run to "confirm".
# Usage: benchmarks/stability-run.sh [-n N] [--tsv FILE] <selftest-path>...      (N default 5, refused below 2; no paths refused)
# Output: one report line per selftest on stdout; --tsv FILE gets a header and one row per selftest:
#   selftest<TAB>runs<TAB>verdict<TAB>rcs (comma list)<TAB>distinct_hashes<TAB>hashes (comma list, sha256 of the normalised output)
# Normalisation strips timings (12ms, 3.4s, 0m0.123s, "in 5 seconds", "took 2 s", epoch-like HH:MM:SS) before hashing.
# Exit: 0 no FLAKY - 1 at least one FLAKY - 2 usage or a selftest that cannot be run (missing file).
# provenance: candidate; ttl: 2027-03-21; pinning: false
set -uo pipefail
n=5 tsv=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n) [[ $# -ge 2 ]] || { echo "stability-run: -n needs a value" >&2; exit 2; }; n="$2"; shift 2 ;;
    --tsv) [[ $# -ge 2 ]] || { echo "stability-run: --tsv needs a file" >&2; exit 2; }; tsv="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "stability-run: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[[ "$n" =~ ^[0-9]+$ ]] || { echo "stability-run: N must be a positive integer, got '$n'" >&2; exit 2; }
(( n >= 2 )) || { echo "stability-run: N must be at least 2 (one run cannot show variation), got $n" >&2; exit 2; }
(( $# >= 1 )) || { echo "stability-run: no selftest given; a stability report over zero runs attests nothing" >&2; exit 2; }
for p in "$@"; do [[ -f "$p" ]] || { echo "stability-run: no such selftest: $p" >&2; exit 2; }; done
if command -v sha256sum >/dev/null; then sha() { sha256sum | cut -c1-64; }; else sha() { shasum -a 256 | cut -c1-64; }; fi
T="$(mktemp -d "${TMPDIR:-/tmp}/stability-run.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
norm() { # strip timings, then hash
  sed -E \
    -e 's/[0-9]+m[0-9]+([.,][0-9]+)?s/<T>/g' \
    -e 's/[0-9]+([.,][0-9]+)?[[:space:]]*(ms|msec|milliseconds?|seconds?|secs?|s)([^A-Za-z0-9_]|$)/<T>\3/g' \
    -e 's/[0-9]{2}:[0-9]{2}:[0-9]{2}([.,][0-9]+)?/<T>/g'
}
runs=0 flaky=0
[[ -n "$tsv" ]] && printf 'selftest\truns\tverdict\trcs\tdistinct_hashes\thashes\n' > "$tsv"
for p in "$@"; do
  rcs=() hs=()
  for ((i = 1; i <= n; i++)); do
    bash "$p" > "$T/out" 2>&1 < /dev/null; rc=$?
    rcs+=("$rc"); hs+=("$(norm < "$T/out" | sha)"); runs=$((runs + 1))
  done
  nrc=$(printf '%s\n' "${rcs[@]}" | sort -u | wc -l | tr -d ' ')
  nh=$(printf '%s\n' "${hs[@]}" | sort -u | wc -l | tr -d ' ')
  if (( nrc > 1 )); then v=FLAKY; flaky=$((flaky + 1))
  elif (( nh > 1 )); then v=NONDETERMINISTIC
  else v=STABLE; fi
  rcl=$(IFS=,; echo "${rcs[*]}"); hl=$(IFS=,; echo "${hs[*]}")
  printf '%-15s %s  runs=%d rcs=%s distinct_hashes=%s\n' "$v" "$p" "$n" "$rcl" "$nh"
  [[ -n "$tsv" ]] && printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$p" "$n" "$v" "$rcl" "$nh" "$hl" >> "$tsv"
done
(( runs > 0 )) || { echo "stability-run: zero runs executed" >&2; exit 2; }
(( flaky == 0 ))
