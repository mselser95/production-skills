#!/usr/bin/env bash
# Every test file lives in exactly one lane directory (tests/unit, tests/contract, tests/architecture),
# so the lane targets in unit.mk together run every test, and `make test` runs the same set. A test file
# anywhere else would run under `vitest run` but under no lane; an empty tree would pass vacuously.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$unit"
all="$(find tests -name '*.test.ts' | sort)"
laned="$(find tests/unit tests/contract tests/architecture -name '*.test.ts' | sort)"
[ -n "$laned" ] || { echo "lanes-cover: no test in any lane" >&2; exit 1; }
if [ "$all" != "$laned" ]; then
  echo "lanes-cover: test files outside the lanes:" >&2
  comm -23 <(echo "$all") <(echo "$laned") >&2
  exit 1
fi
for lane in unit contract architecture; do
  lane_files=$(find "tests/$lane" -name '*.test.ts') && grep -q . <<<"$lane_files" || { echo "lanes-cover: lane $lane is empty" >&2; exit 1; }
done
echo "lanes-cover: ok ($(echo "$all" | wc -l | tr -d ' ') test files in 3 lanes)"
