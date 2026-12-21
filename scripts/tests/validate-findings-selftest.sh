#!/usr/bin/env bash
# validate-findings-selftest.sh -- scripts/validate-findings.py passes a valid findings file and goes RED on: a missing field, an unknown
# field, a line past EOF, an empty / whitespace / 1-char / in-word quote, a path outside the repo, a symlink escape, a quote mismatch, a confirmed record without evidence, a wrong
# fingerprint; and dropping each of: the range check, the empty-quote check, the minimum-length rule, the token-boundary rule, the schema pattern, turns its case GREEN.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); val="$here/../validate-findings.py"
S="$(mktemp -d "${TMPDIR:-/tmp}/valfind.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
mkdir -p "$S/repo/src" "$S/outside"
printf 'package a\n\nfunc Run() {\n\tdoThing()\n}\n// trailer marker text\n' >"$S/repo/src/a.go"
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
# new quote rules: each is red on its own
t quote-empty-red 1 "$val" "r['evidence'][0]['quote']=''"
t quote-whitespace-red 1 "$val" "r['evidence'][0]['quote']='   '"
t quote-whitespace-on-blank-line-red 1 "$val" "r['evidence'][0]['quote']='   '; r['evidence'][0]['line']=2" "$S/repo"
t quote-one-char-red 1 "$val" "r['evidence'][0]['quote']='('"
t quote-short-not-whole-line-red 1 "$val" "r['evidence'][0]['quote']='doThing'"
t quote-inside-word-red 1 "$val" "r['evidence'][0]['quote']='oThing()'"
t quote-short-whole-line-green 0 "$val" "r['evidence'][0]['line']=5; r['evidence'][0]['quote']='}'"
t quote-boundary-punct-green 0 "$val" "r['evidence'][0]['quote']='func Run() {'; r['evidence'][0]['line']=3"
# mutation proofs. Mutants run against a schema copy; the code-rule mutants also drop the schema's quote constraints so the
# code layer alone is what is proven.
mkdir -p "$S/m/scripts" "$S/m/_shared/formats"
sch="$here/../../_shared/formats/review-findings.schema.json"
cp "$sch" "$S/m/_shared/formats/"
sed 's/, "pattern": "\\\\S"//' "$sch" >"$S/m/nopattern.json"
sed 's/"quote": {"type": "string", "minLength": 1,/"quote": {"type": "string",/; s/, "pattern": "\\\\S"//' "$sch" >"$S/m/loose.json"
mut() { # name sed-expr   (writes $S/m/scripts/<name>.py, must differ from the original)
  sed "$2" "$val" >"$S/m/scripts/$1.py"
  if cmp -s "$val" "$S/m/scripts/$1.py"; then fail=$((fail+1)); echo "FAIL mutation-did-not-apply $1"; fi; }
mm() { # name want case-expr : mutant + loose schema, 3rd arg the record edit
  mk "$3"; python3 -I "$S/m/scripts/$1.py" "$S/f.json" --repo "$S/repo" --schema "$S/m/loose.json" >"$S/o" 2>&1; rc=$?
  mo=$ok
  if [[ $rc -eq $2 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutant-$1 (rc=$rc want $2)"; cat "$S/o"; fi; }
# the line past EOF carries a quote that matches the last line, so only the range check stands between it and green
mut range 's/if line > nlines:  # MUT:line-range/if False:/'
mm range 0 "r['evidence'][0]['line']=99; r['evidence'][0]['quote']='trailer marker'"
if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: range"; fi
mk "r['evidence'][0]['line']=99; r['evidence'][0]['quote']='trailer marker'"
python3 -I "$val" "$S/f.json" --repo "$S/repo" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]] && grep -q 'past the end' "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL line-past-eof-with-matching-quote-red (rc=$rc)"; fi
mut empty 's/if not want:  # MUT:quote-empty/if False:/'
mm empty 0 "r['evidence'][0]['quote']='   '; r['evidence'][0]['line']=2"
if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: empty"; fi
mut minq 's/and want != (norm(lines\[line - 1\]) if line <= nlines else ""):  # MUT:quote-min/and False:/'
mm minq 0 "r['evidence'][0]['quote']='('; r['evidence'][0]['line']=4"
if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: minq"; fi
mut bound 's/if not any(re.search(pat, norm(lines\[n - 1\])) for n in range(lo, hi + 1)):  # MUT:token-boundary/if not any(want in norm(lines[n - 1]) for n in range(lo, hi + 1)):/'
mm bound 0 "r['evidence'][0]['quote']='oThing()'"
if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: bound"; fi
# schema pattern: without it a whitespace-only quote passes the schema-only check (no --repo)
mk "r['evidence'][0]['quote']='   '"
python3 -I "$val" "$S/f.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL schema-whitespace-quote-red (rc=$rc)"; fi
python3 -I "$val" "$S/f.json" --schema "$S/m/nopattern.json" >"$S/o" 2>&1; rc=$?
mo=$ok
if [[ $rc -eq 0 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutant-schema-pattern (rc=$rc want 0)"; fi
if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: schema-pattern"; fi
# the example record printed in prod-review/SKILL.md validates (fingerprint and line are filled from the real tree, the rest is the text as printed)
root="$here/../.."
python3 -I - "$root" "$S/ex.json" <<'PY'
import hashlib, json, re, sys
root, out = sys.argv[1], sys.argv[2]
txt = open(root + "/prod-review/SKILL.md").read()
m = re.search(r"Example \(F1.*?```json\n(.*?)\n```", txt, re.S)
r = json.loads(m.group(1))
r["fingerprint"] = hashlib.sha256("|".join([r["file"], r["rule"], r["symbol"]]).lower().encode()).hexdigest()[:16]
lines = open(root + "/" + r["file"]).read().split("\n")
r["evidence"][0]["line"] = next(i + 1 for i, l in enumerate(lines) if r["evidence"][0]["quote"] in l)
json.dump({"schema_version": 1, "findings": [r]}, open(out, "w"))
PY
python3 -I "$val" --repo "$root" "$S/ex.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL skill-example-record-green (rc=$rc)"; cat "$S/o"; fi
python3 -I -c "
import json,sys; d=json.load(open(sys.argv[1])); d['findings'][0]['kind']='MAJOR'; json.dump(d,open(sys.argv[1],'w'))" "$S/ex.json"
python3 -I "$val" --repo "$root" "$S/ex.json" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL bad-kind-red (rc=$rc)"; fi
echo "validate-findings-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
