#!/usr/bin/env bash
# toolchain-check.sh clang|gcc: run INSIDE the image; fails when the compiler (and, for clang, CMake) found there is not
# the version image.lock records, so a digest that was re-pointed or a lock edited by hand cannot pass silently.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
want() { sed -n "s/^$1=//p" image.lock; }
case "${1:-}" in
  clang)
    got="$(clang++ -dumpversion)"; [ "$got" = "$(want CLANG_VERSION)" ] || { echo "toolchain: clang++ is $got, image.lock records $(want CLANG_VERSION)" >&2; exit 1; }
    cm="$(cmake --version | sed -n '1s/^cmake version //p')"; [ "$cm" = "$(want CMAKE_VERSION)" ] || { echo "toolchain: cmake is $cm, image.lock records $(want CMAKE_VERSION)" >&2; exit 1; }
    echo "toolchain: clang $got, cmake $cm, $(clang-tidy --version | sed -n 's/.*version //p' | head -n 1) tidy, $(clang-format --version | sed -n 's/.*version //p') format" ;;
  gcc)
    got="$(g++ -dumpfullversion)"; [ "$got" = "$(want GCC_VERSION)" ] || { echo "toolchain: g++ is $got, image.lock records $(want GCC_VERSION)" >&2; exit 1; }
    echo "toolchain: g++ $got" ;;
  *) echo "usage: toolchain-check.sh clang|gcc" >&2; exit 2 ;;
esac
