#!/usr/bin/env bash
# audit.sh: the dependency audit, `cargo deny check` (advisories, licenses, bans, sources: deny.toml) over the LOCKED tree, in the gate image.
# It needs the NETWORK (the RustSec advisory database is fetched at audit time) and fails closed: a finding, a failed fetch (offline), a crash
# or a missing verdict line is a non-zero exit, and "could not look" is never printed as clean. Nothing but the verdict line makes it pass.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -f "$unit/deny.toml" ] || { echo "audit: deny.toml is missing" >&2; exit 1; }
out="$(RUST_NETWORK=bridge "$unit/gates/in-rust.sh" cargo deny --locked check 2>&1)" || {
  printf '%s\n' "$out" | tail -n 30
  echo "audit: cargo deny failed: a finding, or the advisory database could not be fetched (no network is never a clean audit)" >&2; exit 1
}
printf '%s\n' "$out" | tail -n 5
if [ "$(printf '%s\n' "$out" | grep -c '^advisories ok, bans ok, licenses ok, sources ok$')" != 1 ]; then
  echo "audit: cargo deny did not report a clean verdict for all four checks" >&2; exit 1
fi
echo "audit: ok"
