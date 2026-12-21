#!/usr/bin/env bash
# guard-adversarial-heldout-selftest.sh -- the second half of guard-adversarial-selftest.sh (split to stay under the 40 s CPU budget):
# benchmarks/guard-metamorphic/check.py over _shared/hooks/tests/recall-heldout.tsv; any BYPASS FAILS, fewer than 4000 rows processed
# FAILS (zero work), and a COPY of the guard with a planted bypass on a slice of the corpus must go RED (the unmutated copy stays GREEN).
# Data only: no corpus line is executed or given to a shell; no bash/dash/zsh sandbox. shell-diff is skipped (needs macOS sandbox-exec).
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd -P)
G="$root/_shared/hooks/destructive-guard.py"; T="$root/_shared/hooks/tests"; CHK="$root/benchmarks/guard-metamorphic/check.py"
S="$(mktemp -d "${TMPDIR:-/tmp}/gadvh.XXXXXX")"; trap 'rm -rf "$S"' EXIT
cd "$S" || exit 2
ok=0 fail=0
pass() { ok=$((ok+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; [[ -s "$S/o" ]] && tail -n 12 "$S/o"; }
python3 -I -B "$CHK" "$G" --corpus "$T/recall-heldout.tsv" >"$S/o" 2>&1; rc=$?
byp=$(sed -nE 's/^BYPASSES: ([0-9]+)$/\1/p' "$S/o"); tried=$(awk '$1=="semi"{print $2}' "$S/o")
echo "metamorphic: recall-heldout.tsv semi-transform rows=${tried:-0} bypasses=${byp:-?}"
if [[ $rc -eq 0 && "$byp" == 0 ]]; then pass; else bad "metamorphic found bypasses (rc=$rc)"; fi
if [[ "${tried:-0}" -ge 4000 ]]; then pass; else bad "metamorphic processed ${tried:-0} rows, need 4000 (zero work)"; fi
cp "$G" good.py
cp "$G" mm.py
printf '\n_orig_decide = decide\n\n\ndef decide(command, cwd=None):\n    if command.rstrip().endswith("# note"):\n        return None\n    return _orig_decide(command, cwd)\n' >>mm.py
awk -F'\t' '$1=="ask"' "$T/recall-heldout.tsv" | head -n 60 >slice.tsv
[[ $(wc -l <slice.tsv) -ge 60 ]] || { echo "FAIL could not slice the corpus"; exit 1; }
if python3 -I -B "$CHK" good.py --corpus slice.tsv >"$S/o" 2>&1; then pass; else bad "the unmutated copy is not green on the slice"; fi
python3 -I -B "$CHK" mm.py --corpus slice.tsv >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]] && grep -q '^BYPASS comment ' "$S/o"; then pass; else bad "MUTATION: the planted comment bypass stayed GREEN (rc=$rc)"; fi
echo "guard-adversarial-heldout selftest: $ok ok, $fail fail"; [[ $fail -eq 0 ]]
