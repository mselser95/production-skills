#!/usr/bin/env bash
# validate-findings-selftest.sh -- scripts/validate-findings.py passes a valid findings file and goes RED on: a missing field, an unknown
# field, a line past EOF, a path outside the repo, a symlink escape, a quote mismatch, a confirmed record without evidence, a wrong
# fingerprint; and dropping its line-range check turns the line-past-EOF case GREEN (the case guards that check).
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); val="$here/../validate-findings.py"
S="$(mktemp -d "${TMPDIR:-/tmp}/valfind.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
mkdir -p "$S/repo/src" "$S/outside"
printf 'package a\n\nfunc Run() {\n\tdoThing()\n}\n' >"$S/repo/src/a.go"
printf 'secret line\n' >"$S/outside/s.txt"
ln -s "$S/outside/s.txt" "$S/repo/src/link.txt"
# mk <mutation-python-expr operating on record r>  -> writes $S/f.json from a valid confirmed record
mk() { python3 -I - "$S/f.json" "$1" <<'PY'
import hashlib, json, sys
out, expr = sys.argv[1], sys.argv[2]
key = "src/a.go|unchecked error|run"
r = {"id": "F1", "fingerprint": hashlib.sha256(key.encode()).hexdigest()[:16], "file": "src/a.go", "rule": "Unchecked error", "symbol": "Run",
     "class": "BLOCKER", "verdict": "confirmed", "claim": "c", "actual": "a", "required": "r",
     "evidence": [{"path": "src/a.go", "line": 4, "quote": "doThing()"}]}
exec(expr)
json.dump({"schema_version": 1, "findings": [r]}, open(out, "w"))
PY
}
t() { # name want(0|1) validator expr [repo]
  mk "$4"; python3 -I "$3" "$S/f.json" --repo "${5:-$S/repo}" >"$S/o" 2>&1; rc=$?
  if { [[ $2 == 0 && $rc -eq 0 ]] || [[ $2 == 1 && $rc -eq 1 ]]; }; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $1 (rc=$rc)"; cat "$S/o"; fi
}
t valid-green 0 "$val" "pass"
t valid-quote-within-2-lines 0 "$val" "r['evidence'][0]['line']=3"
t valid-needs-validation-no-evidence 0 "$val" "r['verdict']='needs_validation'; r['validation_needed']='x'; r['evidence']=[]; del r['actual'], r['required']"
t valid-rejected 0 "$val" "r['verdict']='rejected'; r['rejection_reason']='x'; r['evidence']=[]; del r['actual'], r['required']"
t missing-field-red 1 "$val" "del r['claim']"
t unknown-field-red 1 "$val" "r['extra']=1"
t unknown-evidence-field-red 1 "$val" "r['evidence'][0]['col']=3"
t bad-class-red 1 "$val" "r['class']='MAJOR'"
t line-past-eof-red 1 "$val" "r['evidence'][0]['line']=99"
if grep -q 'past the end' "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL line-past-eof-names-range"; fi
t line-zero-red 1 "$val" "r['evidence'][0]['line']=0"
t path-outside-red 1 "$val" "r['evidence'][0]['path']='../outside/s.txt'; r['evidence'][0]['quote']='secret'"
t path-absolute-red 1 "$val" "r['evidence'][0]['path']='$S/outside/s.txt'; r['evidence'][0]['quote']='secret'"
t symlink-escape-red 1 "$val" "r['evidence'][0]['path']='src/link.txt'; r['evidence'][0]['line']=1; r['evidence'][0]['quote']='secret'"
t path-missing-red 1 "$val" "r['evidence'][0]['path']='src/none.go'"
t path-directory-red 1 "$val" "r['evidence'][0]['path']='src'"
t quote-mismatch-red 1 "$val" "r['evidence'][0]['quote']='neverThere()'"
t quote-too-far-red 1 "$val" "r['evidence'][0]['line']=1; r['evidence'][0]['quote']='doThing()'"
t confirmed-no-evidence-red 1 "$val" "r['evidence']=[]"
t confirmed-no-actual-red 1 "$val" "del r['actual']"
t needs-validation-needs-field-red 1 "$val" "r['verdict']='needs_validation'; r['evidence']=[]"
t rejected-needs-reason-red 1 "$val" "r['verdict']='rejected'; r['evidence']=[]"
t fingerprint-wrong-red 1 "$val" "r['fingerprint']='0'*16"
t evidence-too-many-red 1 "$val" "r['evidence']=[r['evidence'][0]]*21"
# the schema alone (no --repo) does not touch the filesystem
mk "r['evidence'][0]['line']=99"; python3 -I "$val" "$S/f.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL schema-only-ignores-repo (rc=$rc)"; fi
# limits: depth, size, count
python3 -I -c "print('['*40+']'*40)" >"$S/deep.json"; python3 -I "$val" "$S/deep.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL depth-limit-red (rc=$rc)"; fi
python3 -I -c "print('{\"schema_version\":1,\"findings\":[],\"x\":\"' + 'a'*1100000 + '\"}')" >"$S/big.json"; python3 -I "$val" "$S/big.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL size-limit-red (rc=$rc)"; fi
printf 'not json' >"$S/bad.json"; python3 -I "$val" "$S/bad.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL unparsable-rc2 (rc=$rc)"; fi
# one message per violation
mk "del r['claim']; r['extra']=1"; n=$(python3 -I "$val" "$S/f.json" --repo "$S/repo" | wc -l | tr -d ' ')
if [[ $n -eq 2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL one-message-per-violation (n=$n)"; fi
# mutation: drop the line-range check -> the line-past-EOF fixture is no longer red
mkdir -p "$S/m/scripts" "$S/m/_shared/formats"; cp "$here/../../_shared/formats/review-findings.schema.json" "$S/m/_shared/formats/"
sed 's/if line > nlines:  # MUT:line-range/if False:/' "$val" >"$S/m/scripts/v.py"
if cmp -s "$val" "$S/m/scripts/v.py"; then fail=$((fail+1)); echo "FAIL mutation-did-not-apply"; fi
# (the quote check also rejects line 99, so the mutant stays rc=1; what must vanish is the range violation itself)
t mutant-line-range-dropped 1 "$S/m/scripts/v.py" "r['evidence'][0]['line']=99"
if grep -q 'past the end' "$S/o"; then fail=$((fail+1)); echo "FAIL mutant-still-reports-range"; else ok=$((ok+1)); fi
echo "validate-findings-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
