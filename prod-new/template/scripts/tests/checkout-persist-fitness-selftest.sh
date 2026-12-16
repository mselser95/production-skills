#!/usr/bin/env bash
# checkout-persist-fitness-selftest.sh -- prove scripts/checkout-persist-fitness.sh can FAIL:
# drives the real script against crafted workflows, both directions.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/checkout-persist-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha=0123456789abcdef0123456789abcdef01234567
fails=0
# run <name> <expect:0|1> <step-tail>
run() {
  rm -rf "$tmp/w"; mkdir -p "$tmp/w"
  printf 'on: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s\n%s' "$sha" "$3" >"$tmp/w/x.yaml"
  bash "$gate" --strict "$tmp/w" >/dev/null 2>&1; rc=$?
  if [[ $rc -ne $2 ]]; then printf 'FAIL %s: want rc=%s got %s\n' "$1" "$2" "$rc" >&2; fails=$((fails+1)); fi
}
run bare-red 1 ''
run persist-false-green 0 $'        with:\n          persist-credentials: false\n'
run justified-green 0 $'        # persist-credentials-ok: a later step pushes with the token\n'
run other-step-red 1 $'      - run: echo x\n        env:\n          persist-credentials: false\n'
rm -rf "$tmp/w"; mkdir -p "$tmp/w"; printf 'on: push\n' >"$tmp/w/x.yaml"
bash "$gate" --strict "$tmp/w" >/dev/null 2>&1 && { echo "FAIL no-checkout must be red" >&2; fails=$((fails+1)); }
[[ "$fails" -eq 0 ]] || { printf 'checkout-persist-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "checkout-persist-fitness-selftest: all cases behaved"
