#!/usr/bin/env bash
# actionlint-pin-check-selftest.sh -- scripts/actionlint-pin-check.sh is GREEN when every pin equals the template's PIN, RED when
# an install pin, a cache-key pin, or the template workflow differs, and RED on a tree with no pin at all.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../actionlint-pin-check.sh"; repo="$here/../.."
S="$(mktemp -d "${TMPDIR:-/tmp}/alpin.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc root
  bash "$chk" "$3" >"$S/o" 2>&1; rc=$?
  if { [[ $2 == 0 && $rc -eq 0 ]] || [[ $2 == 1 && $rc -ne 0 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $1 (rc=$rc)"; cat "$S/o"; fi
}
mk() { rm -rf "$S/r"; mkdir -p "$S/r/.github/workflows" "$S/r/prod-new/template/scripts" "$S/r/prod-new/template/.github/workflows"
  echo 'PIN=1.7.12' >"$S/r/prod-new/template/scripts/actionlint-fitness.sh"
  printf 'x: go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.12\nk: a-actionlint-1.7.12\n' >"$S/r/.github/workflows/pr.yaml"
  printf 'x: go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.12\n' >"$S/r/prod-new/template/.github/workflows/pr.yaml"; }
mk; t equal-green 0 "$S/r"
mk; sed -i.b 's/@v1.7.12/@v1.7.7/' "$S/r/.github/workflows/pr.yaml"; t install-differs-red 1 "$S/r"
mk; sed -i.b 's/actionlint-1.7.12/actionlint-1.7.7/' "$S/r/.github/workflows/pr.yaml"; t cachekey-differs-red 1 "$S/r"
mk; sed -i.b 's/@v1.7.12/@v1.7.13/' "$S/r/prod-new/template/.github/workflows/pr.yaml"; t template-wf-differs-red 1 "$S/r"
mk; sed -i.b 's/1.7.12/1.7.13/' "$S/r/prod-new/template/scripts/actionlint-fitness.sh"; t source-moved-red 1 "$S/r"
mk; printf 'name: x\n' >"$S/r/.github/workflows/pr.yaml"; printf 'name: x\n' >"$S/r/prod-new/template/.github/workflows/pr.yaml"; t no-pins-red 1 "$S/r"
t real-tree-green 0 "$repo"
echo "actionlint-pin-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
