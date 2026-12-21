#!/usr/bin/env bash
# registry-dedupe-selftest.sh -- scripts/registry-dedupe.py:
#   a duplicated selftest row keeps the HIGHER count (md table and tsv); unique rows are kept untouched; an ambiguous
#   duplicate (same key, different non-count cell) exits 1 and rewrites nothing; --check reports without writing;
#   A copy of the script that keeps the MIN count (the mutation) must fail the keep-the-max case: the RED case.
# Ends with "N ok".
# provenance: candidate; ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../registry-dedupe.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/registry-dedupe.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
expect() { [[ "$3" == "$2" ]] && pass || fail "$1: got rc=$3 want $2"; }

md() { printf '# t\n\n| selftest | cases |\n|---|---|\n| `a-selftest.sh` | 5 |\n| `b-selftest.sh` | 7 |\n| `a-selftest.sh` | 9 |\n| `c-selftest.sh` | 1 |\n| `b-selftest.sh` | 7 |\n' > "$1"; }
mutated="$tmp/min.py"
sed 's/(count or 0) > (kcount or 0)/(count or 0) < (kcount or 0)/' "$script" > "$mutated"
cmp -s "$script" "$mutated" && fail "mutation did not apply"

md "$tmp/r.md"; out=$(python3 -I -B "$script" "$tmp/r.md" 2>&1); rc=$?
expect "markdown dedupe rc 0" 0 "$rc"
[[ "$(grep -c 'a-selftest' "$tmp/r.md")" == 1 && "$(grep -c '| 9 |' "$tmp/r.md")" == 1 && "$(grep -c '| 5 |' "$tmp/r.md")" == 0 ]] && pass || fail "keeps the max (9, not 5)"
[[ "$(grep -c 'b-selftest' "$tmp/r.md")" == 1 ]] && pass || fail "an identical duplicate collapses to one"
[[ "$out" == *"removed"*"a-selftest.sh"*"5"* ]] && pass || fail "prints what it removed: $out"
grep -q 'c-selftest.sh` | 1 |' "$tmp/r.md" && grep -q '^# t$' "$tmp/r.md" && grep -q '^|---|---|$' "$tmp/r.md" && pass || fail "unique rows and header kept"
[[ "$(grep -n 'a-selftest' "$tmp/r.md" | cut -d: -f1)" == 5 ]] && pass || fail "kept row stays at the first position"

md "$tmp/m.md"; python3 -I -B "$mutated" "$tmp/m.md" >/dev/null 2>&1
grep -q '| 9 |' "$tmp/m.md" && echo "RED-CASE-MISSED" && fail "a keep-the-min mutation was not caught" || pass

printf '# w\nx.sh\t10\ny.sh\t3\nx.sh\t12\n' > "$tmp/w.tsv"; python3 -I -B "$script" "$tmp/w.tsv" >/dev/null 2>&1
[[ "$(cat "$tmp/w.tsv")" == $'# w\nx.sh\t12\ny.sh\t3' ]] && pass || fail "tsv keeps the max, unique row kept"

printf '# i\nx.sh\tpathA\nx.sh\tpathB\ny.sh\tp\n' > "$tmp/i.tsv"; cp "$tmp/i.tsv" "$tmp/i0.tsv"
out=$(python3 -I -B "$script" "$tmp/i.tsv" 2>&1); rc=$?
expect "ambiguous duplicate exits non-zero" 1 "$rc"
[[ "$out" == *AMBIGUOUS* ]] && cmp -s "$tmp/i.tsv" "$tmp/i0.tsv" && pass || fail "ambiguous: named and file untouched"
printf '| `a.sh` | 5 | x |\n| `a.sh` | 6 | y |\n' > "$tmp/a.md"; python3 -I -B "$script" "$tmp/a.md" >/dev/null 2>&1; expect "differing non-count cell is ambiguous" 1 "$?"

md "$tmp/c.md"; cp "$tmp/c.md" "$tmp/c0.md"; python3 -I -B "$script" --check "$tmp/c.md" >/dev/null 2>&1; rc=$?
expect "--check exits 1 on a duplicate" 1 "$rc"; cmp -s "$tmp/c.md" "$tmp/c0.md" && pass || fail "--check wrote"
printf '| `a.sh` | 5 |\n' > "$tmp/u.md"; python3 -I -B "$script" --check "$tmp/u.md" >/dev/null 2>&1; expect "--check clean file rc 0" 0 "$?"
python3 -I -B "$script" "$tmp/none" >/dev/null 2>&1; expect "missing file rc 2" 2 "$?"

[[ $bad == 0 ]] && printf '%d ok\n' "$ok" || { printf '%d ok, %d FAIL\n' "$ok" "$bad"; exit 1; }
