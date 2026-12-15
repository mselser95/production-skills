#!/usr/bin/env bash
# own-workflow-pins-selftest.sh -- this repo's OWN workflows are held to the pin rule and the checkout rule, and the
# Makefile `actionlint` target (pre-push + CI gate ci-workflows-valid) runs both: unpinned uses RED, SHA-pinned GREEN,
# real tree GREEN, checkout without persist-credentials: false WARNs (strict RED), and removing the wiring is RED.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); repo="$here/../.."
pin="$repo/prod-new/template/scripts/actions-pinned-fitness.sh"; per="$repo/scripts/checkout-persist-credentials-check.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/ownpins.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want(0|1) cmd...
  local n=$1 w=$2; shift 2
  "$@" >"$S/o" 2>&1; rc=$?
  if { [[ $w == 0 && $rc -eq 0 ]] || [[ $w == 1 && $rc -ne 0 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $n (rc=$rc)"; cat "$S/o"; fi
}
sha=11d5960a326750d5838078e36cf38b85af677262
wf() { rm -rf "$S/w"; mkdir -p "$S/w"; printf 'on: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s\n%s' "$1" "$2" >"$S/w/x.yaml"; }
wf v4 ''; t tag-pin-red 1 bash "$pin" "$S/w"
wf "$sha" ''; t sha-pin-green 0 bash "$pin" "$S/w"
t real-pins-green 0 bash "$pin" "$repo/.github/workflows"
t real-persist-warn-lane 0 bash "$per" "$repo/.github/workflows"
wf "$sha" ''; t bare-checkout-warns 0 bash "$per" "$S/w"
wf "$sha" ''; t bare-checkout-strict-red 1 bash "$per" --strict "$S/w"
wf "$sha" '        with:
          persist-credentials: false
'; t persist-false-strict-green 0 bash "$per" --strict "$S/w"
wf "$sha" '        # persist-credentials-ok: later step pushes with the token
'; t justified-strict-green 0 bash "$per" --strict "$S/w"
wf "$sha" '        with:
          fetch-depth: 0
      - run: echo x
        env:
          persist-credentials: false
'; t other-step-does-not-count-red 1 bash "$per" --strict "$S/w"
rm -rf "$S/w"; mkdir "$S/w"; printf 'on: push\n' >"$S/w/x.yaml"; t no-checkout-red 1 bash "$per" "$S/w"
# wiring: the Makefile actionlint target runs both over .github/workflows
mk() { awk '/^actionlint:/{f=1;next} f&&/^[^\t]/{f=0} f' "$repo/Makefile"; }
mk >"$S/target"
t wiring-pin 0 grep -q 'actions-pinned-fitness.sh .github/workflows' "$S/target"
t wiring-persist 0 grep -q 'checkout-persist-credentials-check.sh .github/workflows' "$S/target"
echo "own-workflow-pins-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
