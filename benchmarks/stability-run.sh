#!/usr/bin/env bash
# stability-run.sh -- run each selftest N times in sequence and classify it: FLAKY (rc varies across runs), NONDETERMINISTIC
# (rc constant, output hash varies), STABLE (neither). A flake is a finding: nothing is ever retried or re-run to "confirm".
# Usage: benchmarks/stability-run.sh [-n N] [--tsv FILE] <selftest-path>...      (N default 5, refused below 2; no paths refused)
# Output: one report line per selftest on stdout; --tsv FILE gets a header and one row per selftest:
#   selftest<TAB>runs<TAB>verdict<TAB>rcs (comma list)<TAB>distinct_hashes<TAB>hashes (comma list, sha256 of the normalised output)
# Normalisation strips timings (12ms, 3.4s, 0m0.123s, "in 5 seconds", "took 2 s", epoch-like HH:MM:SS) and masks mktemp-style random
# suffixes (see mask_tmp: temp-anchored, never digits-only counts or words) before hashing.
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
strip_timings() {
  sed -E \
    -e 's/[0-9]+m[0-9]+([.,][0-9]+)?s/<T>/g' \
    -e 's/[0-9]+([.,][0-9]+)?[[:space:]]*(ms|msec|milliseconds?|seconds?|secs?|s)([^A-Za-z0-9_]|$)/<T>\3/g' \
    -e 's/[0-9]{2}:[0-9]{2}:[0-9]{2}([.,][0-9]+)?/<T>/g'
}
# mask_tmp: the random part of a mktemp name, and nothing else. Three rules, each anchored to a temp location:
#  1. macOS /var/folders/<hash>/<hash>/ (also under /private): both hash components -> <R>
#  2. a path component after a /tmp/ or /T/ directory ending in [.-] + 6..12 of [A-Za-z0-9] (the template XXXXXX..XXXXXXXXXXXX)
#  3. the name tmp.<6..12 alnum>
# The suffix must look random: all-digits (a count), all-lowercase or Capitalised or ALLCAPS (a word) are left alone, so a real
# counter or a word in a similar-looking path still makes the output differ. Everything outside those anchors is untouched.
# shellcheck disable=SC2016  # perl source, not shell: $ is perl's
MASK='
my $s = qr/(?![0-9]+(?![A-Za-z0-9]))(?![a-z]+(?![A-Za-z0-9]))(?![A-Z][a-z]+(?![A-Za-z0-9]))(?![A-Z]+(?![A-Za-z0-9]))[A-Za-z0-9]{6,12}(?![A-Za-z0-9])/;
s{(/var/folders/)[^/\s]+/[^/\s]+/}{$1<R>/<R>/}g;
1 while s{((?:^|[^A-Za-z0-9_])tmp\.)$s}{$1<R>};
1 while s{(/(?:tmp|T)/(?:[^/\s]*/)*[^/\s]*[.-])$s}{$1<R>};
'
mask_tmp() { perl -pe "$MASK"; }
# mask FIRST: a random suffix that ends in digits + s ("..Ab3dE45s") is a timing to strip_timings, which would eat part of it and leave the rest unmasked
norm() { mask_tmp | strip_timings; }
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
