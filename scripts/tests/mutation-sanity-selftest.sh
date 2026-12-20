#!/usr/bin/env bash
# mutation-sanity-selftest.sh -- scripts/mutation-sanity.sh reports exactly the NO-OP mutations of a selftest. Cases: a fixture selftest
# with one real sed mutation and one no-op reports ONLY the no-op (file:line, exit 1); a fixture with only real mutations exits 0; an
# invalid sed expression is reported; a dynamic expression is counted as unchecked, never as clean. Mutation of the tool: "every edit
# changed something" (the no-op comparison forced false) must go RED.
# Why: validators found vacuous in-selftest mutations repeatedly (notes/cycles/2026-12-20-vacuous-mutants.md).
# provenance: derived; invariant: a mutation that changes no byte of its target proves nothing (notes/cycles/2026-12-20-vacuous-mutants.md); ttl: 2027-03-20
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
# shellcheck disable=SC2016  # fixture text written with printf, no expansion wanted
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tool="${MUTATION_SANITY:-$root/scripts/mutation-sanity.sh}"
[[ -f "$tool" ]] || { echo "FAIL: missing $tool" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/mutation-sanity-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
bad=0; n=0
check() { n=$((n + 1)); if [[ "$2" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected '$2' got '$3')"; bad=$((bad + 1)); fi; }
mkdir -p "$T/r/scripts/tests"
printf 'echo one\nif [ "$a" = b ]; then echo two; fi\n' > "$T/r/scripts/subject.sh"
cat > "$T/r/scripts/tests/fix-selftest.sh" <<'FX'
subject="$root/scripts/subject.sh"
mut() { sed "$1" "$subject" > "$T/m.sh"; }
mut 's/echo one/echo ONE/'
mut 's/echo nothing-here/echo X/'
mut "s/$dyn/x/"
FX
out="$(bash "$tool" --root "$T/r" --files scripts/tests/fix-selftest.sh 2>&1)"; rc=$?
check "fixture: exit 1" 1 "$rc"
check "fixture: the no-op is reported at its line" 1 "$(grep -c 'no-op mutation: scripts/tests/fix-selftest.sh:4 ' <<<"$out")"
check "fixture: the real mutation is not reported" 0 "$(grep -c 'fix-selftest.sh:3 ' <<<"$out")"
check "fixture: exactly one finding" 1 "$(grep -c '^no-op mutation' <<<"$out")"
check "fixture: 2 checked, 1 unchecked (dynamic)" 1 "$(grep -c ' 2 checked, 1 no-op/invalid, 1 unchecked' <<<"$out")"
printf 'mut() { sed "$1" "$subject" > "$T/m.sh"; }\nsubject="$root/scripts/subject.sh"\nmut '"'"'s/echo one/echo 1/'"'"'\n' > "$T/r/scripts/tests/clean-selftest.sh"
bash "$tool" --root "$T/r" --files scripts/tests/clean-selftest.sh >/dev/null 2>&1; check "all-real fixture: exit 0" 0 "$?"
printf 'mut() { sed "$1" "$subject" > "$T/m.sh"; }\nsubject="$root/scripts/subject.sh"\nmut '"'"'s/\\(/x/'"'"'\n' > "$T/r/scripts/tests/bad-selftest.sh"
out="$(bash "$tool" --root "$T/r" --files scripts/tests/bad-selftest.sh 2>&1)"; rc=$?
check "invalid sed expression: reported, exit 1" "1 1" "$(grep -c '^invalid sed expression' <<<"$out") $rc"
# mutation of the tool: the comparison forced to "changed" must make the fixture case RED
sed 's/elif r.stdout == old:/elif False:/' "$tool" > "$T/mut-tool.sh"
if cmp -s "$tool" "$T/mut-tool.sh"; then check "mutation applied" yes no; else
  bash "$T/mut-tool.sh" --root "$T/r" --files scripts/tests/fix-selftest.sh >/dev/null 2>&1; mrc=$?
  check "MUTATION always-changed: the no-op fixture no longer exits 1 (case RED)" 1 "$([[ $mrc -eq 1 ]] && echo 0 || echo 1)"
fi
echo "mutation-sanity-selftest: $n cases, $bad failed"; [[ $bad -eq 0 ]]
