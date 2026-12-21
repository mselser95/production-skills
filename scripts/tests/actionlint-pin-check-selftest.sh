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
# MUTATION CASES: one planted change per COPY of the gate; the key fixture must go RED (the real gate refuses it, the mutant accepts it).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
mutant() { # name old new fixture-fn : the fixture builds a tree under $S/r; want real rc!=0 AND the mutated copy rc==0
  local m="$S/mut-$1.sh" real=0 mut=0
  if ! OLD="$2" NEW="$3" SRC="$chk" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$chk" "$m"; then
    echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; fail=$((fail+1)); return 0
  fi
  "$4"; bash "$chk" "$S/r" >/dev/null 2>&1 || real=1
  bash "$m" "$S/r" >/dev/null 2>&1 && mut=1
  if [[ $real -eq 1 && $mut -eq 1 ]]; then ok=$((ok+1)); echo "MUTATION-RED: $1"; else fail=$((fail+1)); echo "FAIL [mutation $1 not RED] (real refuses=$real, mutant accepts=$mut)"; fi
}
fx_pin_differs() { mk; sed -i.b 's/@v1.7.12/@v1.7.7/' "$S/r/.github/workflows/pr.yaml"; }
fx_no_pins() { mk; printf 'name: x\n' >"$S/r/.github/workflows/pr.yaml"; printf 'name: x\n' >"$S/r/prod-new/template/.github/workflows/pr.yaml"; }
fx_cachekey_differs() { mk; sed -i.b 's/actionlint-1.7.12/actionlint-1.7.7/' "$S/r/.github/workflows/pr.yaml"; }
# 1. the version comparison dropped -> a drifted install pin would pass
mutant pin-compare-dropped 'if [[ "$v" != "$pin" ]]; then' 'if false; then' fx_pin_differs
# 2. the check-of-nothing refusal dropped -> a tree with no pin at all would pass
mutant nothing-checked-passes '[[ $n -gt 0 ]] ||' 'true ||' fx_no_pins
# 3. the cache-key token no longer scanned (only the `@v` install form) -> a drifted cache key would pass
mutant cachekey-not-scanned "'actionlint(@v|-)[0-9]" "'actionlint(@v)[0-9]" fx_cachekey_differs

echo "actionlint-pin-check-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
