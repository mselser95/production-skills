#!/usr/bin/env bash
# crud-checkfast-parity-selftest.sh -- prod-new/scripts/crud-checkfast-parity.sh must pass on the real tree and go RED
# when crud's check-fast drops a target the events template runs, when an exclusion lacks a reason or is stale, and
# pass when a dropped target has a reasoned exclusion row.
# CRUD_PARITY_PRODNEW=<dir> points at a (mutant) copy of prod-new/ for the mutation harness.
# provenance: candidate
# ttl: 2027-01-20
# Usage: bash scripts/tests/crud-checkfast-parity-selftest.sh
# Exit:  0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pn="${CRUD_PARITY_PRODNEW:-$repo/prod-new}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/crud-parity.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
CASES=0; FAILED=0
ok()   { CASES=$((CASES+1)); printf '  ok   %s\n' "$1"; }
fail() { CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %s\n' "$1"; }
mk() { rm -rf "$tmp/p"; mkdir -p "$tmp/p/template" "$tmp/p/template-crud" "$tmp/p/scripts"
  cp "$pn/template/Makefile" "$tmp/p/template/"; cp "$pn/template-crud/Makefile" "$tmp/p/template-crud/"
  cp "$pn/crud-checkfast-exclusions.tsv" "$tmp/p/"; }
run() { bash "$pn/scripts/crud-checkfast-parity.sh" "$tmp/p" 2>&1; }

mk; out=$(run); rc=$?
[ "$rc" = 0 ] && ok "real tree: parity" || fail "real tree not in parity: $out"
for t in actions-pinned-fitness workflow-permissions-fitness verify-attestation-selftest image-pinned-fitness; do
  mk; sed -i.bak "/^\t\$(MAKE) $t\$/d" "$tmp/p/template-crud/Makefile"; out=$(run); rc=$?
  [ "$rc" = 1 ] && grep -q "'$t'" <<<"$out" && ok "dropping $t from crud's check-fast is RED" || fail "dropping $t: rc=$rc $out"
done
mk; sed -i.bak "/^\t\$(MAKE) actions-pinned-fitness\$/d" "$tmp/p/template-crud/Makefile"
printf 'actions-pinned-fitness\tno workflows in this tree\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; out=$(run); rc=$?
[ "$rc" = 0 ] && ok "a dropped target with a reasoned exclusion row passes" || fail "reasoned exclusion rejected: $out"
mk; sed -i.bak "/^\t\$(MAKE) actions-pinned-fitness\$/d" "$tmp/p/template-crud/Makefile"
printf 'actions-pinned-fitness\t\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; out=$(run); rc=$?
[ "$rc" = 1 ] && ok "an exclusion without a reason is RED" || fail "reasonless exclusion: rc=$rc $out"
mk; printf 'no-such-target\tbecause\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; out=$(run); rc=$?
[ "$rc" = 1 ] && ok "a stale exclusion row is RED" || fail "stale exclusion: rc=$rc $out"
mk; printf 'actions-pinned-fitness\tbecause\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; out=$(run); rc=$?
[ "$rc" = 1 ] && ok "an exclusion for a target crud runs is RED" || fail "contradictory exclusion: rc=$rc $out"
mk; : >"$tmp/p/template-crud/Makefile"; out=$(run); rc=$?
[ "$rc" = 1 ] && ok "an unparsable crud Makefile is RED, not vacuously green" || fail "empty crud Makefile: rc=$rc $out"

# MUTATION CASES: one planted change per COPY of the gate (the real script is never edited); the key fixture must go RED
# under the real gate and be ACCEPTED by the mutant. An anchor that is not found exactly once, or a mutant identical to the
# original, FAILS (no MUTATION-RED line is printed for it).
mutant() { # name old new -> $tmp/mut-<name>.sh is the gate with ONE occurrence of old replaced by new, else a FAIL line
  local src="$pn/scripts/crud-checkfast-parity.sh" out="$tmp/mut-$1.sh"
  if ! OLD="$2" NEW="$3" SRC="$src" OUT="$out" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$src" "$out"; then
    fail "mutation $1: anchor not found exactly once (or the mutant is identical to the original)"; return 1
  fi
}
mut_case() { # name old new fixture-fn : the fixture is built by FN into $tmp/p; the real gate must exit 1, the mutant 0
  local rr=0 mg=0
  mutant "$1" "$2" "$3" || return 0
  mk; "$4"; run >/dev/null; [ $? = 1 ] && rr=1
  mk; "$4"; bash "$tmp/mut-$1.sh" "$tmp/p" >/dev/null 2>&1; [ $? = 0 ] && mg=1
  if [ "$rr" = 1 ] && [ "$mg" = 1 ]; then echo "MUTATION-RED: $1"; ok "mutation $1: the real gate refuses the fixture, the mutant accepts it"
  else fail "mutation $1 not RED (real refuses=$rr, mutant accepts=$mg)"; fi
}
fx_drop() { sed -i.bak "/^\t\$(MAKE) actions-pinned-fitness\$/d" "$tmp/p/template-crud/Makefile"; ! cmp -s "$tmp/p/template-crud/Makefile" "$tmp/p/template-crud/Makefile.bak"; }
fx_stale() { printf 'no-such-target\tbecause\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; }
fx_contradict() { printf 'actions-pinned-fitness\tbecause\n' >>"$tmp/p/crud-checkfast-exclusions.tsv"; }
mut_case dropped-target-unseen 'grep -qx -- "$t" <<<"$cr" && continue' 'true && continue' fx_drop
mut_case stale-exclusion-unseen 'grep -qx -- "$t" <<<"$ev" ||' 'true ||' fx_stale
mut_case contradictory-exclusion-unseen '! grep -qx -- "$t" <<<"$cr" ||' 'true ||' fx_contradict

echo "crud-checkfast-parity: $CASES cases, $FAILED failed"
[ "$FAILED" = 0 ]
