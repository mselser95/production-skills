#!/usr/bin/env bash
# gcc-leg.sh: the second compiler. Run INSIDE the GCC image (gates/in-toolchain.sh gcc bash gates/gcc-leg.sh): compiles
# the unit's sources (cmake/sources.txt) with g++, the same warning list plus the GCC-only list (cmake/warnings*.txt) with
# -Werror, links the tests and runs them. The official gcc image ships no CMake, so this leg does not use it: the source
# list and the flag lists are the SAME files CMake reads, so the two legs cannot drift apart.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
out=build/gcc
mkdir -p "$out"
flags() { grep -vE '^(#|$)' "cmake/$1"; }
mapfile -t W < <(flags warnings.txt; flags warnings-gcc.txt)
cxx=(g++ -std=c++23 -O1 -g -pthread -Isrc "-DSVC_SOURCE_DIR=\"$PWD\"" ${W[@]+"${W[@]}"})
want="$(sed -n 's/^GCC_VERSION=//p' image.lock)"
got="$(g++ -dumpfullversion)"
[ "$got" = "$want" ] || { echo "gcc-leg: g++ is $got, image.lock records $want" >&2; exit 1; }
mapfile -t SRC < <(grep -E '^(core|orchestration|shell|test) ' cmake/sources.txt | cut -d' ' -f2)
printf '%s\n' ${SRC[@]+"${SRC[@]}"} | xargs -P 2 -I{} sh -c 'o="$1/$(echo "$2" | tr / _).o"; shift 2; "$@" -c "$0" -o "$o"' {} "$out" {} "${cxx[@]}" 2>&1 | head -n 60
"${cxx[@]}" "$out"/*.o -o "$out/service_tests"
"$out/service_tests" 2>"$out/tests.log" | tee "$out/summary.txt"
grep -Eq '^tests: [1-9][0-9]* run, 0 failed, 0 skipped$' "$out/summary.txt" || { echo "gcc-leg: the summary is not 'N run, 0 failed, 0 skipped'" >&2; cat "$out/tests.log" >&2; exit 1; }
echo "gcc-leg: ok (g++ $got, $(wc -l < "$out/summary.txt") summary line)"
