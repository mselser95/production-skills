#!/usr/bin/env bash
# canary.sh: prove the test run CAN fail. Runs INSIDE the pinned SDK image (through gates/in-dotnet.sh). It copies the
# unit to a private directory, applies ONE pinned behaviour-changing edit to the core (asserted applied, exactly once),
# runs the whole suite there and requires an honest failure. A suite that stays green on a broken core cannot fail: it
# asserts nothing or forges its verdict, and this lane is RED with that sentence. Defence in depth, not the main rule:
# a test that can read the core can detect the canary (see README, threat model).
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$unit/.cache/canary"
rm -rf "$work"; mkdir -p "$work"
tar -C "$unit" --exclude=./.cache --exclude=./.git --exclude='*/bin' --exclude='*/obj' --exclude=./StrykerOutput -cf - . | tar -C "$work" -xf -
f="$work/src/Svc.Core/LedgerRules.cs"
from='next = state.Balance + ev.Amount;'
to='next = state.Balance + ev.Amount + 1;'
[ "$(grep -cF -- "$from" "$f")" = 1 ] || { echo "canary: RED the pinned edit does not apply (the core changed: update gates/canary.sh in the module)" >&2; exit 1; }
sed -i "s/$from/$to/" "$f"
[ "$(grep -cF -- "$to" "$f")" = 1 ] || { echo "canary: RED the pinned edit was not written" >&2; exit 1; }
cd "$work"
set +e
out="$(dotnet test Svc.slnx -c Release 2>&1)"; rc=$?
set -e
rm -rf "$work"
if [ "$rc" = 0 ]; then echo "canary: RED the test run cannot fail: the suite stayed green with a broken core" >&2; exit 1; fi
if ! printf '%s\n' "$out" | grep -Eq '^(Failed!|Failed: )|Failed!  - Failed:'; then
  printf '%s\n' "$out" | tail -n 15 >&2; echo "canary: RED the broken copy failed, but not as a test failure (restore or build error?)" >&2; exit 1
fi
echo "canary: ok (the suite fails on a broken core)"
