#!/usr/bin/env bash
# secret-heldout-selftest.sh -- benchmarks/secret-heldout (gen.py, score.py, measure.sh): the generator is deterministic per seed and
#   varies with it; the corpus is shaped to the spec (pem share, decoys one per positive in every family, opaque case ids, labels outside
#   the corpus); NO secret-shaped literal is in the committed tree (a toy true-shape matcher over the tree, and the pinned gitleaks when
#   GITLEAKS_BIN is set); a toy scanner that flags ONLY true shapes (built from the spec's own grammars, skipping placeholders and
#   *EXAMPLE* values) scores 100% recall and 100% precision in every family; the report is aggregate only and --reveal refuses without
#   HELDOUT_OWNER=1. MUTATIONS: a generator that drops the decoys makes the precision check RED (a flag-everything scanner reads
#   precision 50% with the decoys and 100% without); a toy that flags everything is RED on the toy-precision check; a toy that
#   flags nothing is RED on the toy-recall check; a seed-ignoring generator is RED on the seed-varies check.
#   measure.sh: HELDOUT_CASE_TIMEOUT kills a hung scanner (exit 6, nothing left behind); SIGTERM leaves no temp dir, worker or scanner;
#   exit 7 is per case id (a double run plus a skip is refused); each has a RED mutant (no timeout, trap without kills, sum-only check).
# One line per case, then "N ok, M failed". Exit 0 | 1.
# Runtime: the independent blocks below run in parallel (8 subshells, each with its own scratch dirs and output file; the parent prints
#   their lines in block order and tallies ok/FAIL from them). A scanner run whose output several checks read is run once and reused.
#   No case and no mutation was dropped (the case count is pinned in benchmarks/mutation-baseline.md).
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the generator's shapes follow SecretBench / Meli, the toy is a spec-derived stand-in.
set -uo pipefail
unset HELDOUT_PROFILE   # gen.py and measure.sh read it as the corpus profile: a caller's value must not change this suite (its own timing switch is HELDOUT_SELFTEST_PROFILE)
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
hd="$root/benchmarks/secret-heldout"
T="$(mktemp -d "${TMPDIR:-/tmp}/heldout-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
gen() { python3 -I -B "$hd/gen.py" "$@"; }
# ---- a toy that flags ONLY true shapes, derived from the spec's grammars (not from any scanner) --------------------------------------
cat > "$T/toy.py" <<'PY'
import json, os, re, sys
spec = json.load(open(os.path.join(os.environ["HD"], "spec.json")))
SK = {k: re.escape if False else v for k, v in spec["sets"].items()}
def cc(setname):
    return "[" + re.escape(spec["sets"][setname]) + "]"
def seg_re(seg):
    if "lit" in seg:
        return re.escape("".join(seg["lit"]))
    n = seg["n"]
    q = "{%d,%d}" % tuple(n) if isinstance(n, list) else "{%d}" % n
    return cc(seg["set"]) + q
rules = []
for c in spec["classes"]:
    names = "|".join(re.escape(x) for x in c["names"])
    if c.get("gen") == "jwt":
        val = r"eyJ[\w-]+\.eyJ[\w-]+\.[\w-]{43}"
    elif c.get("gen") == "dburl":
        val = "(?:" + "|".join(re.escape(s) for s in c["scheme"]) + r")://[a-z0-9]+:[A-Za-z0-9]{12,24}@[\w.]+:\d+/\w+"
    elif c.get("gen") == "pwphrase":
        val = r"[A-Z][a-z]+-[a-z]+\d\d[!#%]"
    else:
        val = "".join(seg_re(s) for s in c["shape"])
    rules.append(re.compile("(?:" + names + r")[\"']?\s*[:=]\s*[\"']?(" + val + r")(?![\w!#%^*\-])", re.I))
pem = re.compile(r"-----BEGIN [A-Z ]*PRIV" + "ATE KEY[A-Z ]*-----\n(?:[^\n]*\n){0,3}?\s*[A-Za-z0-9+/=]{64}")
skip = [p.lower() for p in spec["placeholders"]]
def flagged(text):
    if pem.search(text.replace("\\n", "\n")):
        return True
    for r in rules:
        for m in r.finditer(text):
            v = m.group(1).lower()
            if "example" in v or v in skip:
                continue
            return True
    return False
mode = os.environ.get("TOY", "shape")
if mode == "all":
    sys.exit(1)
if mode == "none":
    sys.exit(0)
sys.exit(1 if any(flagged(open(f, errors="replace").read()) for f in sys.argv[1:]) else 0)
PY
toy() { HD="$hd" TOY="${1:-shape}" python3 -I -B -W ignore "$T/toy.py" "${@:2}"; }
export HD="$hd"
row() { awk -v f="$1" '$1==f' ; }   # the table row of a family

printf '#!/usr/bin/env bash\nm="$1"; shift\nTOY="$m" HD="%s" exec python3 -I -B -W ignore "%s/toy.py" "$@"\n' "$hd" "$T" > "$T/toyrun.sh"
M() { bash "$hd/measure.sh" --seed 21 --n "${MN:-30}" "$@"; }
gen --out "$T/a" --seed 11 --n 120 >/dev/null   # read-only for every block below

b_det() {
  gen --out "$T/b" --seed 11 --n 120 >/dev/null; gen --out "$T/c" --seed 12 --n 120 >/dev/null
  check "same seed gives a byte-identical corpus and labels" 0 "$(diff -r "$T/a" "$T/b" >/dev/null 2>&1; echo $?)"
  check "another seed gives a different corpus" 1 "$(diff -r "$T/a" "$T/c" >/dev/null 2>&1; echo $?)"
  check "another seed gives different value hashes" 1 "$(cut -f1,6 "$T/a/labels.tsv" >"$T/.la"; cut -f1,6 "$T/c/labels.tsv" >"$T/.lc"; diff "$T/.la" "$T/.lc" >/dev/null 2>&1; echo $?)"
  check "the default seed is reproducible too (spec default_seed)" 0 "$(gen --out "$T/d1" --n 30 >/dev/null; gen --out "$T/d2" --n 30 >/dev/null; diff -r "$T/d1" "$T/d2" >/dev/null 2>&1; echo $?)"
  pos=$(awk -F'\t' '$3=="pos"' "$T/a/labels.tsv" | wc -l | tr -d ' '); dec=$(awk -F'\t' '$3=="decoy"' "$T/a/labels.tsv" | wc -l | tr -d ' ')
  check "120 positives requested, 120 produced" 120 "$pos"
  check "one decoy per positive" 120 "$dec"
  for fam in pem apikey authtoken generic dburl password; do
    p=$(awk -F'\t' -v f=$fam '$2==f&&$3=="pos"' "$T/a/labels.tsv" | wc -l | tr -d ' '); d=$(awk -F'\t' -v f=$fam '$2==f&&$3=="decoy"' "$T/a/labels.tsv" | wc -l | tr -d ' ')
    check "family $fam has positives" 1 "$([[ $p -ge 1 ]] && echo 1 || echo 0)"
    check "family $fam has matched decoys (as many as positives)" "$p" "$d"
  done
  pem_pos=$(awk -F'\t' '$2=="pem"&&$3=="pos"' "$T/a/labels.tsv" | wc -l | tr -d ' ')
  check "pem is 38 percent of the positives" 46 "$pem_pos"   # round-half-up of 0.38*120 by largest remainder
  check "the corpus holds only opaque case dirs" 0 "$(find "$T/a/corpus" -mindepth 1 -maxdepth 1 -exec basename {} \; | grep -vc '^c[0-9]\{5\}$')"
  check "labels sit outside the corpus the scanner sees" 0 "$(find "$T/a/corpus" -name 'labels*' | wc -l | tr -d ' ')"
  check "a repeat case carries the same value in 3 files" 1 "$(gen --out "$T/r" --seed 5 --n 300 >/dev/null; for d in "$T"/r/corpus/*/; do n=$(find "$d" -type f | wc -l | tr -d ' '); [[ $n -eq 3 ]] && { echo 1; break; }; done)"
  check "the carriers include html with an inline script" 1 "$(grep -rl '<script>' "$T/r/corpus" | head -1 | grep -c .)"
  check "multi-line PEM blocks are generated (more than 5 lines)" 1 "$(grep -rl 'BEGIN' "$T/r/corpus" | head -1 | xargs wc -l | awk '{print ($1>5)?1:0}')"
}
b_tree() {
  treefiles() { find "$hd" -type f; echo "$root/scripts/tests/secret-heldout-selftest.sh"; }
  treefiles >"$T/.tf"; nflag=0; while IFS= read -r f; do toy shape "$f" || nflag=$((nflag + 1)); done <"$T/.tf"
  check "toy true-shape matcher flags no file of the committed tree" 0 "$nflag"
  check "the toy DOES flag generated corpus files (the matcher is not blind)" 1 "$(n=0; for d in $(ls -d "$T"/a/corpus/*/ | head -40); do fl=(); find "$d" -type f >"$T/.ff"; while IFS= read -r x; do fl+=("$x"); done <"$T/.ff"; toy shape "${fl[@]}" || n=$((n + 1)); done; [[ $n -gt 8 ]] && echo 1 || echo 0)"
  if [[ -n "${GITLEAKS_BIN:-}" && -x "${GITLEAKS_BIN:-}" ]]; then
    check "pinned gitleaks finds nothing in the generator tree" 0 "$("$GITLEAKS_BIN" dir --no-banner --exit-code 1 --log-level error "$hd" >/dev/null 2>&1; echo $?)"
  else
    echo "skip gitleaks tree scan (GITLEAKS_BIN unset; the land step runs it)"
  fi
}
b_toy() {
  tm="$(MN=120 M bash "$T/toyrun.sh" shape 2>&1)"
  check "toy shape scanner: ALL recall 100 percent" 1 "$(echo "$tm" | row ALL | grep -c '100.0% \[')"
  check "toy shape scanner: no family below 100 percent recall or precision" 0 "$(echo "$tm" | grep -E '^(pem|apikey|authtoken|generic|dburl|password) ' | awk '{c=0; for(i=1;i<=NF;i++) if($i=="100.0%") c++; print c}' | grep -vc '^2$')"
  check "toy shape scanner: every family row has a Wilson interval" 6 "$(echo "$tm" | grep -E '^(pem|apikey|authtoken|generic|dburl|password) ' | grep -c '\[')"
  check "the report prints no case id" 0 "$(echo "$tm" | grep -c 'c[0-9]\{5\}')"
}
b_bad() {
  Mf="$(M false 2>&1)"
  bad_toy_all="$(echo "$Mf" | row ALL)"
  check "MUTANT flag-everything toy: precision reads 50 percent (RED on the toy-precision check)" 1 "$(echo "$bad_toy_all" | grep -c '50.0% \[')"
  bad_toy_none="$(M true 2>&1 | row ALL)"
  check "MUTANT flag-nothing toy: recall 0 percent (RED on the toy-recall check)" 1 "$(echo "$bad_toy_none" | grep -c '  0.0% \[')"
  prec_ok() { echo "$Mf" | row ALL | awk '{n=0; for(i=1;i<=NF;i++) if($i ~ /%$/) {n++; v=$i; sub(/%/,"",v); if(n==2) r=(v+0<=55)?0:1}} END{print r}'; }
  check "precision check is GREEN with the decoys (flag-everything reads 50 percent)" 0 "$(prec_ok)"
  check "default report never says REVEAL" 0 "$(echo "$Mf" | grep -c REVEAL)"
}
b_nodecoy() {
  mkdir -p "$T/mut"
  prec_ok() { M false 2>&1 | row ALL | awk '{n=0; for(i=1;i<=NF;i++) if($i ~ /%$/) {n++; v=$i; sub(/%/,"",v); if(n==2) r=(v+0<=55)?0:1}} END{print r}'; }
  check "MUTANT no-decoys generator: the precision check is RED (flag-everything reads 100 percent)" 1 "$(HELDOUT_MUTATE=nodecoys prec_ok)"
  check "MUTANT no-decoys really emits no decoy" 0 "$(HELDOUT_MUTATE=nodecoys gen --out "$T/nd" --seed 1 --n 60 >/dev/null; awk -F'\t' '$3=="decoy"' "$T/nd/labels.tsv" | wc -l | tr -d ' ')"
  # a generator that ignores the seed: the seed-varies check (diff of two seeds) would go RED on it
  mkdir -p "$T/mut"; cp "$hd/gen.py" "$hd/spec.json" "$T/mut/"; sed -i.bak 's/rng = random.Random(seed)/rng = random.Random(0)/' "$T/mut/gen.py"
  python3 -I -B "$T/mut/gen.py" --out "$T/m1" --seed 1 --n 60 >/dev/null; python3 -I -B "$T/mut/gen.py" --out "$T/m2" --seed 2 --n 60 >/dev/null
  check "MUTANT seed-ignoring generator: two seeds give the same corpus (the 'another seed differs' check is RED on it)" 0 "$(diff -r "$T/m1" "$T/m2" >/dev/null 2>&1; echo $?)"
  check "the mutation really changed the generator" 1 "$(cmp -s "$hd/gen.py" "$T/mut/gen.py" && echo 0 || echo 1)"
}
b_seal() {
  check "--reveal without HELDOUT_OWNER refuses (exit 3)" 3 "$(env -u HELDOUT_OWNER bash "$hd/measure.sh" --reveal --seed 1 --n 30 false >/dev/null 2>&1; echo $?)"
  check "--reveal with HELDOUT_OWNER=0 refuses" 3 "$(HELDOUT_OWNER=0 bash "$hd/measure.sh" --reveal --seed 1 --n 30 false >/dev/null 2>&1; echo $?)"
  check "--reveal refusal prints no case line" 0 "$(env -u HELDOUT_OWNER bash "$hd/measure.sh" --reveal --seed 1 --n 30 false 2>&1 | grep -c 'REVEAL')"
  check "--reveal as owner lists the false flags" 1 "$(HELDOUT_OWNER=1 bash "$hd/measure.sh" --reveal --seed 1 --n 30 false 2>&1 | grep -c 'REVEAL FALSE-FLAG' | awk '{print ($1>0)?1:0}')"
  check "score.py --reveal refuses on its own too" 3 "$(env -u HELDOUT_OWNER python3 -I -B "$hd/score.py" --reveal --labels "$T/a/labels.tsv" --flagged /dev/null >/dev/null 2>&1; echo $?)"
  wil() { python3 -I -B -c "
  import importlib.util
  s=importlib.util.spec_from_file_location('sc','$hd/score.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
  lo,hi=m.wilson($1,$2);print(round(lo,3),round(hi,3))"; }
  check "Wilson interval of 0 of 30" "0.0 0.114" "$(wil 0 30)"
  check "Wilson interval of 30 of 30" "0.886 1.0" "$(wil 30 30)"
}
b_leak() {
  S="$T/leak"; mkdir -p "$S/mut"
  printf '#!/usr/bin/env bash\ncat "$@"\nexit 0\n' > "$S/cat-out.sh"; printf '#!/usr/bin/env bash\ncat "$@" >&2\nexit 0\n' > "$S/cat-err.sh"
  gen --out "$S/ref" --seed 33 --n 30 >/dev/null
  cat > "$S/count.py" <<'PY'
import os, sys
out = open(sys.argv[1], errors="replace").read(); n = 0
for dp, _, fs in os.walk(sys.argv[2]):
    for f in fs:
        t = open(os.path.join(dp, f), errors="replace").read().strip()
        if len(t) >= 20 and t in out:
            n += 1
print(n)
PY
  leaks() { # leaks MEASURE_SH STUBSCRIPT -> number of generated corpus files whose bytes appear in measure.sh's stdout+stderr (count only)
    bash "$1" --seed 33 --n 30 bash "$2" > "$S/o.txt" 2>&1; echo $? > "$S/rc"; python3 -I -B "$S/count.py" "$S/o.txt" "$S/ref/corpus"; }
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  check "the reference corpus is non-empty (the leak counter is not blind)" 1 "$([[ $(find "$S/ref/corpus" -type f | wc -l) -gt 20 ]] && echo 1 || echo 0)"
  check "stub scanner that cats its files to stdout: measure.sh output holds 0 corpus files" 0 "$(leaks "$hd/measure.sh" "$S/cat-out.sh")"
  cp "$S/rc" "$S/rc.catout"   # that run IS the real measure.sh over the stdout-writing scanner: its rc is the exit-4 check below (one run, not two)
  check "stub scanner that cats its files to stderr: measure.sh output holds 0 corpus files" 0 "$(leaks "$hd/measure.sh" "$S/cat-err.sh")"
  check "a scanner that writes to stdout fails measure.sh closed (exit 4)" 4 "$(cat "$S/rc.catout")"
  check "a silent scanner is not failed closed" 0 "$(bash "$hd/measure.sh" --seed 33 --n 30 true >/dev/null 2>&1; echo $?)"
  mutm 's# >"$W/scanner.out" 2>/dev/null##; s#>"\$W/scanner.out" 2>/dev/null##'
  check "the stdout mutation really dropped the redirect" 1 "$(grep -c 'scanner.out" 2>/dev/null' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT redirect dropped, stdout stub: corpus bytes leak (RED on the leak check)" 1 "$([[ $(leaks "$S/mut/measure.sh" "$S/cat-out.sh") -gt 0 ]] && echo 1 || echo 0)"
  mutm 's# 2>/dev/null; r=#; r=#'
  check "the stderr mutation really dropped the redirect" 1 "$(grep -c '2>/dev/null; r=' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT stderr redirect dropped, stderr stub: corpus bytes leak (RED on the leak check)" 1 "$([[ $(leaks "$S/mut/measure.sh" "$S/cat-err.sh") -gt 0 ]] && echo 1 || echo 0)"
}
b_par() {
  P="$T/par"; S="$T/par-s"; mkdir -p "$P" "$S/mut"
  printf '#!/usr/bin/env bash\nsleep 0.0$((RANDOM %% 5))\nh=$(cksum < "$1" | cut -d" " -f1)\n[[ $((h %% 2)) -eq 0 ]] && exit 0 || exit 1\n' > "$P/jit.sh"
  printf '#!/usr/bin/env bash\nkill -9 $PPID\nsleep 5\n' > "$P/die.sh"
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && echo noisy\nexit 0\n' > "$P/noisy1.sh"
  jm() { bash "${3:-$hd/measure.sh}" --jobs "$1" --seed 387 --n 30 bash "$2" 2>&1; }
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  j1="$(jm 1 "$P/jit.sh")"; j4="$(jm 4 "$P/jit.sh")"; j4b="$(jm 4 "$P/jit.sh")"; j0="$(jm 1 true)"
  check "serial (--jobs 1) and 4 workers print byte-identical reports" "$(echo "$j1" | cksum)" "$(echo "$j4" | cksum)"
  check "a second 4-worker run (other scheduling) prints the same report" "$(echo "$j4" | cksum)" "$(echo "$j4b" | cksum)"
  check "the jitter scanner flags a non-trivial share (the order check is not blind)" 1 "$([[ $(echo "$j1" | grep -c '%') -gt 0 && $(echo "$j1" | cksum) != $(echo "$j0" | cksum) ]] && echo 1 || echo 0)"
  check "HELDOUT_JOBS env selects the pool too (same report)" "$(echo "$j1" | cksum)" "$(HELDOUT_JOBS=3 bash "$hd/measure.sh" --seed 387 --n 30 bash "$P/jit.sh" 2>&1 | cksum)"
  check "a non-numeric --jobs is refused (exit 2)" 2 "$(bash "$hd/measure.sh" --jobs x --seed 1 --n 30 true >/dev/null 2>&1; echo $?)"
}
b_par2() {
  P="$T/par2"; S="$T/par2-s"; mkdir -p "$P" "$S/mut"
  printf '#!/usr/bin/env bash\nsleep 0.0$((RANDOM %% 5))\nh=$(cksum < "$1" | cut -d" " -f1)\n[[ $((h %% 2)) -eq 0 ]] && exit 0 || exit 1\n' > "$P/jit.sh"
  printf '#!/usr/bin/env bash\nkill -9 $PPID\nsleep 5\n' > "$P/die.sh"
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && echo noisy\nexit 0\n' > "$P/noisy1.sh"
  jm() { bash "${3:-$hd/measure.sh}" --jobs "$1" --seed 387 --n 30 bash "$2" 2>&1; }
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  jd="$(bash "$hd/measure.sh" --jobs 4 --seed 387 --n 30 bash "$P/die.sh" 2>/dev/null >"$P/jd.out"; echo "rc=$?")"   # ONE run: its rc and its stdout
  check "a worker that dies fails the run closed (exit 5)" 5 "${jd##*rc=}"
  check "a dying worker leaves no report on stdout (no family table)" 0 "$(grep -c '^family\|^ALL' "$P/jd.out")"
  check "a single serial worker that dies also fails (exit 5)" 5 "$(jm 1 "$P/die.sh" >/dev/null; echo $?)"
  jn="$(jm 4 "$P/noisy1.sh"; echo "rc=$?")"
  check "scanner stdout in only one worker's cases: exit 4" 4 "${jn##*rc=}"
  check "scanner stdout in one worker prints a count only (no corpus path, no 'noisy')" 0 "$(echo "$jn" | grep -c 'noisy\|/corpus/')"
  mutm 's#\[\[ "\$wfail" -eq 0 \]\]#[[ 1 -eq 1 ]]#'
  check "the worker-failure mutation really replaced the guard" 1 "$(grep -c '"\$wfail" -eq 0' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT ignoring a worker failure: the dying worker no longer exits 5 (RED on the exit-5 check; the processed-count check still refuses it, exit 7)" 7 "$(jm 4 "$P/die.sh" "$S/mut/measure.sh" >/dev/null; echo $?)"
}
b_flt() {
  F="$T/flt"; P="$T/flt-p"; S="$T/flt-s"; mkdir -p "$F" "$P" "$S/mut"
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  printf '#!/usr/bin/env bash\nsleep 0.0$((RANDOM %% 5))\nh=$(cksum < "$1" | cut -d" " -f1)\n[[ $((h %% 2)) -eq 0 ]] && exit 0 || exit 1\n' > "$P/jit.sh"
  jm() { bash "${3:-$hd/measure.sh}" --jobs "$1" --seed 387 --n 30 bash "$2" 2>&1; }
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && exit "${FAULT_RC:-2}"\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/fault.sh"
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && kill -9 $$\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/kill9.sh"
  fm() { bash "${2:-$hd/measure.sh}" --jobs 4 --seed 387 --n 30 bash "$1" 2>&1; }
  ff="$(fm "$F/fault.sh"; echo "rc=$?")"; f124="$(FAULT_RC=124 fm "$F/fault.sh" >/dev/null; echo $?)"; fk="$(fm "$F/kill9.sh"; echo "rc=$?")"
  check "a scanner exiting 2 on some cases fails the whole run (exit 6)" 6 "${ff##*rc=}"
  check "a scanner exiting 124 (timeout) on some cases: exit 6" 6 "$f124"
  check "a SIGKILLed scanner (kill -9 \$\$) on some cases: exit 6" 6 "${fk##*rc=}"
  check "a faulting scanner leaves no report (no family table, no ALL row)" 0 "$(echo "$ff" | grep -c '%\|^family\|^ALL')"
  check "the fault message carries a count and no case id or path" 0 "$(echo "$ff" | grep -c '/corpus/\|case-')"
  check "the fault count is printed" 1 "$(echo "$ff" | grep -c 'FAIL CLOSED: [1-9][0-9]* case(s)')"
  check "there is no --allow-faults escape hatch (the flag is not a flag: exit 2 or 6, never a report)" 0 "$(bash "$hd/measure.sh" --allow-faults --seed 387 --n 30 bash "$F/fault.sh" 2>/dev/null | grep -c '%')"
  check "no allow-faults switch exists in measure.sh" 0 "$(grep -ci 'allow.faults' "$hd/measure.sh")"
  check "a clean/flagging scanner (exit 0/1 only) still reports (exit 0)" 0 "$(jm 4 "$P/jit.sh" >/dev/null; echo $?)"
}
b_flt2() {
  F="$T/flt2"; P="$T/flt2-p"; S="$T/flt2-s"; mkdir -p "$F" "$P" "$S/mut"
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  printf '#!/usr/bin/env bash\nsleep 0.0$((RANDOM %% 5))\nh=$(cksum < "$1" | cut -d" " -f1)\n[[ $((h %% 2)) -eq 0 ]] && exit 0 || exit 1\n' > "$P/jit.sh"
  jm() { bash "${3:-$hd/measure.sh}" --jobs "$1" --seed 387 --n 30 bash "$2" 2>&1; }
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && exit "${FAULT_RC:-2}"\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/fault.sh"
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && kill -9 $$\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/kill9.sh"
  fm() { bash "${2:-$hd/measure.sh}" --jobs 4 --seed 387 --n 30 bash "$1" 2>&1; }
  printf '#!/usr/bin/env bash\nexit 2\n' > "$F/all2.sh"
  # b_flt2 owns its script: the blocks run in parallel, so it must not depend on another block's file. A missing/unrunnable script
  # faults with 126/127, which measure.sh also reports as exit 6: so prove the file exists and exits 2 by itself first.
  check "the always-erroring scanner script exists (a missing file would fault 127 and read as the expected exit 6)" 1 "$([[ -f "$F/all2.sh" ]] && echo 1 || echo 0)"
  check "the always-erroring scanner really exits 2 (not 126/127)" 2 "$(bash "$F/all2.sh" x >/dev/null 2>&1; echo $?)"
  check "a scanner that always errors (exit 2) cannot read 100% recall: exit 6, no table" 6 "$(fm "$F/all2.sh" >/dev/null; echo $?)"
  mutm 's#if \[\[ "\$r" -eq 1 \]\]; then echo "\$c" >> "\$W/flagged.txt"; elif \[\[ "\$r" -ne 0 \]\]; then errs=\$((errs + 1)); fi#[[ "$r" -eq 0 ]] || echo "$c" >> "$W/flagged.txt"#'
  check "the fault-as-flagged mutation really replaced the rule" 1 "$(grep -c 'errs + 1' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT fault = flagged: the exit-2 scanner no longer exits 6 (RED on the exit-6 check)" 0 "$(fm "$F/fault.sh" "$S/mut/measure.sh" >/dev/null; echo $?)"
  check "MUTANT fault = flagged: the SIGKILL scanner no longer exits 6 (RED)" 0 "$(fm "$F/kill9.sh" "$S/mut/measure.sh" >/dev/null; echo $?)"
  mutm 's#\[\[ "\$errs" -eq 0 \]\] || { echo "measure: FAIL CLOSED: \$errs.*$#:#'
  check "the exit-6 mutation really removed the guard" 1 "$(grep -c 'exit 6; }' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT without the exit-6 guard: the exit-2 scanner is not refused (RED)" 0 "$(fm "$F/fault.sh" "$S/mut/measure.sh" >/dev/null; echo $?)"
}
b_flt3() {
  F="$T/flt3"; P="$T/flt3-p"; S="$T/flt3-s"; mkdir -p "$F" "$P" "$S/mut"
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  printf '#!/usr/bin/env bash\nsleep 0.0$((RANDOM %% 5))\nh=$(cksum < "$1" | cut -d" " -f1)\n[[ $((h %% 2)) -eq 0 ]] && exit 0 || exit 1\n' > "$P/jit.sh"
  jm() { bash "${3:-$hd/measure.sh}" --jobs "$1" --seed 387 --n 30 bash "$2" 2>&1; }
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && exit "${FAULT_RC:-2}"\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/fault.sh"
  printf '#!/usr/bin/env bash\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 7 )) -eq 3 ]] && kill -9 $$\n[[ $(( $(cksum < "$1" | cut -d" " -f1) %% 2 )) -eq 0 ]] && exit 0 || exit 1\n' > "$F/kill9.sh"
  fm() { bash "${2:-$hd/measure.sh}" --jobs 4 --seed 387 --n 30 bash "$1" 2>&1; }
  # a worker that silently skips one case (mutant of the loop, same shape as a real silent skip): exit 7
  mutm 's#c="\$(basename "\$d")"#c="$(basename "$d")"; [[ "$w" == 0 \&\& -z "${sk:-}" ]] \&\& { sk=1; continue; }#'
  check "the skip mutation really inserted the skip" 1 "$(grep -c 'sk=1; continue' "$S/mut/measure.sh" | awk '{print ($1>0)?1:0}')"
  sk="$(jm 4 "$P/jit.sh" "$S/mut/measure.sh"; echo "rc=$?")"
  check "a worker that silently skips one case: exit 7" 7 "${sk##*rc=}"
  check "a skipping worker leaves no report" 0 "$(echo "$sk" | grep -c '%\|^family\|^ALL')"
  check "the exit-7 message carries counts only" 0 "$(echo "$sk" | grep -c '/corpus/\|case-')"
  cp "$S/mut/measure.sh" "$S/mut/measure-skip.sh"
  sed 's#\[\[ "\$processed" -eq "\${\#cases\[@\]}" \]\] ||.*$#:#' "$S/mut/measure-skip.sh" > "$S/mut/measure.sh"
  check "the count-check mutation really removed the guard" 1 "$(grep -c 'exit 7; }' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  check "MUTANT dropping the count check: the skipping worker no longer exits 7 (RED on the exit-7 check)" 0 "$(jm 4 "$P/jit.sh" "$S/mut/measure.sh" >/dev/null; echo $?)"
}
b_hang() {
# p695: "no process found" proves nothing unless the process lister can SEE one (a sandbox denial or a minimal container finds nothing and every absence check passes vacuously): start a sentinel child and require pgrep to list it.
pl_usable() { local p out me n=1; me="${BASHPID:-$$}"; sleep 300 & p=$!; out="$(pgrep -P "$me" 2>/dev/null)"; case $'\n'"$out"$'\n' in *$'\n'"$p"$'\n'*) n=0 ;; esac; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return $n; }
  if ! pl_usable; then # every "no stray process" check below counts pgrep matches: with a blind pgrep they all pass
    if [[ ${CI:-} == true ]]; then echo "FAIL hang/signal section: pgrep cannot list a sentinel child on a CI host"; bad=$((bad + 1)); else echo "SKIP (host): hang/signal section (pgrep cannot list processes here)"; fi
    return 0
  fi
  S="$T/hang-s"; mkdir -p "$S/mut"
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  H="$T/hd"; mkdir -p "$H/tmp" "$H/A" "$H/B"; : > "$H/pids"
  # a stub scanner: records its pid, the first HANG_SLOTS calls (across all workers) sleep HANG_SLEEP (default 30 s) and only THEN write $H/done.<d> (a marker a cut-off scanner never writes), the rest exit 0 at once
  for d in A B; do
    printf '#!/usr/bin/env bash\necho $$ >> "%s/pids"\nfor i in $(seq 1 "${HANG_SLOTS:-1}"); do mkdir "%s/slot.%s.$i" 2>/dev/null && exec bash -c "sleep ${HANG_SLEEP:-30}; : > %s/done.%s"; done\nexit 0\n' "$H" "$H" "$d" "$H" "$d" > "$H/$d/stub.sh"
  done
  alive_rec() { local n=0 p; while read -r p; do [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && n=$((n + 1)); done < "$H/pids"; echo "$n"; }
  strays() { pgrep -f "$H/$1/stub.sh" | wc -l | tr -d ' '; }
  reap_rec() { local p; while read -r p; do [[ -n "$p" ]] && kill -KILL "$p" 2>/dev/null; done < "$H/pids"; : > "$H/pids"; }   # only pids the stubs recorded
  resetslots() { rmdir "$H"/slot.* 2>/dev/null; : > "$H/pids"; }
  tdirs() { ls "$H/tmp" | wc -l | tr -d ' '; }
  # (1) a hung scanner: HELDOUT_CASE_TIMEOUT=1 turns the hang into a scanner fault: exit 6 within seconds, count only, nothing left behind
  resetslots
  HELDOUT_CASE_TIMEOUT=1 HANG_SLOTS=1 TMPDIR="$H/tmp" bash "$hd/measure.sh" --jobs 4 --seed 387 --n 30 bash "$H/A/stub.sh" > "$H/a.out" 2>&1; ra=$?
  check "a hung scanner (sleep 30, HELDOUT_CASE_TIMEOUT=1) fails the run closed: exit 6" 6 "$ra"
  # the verdict is the marker, not elapsed time: a scanner left to finish its 30 s sleep writes $H/done.A, a cut-off one never does
  check "the hung scanner was cut off by the timeout: its after-sleep marker is absent" 0 "$([[ -e "$H/done.A" ]] && echo 1 || echo 0)"
  check "the hang stub really hung (its pid was recorded)" 1 "$([[ -s "$H/pids" ]] && echo 1 || echo 0)"
  check "after the timeout no recorded scanner pid is alive" 0 "$(alive_rec)"
  check "after the timeout no process carries the stub path (workers, wrappers, scanners)" 0 "$(strays A)"
  check "after the timeout no temp dir is left" 0 "$(tdirs)"
  check "the timeout message is a count only (no corpus path), no report" 0 "$(grep -c '/corpus/\|%\|^ALL' "$H/a.out")"
  check "HELDOUT_CASE_TIMEOUT=0 is refused (exit 2)" 2 "$(HELDOUT_CASE_TIMEOUT=0 bash "$hd/measure.sh" --seed 1 --n 30 true >/dev/null 2>&1; echo $?)"
  check "HELDOUT_CASE_TIMEOUT=abc is refused (exit 2)" 2 "$(HELDOUT_CASE_TIMEOUT=abc bash "$hd/measure.sh" --seed 1 --n 30 true >/dev/null 2>&1; echo $?)"
  check "HELDOUT_CASE_TIMEOUT=99999999999999999999 (overflows shell arithmetic) is refused (exit 2)" 2 "$(HELDOUT_CASE_TIMEOUT=99999999999999999999 bash "$hd/measure.sh" --seed 1 --n 30 true >/dev/null 2>&1; echo $?)"
  mutm 's#t < tmo \* 5#t < tmo * 500000#'
  check "the no-timeout mutation really stretched the watchdog deadline" 1 "$(grep -c 't < tmo \* 5;' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  resetslots
  rm -f "$H/done.A"
  HELDOUT_CASE_TIMEOUT=1 HANG_SLOTS=1 HANG_SLEEP=2 TMPDIR="$H/tmp" bash "$S/mut/measure.sh" --jobs 4 --seed 387 --n 30 bash "$H/A/stub.sh" > "$H/a.out" 2>&1
  check "MUTANT without the timeout: the hung scanner no longer exits 6 (RED on the exit-6 check)" 0 "$?"
  check "MUTANT without the timeout: the hung scanner finishes its sleep and writes the marker (RED on the marker check)" 1 "$([[ -e "$H/done.A" ]] && echo 1 || echo 0)"
  reap_rec
  # (2) SIGTERM mid-run: measure.sh exits non-zero, removes its temp dir and leaves no worker, wrapper or scanner behind
  sigrun() { # sigrun MEASURE [SIG=TERM]: start it with every worker hanging, signal it once a scanner is up, wait; prints "rc alive strays tdirs"
    local mp rc i; resetslots
    # a background job starts with SIGINT ignored, and bash cannot trap what was ignored on entry: restore the default first
    HANG_SLOTS=4 TMPDIR="$H/tmp" python3 -I -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("bash", ["bash"] + sys.argv[1:])' "$1" --jobs 4 --seed 387 --n 30 bash "$H/B/stub.sh" > "$H/b.out" 2>&1 & mp=$!
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do [[ $(wc -l < "$H/pids") -ge 4 ]] && break; sleep 0.2; done
    kill -"${2:-TERM}" "$mp" 2>/dev/null; wait "$mp"; rc=$?
    echo "$rc $(alive_rec) $(strays B) $(tdirs)"
  }
  sg="$(sigrun "$hd/measure.sh")"; reap_rec
  check "SIGTERM mid-run: measure.sh exits non-zero (143)" 143 "${sg%% *}"
  check "SIGTERM mid-run: no temp dir left, no recorded scanner pid alive, no stray process (alive/strays/tmpdirs)" "0 0 0" "${sg#* }"
  sg="$(sigrun "$hd/measure.sh" INT)"; reap_rec
  check "SIGINT mid-run: measure.sh exits non-zero (130)" 130 "${sg%% *}"
  check "SIGINT mid-run: no temp dir left, no recorded scanner pid alive, no stray process (alive/strays/tmpdirs)" "0 0 0" "${sg#* }"
  mutm "s#trap 'cleanup; exit 130' INT#trap 'cleanup; exit 0' INT#"
  check "the INT-exit mutation really changed the INT trap" 1 "$(grep -c "exit 0' INT" "$S/mut/measure.sh" | awk '{print ($1>0)?1:0}')"
  sg="$(sigrun "$S/mut/measure.sh" INT)"; reap_rec
  check "MUTANT INT trap exiting 0: the SIGINT run no longer exits 130 (RED on the 130 check)" 1 "$([[ "${sg%% *}" != 130 ]] && echo 1 || echo 0)"
  mutm "s#trap 'cleanup; exit 130' INT##"
  check "the no-INT-trap mutation really removed the INT trap" 0 "$(grep -c "exit 130" "$S/mut/measure.sh")"
  sg="$(sigrun "$S/mut/measure.sh" INT)"; reap_rec
  check "MUTANT without the INT trap: the SIGINT run leaves its temp dir or exits other than 130 (RED on the 130 / cleanup checks)" 1 "$([[ "${sg%% *}" != 130 && "${sg##* }" != 0 ]] && echo 1 || echo 0)"
  mutm 's#kill -KILL#:#g; s#kill -STOP#:#g'
  check "the no-kill-trap mutation really removed the kills" 1 "$(grep -c 'kill -KILL' "$S/mut/measure.sh" | awk '{print ($1==0)?1:0}')"
  sg="$(sigrun "$S/mut/measure.sh")"
  check "MUTANT trap without the kills: scanner pids or processes survive the SIGTERM (RED on the survivor check)" 1 "$([[ "${sg#* }" != "0 0 0" ]] && echo 1 || echo 0)"
  reap_rec
}
b_dup() {
  S="$T/dup-s"; mkdir -p "$S/mut"
  mutm() { cp "$hd/gen.py" "$hd/spec.json" "$hd/score.py" "$S/mut/"; sed "$1" "$hd/measure.sh" > "$S/mut/measure.sh"; }
  mutm 's#c="\$(basename "\$d")"#k=$((${k:-0} + 1)); [[ "$w" == 0 \&\& "$k" == 1 ]] \&\& fd="$d"; [[ "$w" == 0 \&\& "$k" == 2 ]] \&\& d="$fd"; c="$(basename "$d")"#'
  check "the double-run-plus-skip mutation really changed the worker" 1 "$(grep -c 'd="\$fd"' "$S/mut/measure.sh" | awk '{print ($1>0)?1:0}')"
  cp "$S/mut/measure.sh" "$S/mut/measure-dup.sh"
  dd="$(bash "$S/mut/measure-dup.sh" --jobs 4 --seed 387 --n 30 true 2>&1; echo "rc=$?")"   # ONE run: its rc and its report
  check "one case run twice and another skipped (sum balances): exit 7" 7 "${dd##*rc=}"
  check "the double-run worker leaves no report" 0 "$(echo "$dd" | grep -c '%\|^ALL')"
  sed '/cmp -s "\$T\/got.txt"/d' "$S/mut/measure-dup.sh" > "$S/mut/measure.sh"
  check "the sum-only mutation really removed the per-case check" 0 "$(grep -c 'cmp -s' "$S/mut/measure.sh")"
  check "MUTANT sum-only check: the double-run-plus-skip worker is accepted (exit 0, RED on the exit-7 check)" 0 "$(bash "$S/mut/measure.sh" --jobs 4 --seed 387 --n 30 true >/dev/null 2>&1; echo $?)"
  check "the real measure.sh runs the same 60 cases clean (the exit-7 check is not blind)" 0 "$(bash "$hd/measure.sh" --jobs 4 --seed 387 --n 30 true >/dev/null 2>&1; echo $?)"
}
b_zero() {
  S="$T/zero-s"; mkdir -p "$S/mut"
  zero() { python3 -I -B -c "
  import importlib.util
  s=importlib.util.spec_from_file_location('sc','$1');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
  try:
      lo,hi=m.wilson(0,0); print('nan' if lo!=lo and hi!=hi else 'notnan', m.fmt(0,0))
  except Exception as e:
      print('raised', type(e).__name__)"; }
  check "n=0: wilson is NaN and fmt reads n/a (0 cases)" "nan n/a (0 cases)" "$(zero "$hd/score.py")"
  sed 's/return (float("nan"), float("nan"))/return (0.0, 0.0)/' "$hd/score.py" > "$S/mut/score0.py"
  check "MUTANT wilson returns 0 instead of NaN: the n=0 check is RED" "notnan n/a (0 cases)" "$(zero "$S/mut/score0.py")"
  python3 -I -B - "$hd/score.py" "$S/mut/scorefmt.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '    if n == 0:\n        return "n/a (0 cases)"\n'
assert a in s
open(sys.argv[2], "w").write(s.replace(a, ""))
PY
  check "MUTANT fmt without the n=0 branch: the n=0 check is RED" "raised ZeroDivisionError" "$(zero "$S/mut/scorefmt.py")"
}

# ---- the tally (a function, so the b_tally block below tests it on synthetic inputs) -------------------------------------------------
# Each entry is NAME:CASES, the cases that block declares. A block ends by printing "END NAME <cases it ran>"; the tally fails when a listed block
# has no marker (it died), when a b_* function defined here is not in the list, when its ran count differs from its declared count, or when ok+bad
# differs from the sum. Which functions are defined is asked of bash itself (declare -F), so every definition form is seen.
defined_blocks() { declare -F | awk '$3 ~ /^b_/ {print $3}'; }
# tally DIR "DEFINED..." ENTRY...: prints the FAIL lines; returns 0 only when nothing is missing; sets t_ok t_bad
tally() {
  local dir="$1" defined="$2" e b n d want=0 missing=0; shift 2
  t_ok=$(cat "$dir"/out.* | grep -c "^ok   "); t_bad=$(cat "$dir"/out.* | grep -c "^FAIL ")
  for d in $defined; do   # a block defined but left out of the list never ran
    case " ${*%%:*} " in *" $d "*) ;; *) echo "FAIL block $d is defined but not in the blocks list"; missing=$((missing + 1));; esac
  done
  for e in "$@"; do
    b="${e%%:*}"; n="${e##*:}"; want=$((want + n))
    if ! grep -qx "END $b $n" "$dir/out.$b"; then echo "FAIL block $b: end marker 'END $b $n' missing (died, dropped, or ran a different number of cases; last line: $(tail -n 1 "$dir/out.$b" | cut -c1-60))"; missing=$((missing + 1)); fi
  done
  if [[ $((t_ok + t_bad)) -ne "$want" ]]; then echo "FAIL tally: $((t_ok + t_bad)) cases ran, the blocks declare $want"; missing=$((missing + 1)); fi
  [[ "$missing" -eq 0 ]]
}
b_tally() {
  local D="$T/tally-s" f r form i=0
  mkdir -p "$D"
  fresh() { rm -rf "$D/t"; mkdir -p "$D/t"; printf 'ok   x\nok   y\nEND b_x 2\n' > "$D/t/out.b_x"; }
  fresh; r="$(tally "$D/t" "b_x" b_x:2 >/dev/null; echo $?)"
  check "tally control (marker present, count matches, every block listed): accepted" 0 "$r"
  fresh; printf 'ok   x\nok   y\n' > "$D/t/out.b_x"; r="$(tally "$D/t" "b_x" b_x:2 >/dev/null; echo $?)"
  check "tally: a block with no end marker (died) is refused" 1 "$r"
  fresh; r="$(tally "$D/t" "b_x" b_x:3 >/dev/null; echo $?)"
  check "tally: a marker whose count differs from the declared one is refused" 1 "$r"
  fresh; printf 'ok   x\nEND b_x 2\n' > "$D/t/out.b_x"; r="$(tally "$D/t" "b_x" b_x:2 >/dev/null; echo $?)"
  check "tally: a marker that claims 2 while only 1 case line exists (ok+bad differs from the sum) is refused" 1 "$r"
  fresh; r="$(tally "$D/t" "b_x b_y" b_x:2 2>&1 | grep -c 'b_y is defined but not')"
  check "tally: a defined block left out of the list is named and refused" 1 "$r"
  # every bash function-definition form is seen by defined_blocks, so an unlisted block in any form is refused
  # shellcheck disable=SC1090 # $f is a function-definition file generated in the loop
  for form in 'function b_z {' 'function b_z() {' 'b_z () {' 'b_z(){'; do
    i=$((i + 1)); f="$D/def$i.sh"; printf '%s\n  :\n}\n' "$form" > "$f"
    fresh; r="$( . "$f"; tally "$D/t" "$(defined_blocks | grep -x b_z)" b_x:2 2>&1 | grep -c 'b_z is defined but not')"
    check "tally: an unlisted block defined as '$form' is seen and refused" 1 "$r"
  done
}
# ---- run the blocks in parallel, print their lines in block order, tally ------------------------------------------------------------
blocks=(b_det:24 b_tree:2 b_toy:4 b_bad:4 b_nodecoy:4 b_seal:7 b_leak:9 b_par:5 b_par2:7 b_flt:9 b_flt2:8 b_flt3:6 b_hang:23 b_dup:6 b_zero:3 b_tally:9)
for e in "${blocks[@]}"; do b="${e%%:*}"; ( ok=0; bad=0; t0=$SECONDS; "$b"; echo $((SECONDS - t0)) > "$T/sec.$b"; echo "END $b $((ok + bad))" ) > "$T/out.$b" 2>&1 & done
wait
for e in "${blocks[@]}"; do cat "$T/out.${e%%:*}"; done
[[ -z "${HELDOUT_SELFTEST_PROFILE:-}" ]] || for e in "${blocks[@]}"; do echo "profile ${e%%:*} $(cat "$T/sec.${e%%:*}")s" >&2; done   # per-block wall seconds
tally "$T" "$(defined_blocks)" "${blocks[@]}"; rc=$?
echo "$t_ok ok, $t_bad failed"
[[ "$t_bad" -eq 0 && "$rc" -eq 0 ]]
