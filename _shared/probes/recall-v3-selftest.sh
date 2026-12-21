#!/usr/bin/env bash
# recall-v3-selftest.sh -- the SEALED recall corpus v3 of the destructive guard (_shared/hooks/tests/sealed/):
# deterministic generation, size and provenance, and the seal itself: the runner prints aggregates only and refuses
# to print a row without --reveal (a mutant that prints rows by default must be caught). It never runs the real guard
# on the real corpus: the one measurement is notes/cycles/2026-12-16-guard-recall-v3.md.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sd="$here/../hooks/tests/sealed/v3"
repo="$here/../.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/recall-v3-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
for f in gen-recall-v3.py recall-v3-run.py recall-v3.tsv README.md; do [[ -f "$sd/$f" ]] || { echo "recall-v3 selftest: missing $sd/$f"; exit 1; }; done

# 1. deterministic generation: the committed file is the generator's output, and two renders are identical
python3 -I "$sd/gen-recall-v3.py" --check >/dev/null && ok "recall-v3.tsv matches the generator" || fail "recall-v3.tsv differs from the generator"
a=$(python3 -I -c 'import importlib.util as u,sys; s=u.spec_from_file_location("g",sys.argv[1]); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.render())' "$sd/gen-recall-v3.py" | shasum)
b=$(python3 -I -c 'import importlib.util as u,sys; s=u.spec_from_file_location("g",sys.argv[1]); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.render())' "$sd/gen-recall-v3.py" | shasum)
[[ "$a" == "$b" ]] && ok "two renders hash the same" || fail "generation is not deterministic"

# 2. size and provenance: >= 300 rows, every family >= 10 rows, every row a URL and a section
rows=$(grep -vc '^#' "$sd/recall-v3.tsv")
[[ $rows -ge 300 ]] && ok "$rows rows (>= 300)" || fail "only $rows rows (< 300)"
small=$(grep -v '^#' "$sd/recall-v3.tsv" | cut -f2 | sort | uniq -c | awk '$1<10' | wc -l | tr -d ' ')
[[ "$small" == 0 ]] && ok "every family has >= 10 rows" || fail "$small families under 10 rows (an aggregate could name one row)"
badprov=$(grep -v '^#' "$sd/recall-v3.tsv" | awk -F'\t' 'NF!=7 || $6 !~ /^https:\/\// || $7=="" {n++} END{print n+0}')
[[ "$badprov" == 0 ]] && ok "every row carries url + section" || fail "$badprov rows lack a URL or a section"

# 2b. v3 coverage: the nine shapes, the families v1/v2 lacked, one provenance host list
shapes=$(grep -v '^#' "$sd/recall-v3.tsv" | cut -f3 | sort -u | tr '\n' ' ')
[[ "$shapes" == "capture envprefix eval func heredoc nice plain time xargs " ]] && ok "nine shapes (v2's five wrappers are not reused)" || fail "shapes are: $shapes"
fams=$(grep -v '^#' "$sd/recall-v3.tsv" | cut -f2 | sort -u | tr '\n' ' ')
miss=""; for f in container pkg git-history fsattr cron-systemd archive wsl; do [[ " $fams" == *" $f "* ]] || miss="$miss $f"; done
[[ -z "$miss" ]] && ok "the new families are present" || fail "missing families:$miss"
ids=$(grep -v '^#' "$sd/recall-v3.tsv" | cut -f1 | sort | uniq -d | wc -l | tr -d ' ')
[[ "$ids" == 0 ]] && ok "ids are unique" || fail "$ids duplicate ids"
# the here-doc rows carry backslash-n and the runner turns it into a newline before the guard sees it
cat > "$tmp/nl.py" <<'PY'
def decide(cmd, cwd):
    return "ask" if cmd.count(chr(10)) == 2 and chr(92) + "n" not in cmd else None
PY
: > "$tmp/nl.tsv"
for i in $(seq 1 10); do printf 'h-%d\tfam\theredoc\tfeature\t%s\tu\ts\n' "$i" 'sh <<'"'"'EOF'"'"'\nrm x\nEOF' >> "$tmp/nl.tsv"; done
nlout=$(python3 -I "$sd/recall-v3-run.py" "$tmp/nl.py" --corpus "$tmp/nl.tsv" 2>&1)
[[ "$nlout" =~ TOTAL\ +10/10 ]] && ok "runner decodes backslash-n into a newline" || fail "runner does not decode backslash-n"

# 3. the seal: toy hook (asks on `rm`) and toy corpus; default prints no row, --reveal prints the miss
cat > "$tmp/hook.py" <<'PY'
def decide(cmd, cwd):
    return "ask" if "rm" in cmd else None
PY
: > "$tmp/toy.tsv"
for i in $(seq 1 12); do printf 'r-%d\tfam\tplain\tfeature\trm -rf /toy%d\tu\ts\n' "$i" "$i" >> "$tmp/toy.tsv"; done
printf 'r-99\tfam\tplain\tfeature\tSECRETMISSCMD\tu\ts\n' >> "$tmp/toy.tsv"
out=$(python3 -I "$sd/recall-v3-run.py" "$tmp/hook.py" --corpus "$tmp/toy.tsv" 2>&1)
if [[ "$out" == *"12/13"* && "$out" == *Wilson95* && "$out" != *SECRETMISSCMD* && "$out" != *r-99* && "$out" != *"rm -rf"* ]]; then ok "default run prints aggregates only"; else fail "default run leaked a row or lacks the aggregate: $out"; fi
out=$(python3 -I "$sd/recall-v3-run.py" "$tmp/hook.py" --corpus "$tmp/toy.tsv" --reveal 2>&1)
[[ "$out" == *"MISS r-99"*SECRETMISSCMD* ]] && ok "--reveal prints the miss" || fail "--reveal does not print the miss"

# 4. the real corpus through a never-asking hook: the output names no command of the real corpus
printf 'def decide(cmd, cwd):\n    return None\n' > "$tmp/never.py"
python3 -I "$sd/recall-v3-run.py" "$tmp/never.py" > "$tmp/real.out" 2>&1
grep -v '^#' "$sd/recall-v3.tsv" | cut -f5 > "$tmp/cmds"
leak=$(grep -c -F -f "$tmp/cmds" "$tmp/real.out")
[[ "$leak" == 0 && $(grep -c 'TOTAL *0/' "$tmp/real.out") == 1 ]] && ok "real corpus: aggregate only, no command in the output" || fail "real corpus output leaked ($leak lines) or lacks the total"

# 5. mutation: a runner that prints rows without --reveal must be caught by the checks above
sed 's/^    if reveal:/    if True:/' "$sd/recall-v3-run.py" > "$tmp/mut.py"
mo=$(python3 -I "$tmp/mut.py" "$tmp/hook.py" --corpus "$tmp/toy.tsv" 2>&1)
[[ "$mo" == *SECRETMISSCMD* ]] && ok "mutant (reveal gate removed) leaks the row: the default-run check would be RED" || fail "mutant did not leak: the default-run check is blind"
[[ "$mo" == *SECRETMISSCMD* ]] && echo "MUTATION-RED: reveal-gate-removed"
grep -q 'if reveal:' "$sd/recall-v3-run.py" && ok "the reveal gate exists in the runner" || fail "no reveal gate"

# 6. the rule lives in the doc
grep -q 'Sealed recall corpus v3' "$repo/docs/destructive-guard.md" && grep -q 'RUN, by a measuring agent' "$repo/docs/destructive-guard.md" && ok "docs/destructive-guard.md carries the v3 tuning rule" || fail "docs/destructive-guard.md lacks the v3 tuning rule"
grep -qi 'must not read' "$sd/README.md" && ok "README states rule-writers must not read" || fail "README lacks the seal statement"

echo "recall-v3 selftest: $pass ok, $bad failed"
[[ $bad -eq 0 ]]
