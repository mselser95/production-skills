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
  [ "$rc" = 1 ] && echo "$out" | grep -q "'$t'" && ok "dropping $t from crud's check-fast is RED" || fail "dropping $t: rc=$rc $out"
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

echo "crud-checkfast-parity: $CASES cases, $FAILED failed"
[ "$FAILED" = 0 ]
