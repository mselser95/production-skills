#!/usr/bin/env bash
# secret-heldout-selftest.sh -- benchmarks/secret-heldout (gen.py, score.py, measure.sh): the generator is deterministic per seed and
#   varies with it; the corpus is shaped to the spec (pem share, decoys one per positive in every family, opaque case ids, labels outside
#   the corpus); NO secret-shaped literal is in the committed tree (a toy true-shape matcher over the tree, and the pinned gitleaks when
#   GITLEAKS_BIN is set); a toy scanner that flags ONLY true shapes (built from the spec's own grammars, skipping placeholders and
#   *EXAMPLE* values) scores 100% recall and 100% precision in every family; the report is aggregate only and --reveal refuses without
#   HELDOUT_OWNER=1. MUTATIONS: a generator that drops the decoys makes the precision check RED (a flag-everything scanner reads
#   precision 50% with the decoys and 100% without); a toy that flags everything is RED on the toy-precision check; a toy that
#   flags nothing is RED on the toy-recall check; a seed-ignoring generator is RED on the seed-varies check.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the generator's shapes follow SecretBench / Meli, the toy is a spec-derived stand-in.
set -uo pipefail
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
toy() { HD="$hd" TOY="${1:-shape}" python3 -I -B "$T/toy.py" "${@:2}"; }
export HD="$hd"
row() { awk -v f="$1" '$1==f' ; }   # the table row of a family

# ---- determinism and shape --------------------------------------------------------------------------------------------------------
gen --out "$T/a" --seed 11 --n 120 >/dev/null; gen --out "$T/b" --seed 11 --n 120 >/dev/null; gen --out "$T/c" --seed 12 --n 120 >/dev/null
check "same seed gives a byte-identical corpus and labels" 0 "$(diff -r "$T/a" "$T/b" >/dev/null 2>&1; echo $?)"
check "another seed gives a different corpus" 1 "$(diff -r "$T/a" "$T/c" >/dev/null 2>&1; echo $?)"
check "another seed gives different value hashes" 1 "$(cut -f1,6 "$T/a/labels.tsv" | diff - <(cut -f1,6 "$T/c/labels.tsv") >/dev/null 2>&1; echo $?)"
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
check "the corpus holds only opaque case dirs" 0 "$(ls "$T/a/corpus" | grep -vc '^c[0-9]\{5\}$')"
check "labels sit outside the corpus the scanner sees" 0 "$(find "$T/a/corpus" -name 'labels*' | wc -l | tr -d ' ')"
check "a repeat case carries the same value in 3 files" 1 "$(gen --out "$T/r" --seed 5 --n 300 >/dev/null; for d in "$T"/r/corpus/*/; do n=$(find "$d" -type f | wc -l | tr -d ' '); [[ $n -eq 3 ]] && { echo 1; break; }; done)"
check "the carriers include html with an inline script" 1 "$(grep -rl '<script>' "$T/r/corpus" | head -1 | grep -c .)"
check "multi-line PEM blocks are generated (more than 5 lines)" 1 "$(grep -rl 'BEGIN' "$T/r/corpus" | head -1 | xargs wc -l | awk '{print ($1>5)?1:0}')"

# ---- no secret-shaped literal in the committed tree -------------------------------------------------------------------------------
treefiles() { find "$hd" -type f; echo "$root/scripts/tests/secret-heldout-selftest.sh"; }
nflag=0; while IFS= read -r f; do toy shape "$f" || nflag=$((nflag + 1)); done < <(treefiles)
check "toy true-shape matcher flags no file of the committed tree" 0 "$nflag"
check "the toy DOES flag generated corpus files (the matcher is not blind)" 1 "$(n=0; for d in $(ls -d "$T"/a/corpus/*/ | head -40); do toy shape $(find "$d" -type f) || n=$((n + 1)); done; [[ $n -gt 8 ]] && echo 1 || echo 0)"
if [[ -n "${GITLEAKS_BIN:-}" && -x "${GITLEAKS_BIN:-}" ]]; then
  check "pinned gitleaks finds nothing in the generator tree" 0 "$("$GITLEAKS_BIN" dir --no-banner --exit-code 1 --log-level error "$hd" >/dev/null 2>&1; echo $?)"
else
  echo "skip gitleaks tree scan (GITLEAKS_BIN unset; the land step runs it)"
fi

# ---- the toy scanner through measure.sh: 100% recall and 100% precision in every family -------------------------------------------
printf '#!/usr/bin/env bash\nm="$1"; shift\nTOY="$m" HD="%s" exec python3 -I -B "%s/toy.py" "$@"\n' "$hd" "$T" > "$T/toyrun.sh"
M() { bash "$hd/measure.sh" --seed 21 --n "${MN:-30}" "$@"; }
tm="$(MN=120 M bash "$T/toyrun.sh" shape 2>&1)"
check "toy shape scanner: ALL recall 100 percent" 1 "$(echo "$tm" | row ALL | grep -c '100.0% \[')"
check "toy shape scanner: no family below 100 percent recall or precision" 0 "$(echo "$tm" | grep -E '^(pem|apikey|authtoken|generic|dburl|password) ' | awk '{c=0; for(i=1;i<=NF;i++) if($i=="100.0%") c++; print c}' | grep -vc '^2$')"
check "toy shape scanner: every family row has a Wilson interval" 6 "$(echo "$tm" | grep -E '^(pem|apikey|authtoken|generic|dburl|password) ' | grep -c '\[')"
check "the report prints no case id" 0 "$(echo "$tm" | grep -c 'c[0-9]\{5\}')"
bad_toy_all="$(M false 2>&1 | row ALL)"
check "MUTANT flag-everything toy: precision reads 50 percent (RED on the toy-precision check)" 1 "$(echo "$bad_toy_all" | grep -c '50.0% \[')"
bad_toy_none="$(M true 2>&1 | row ALL)"
check "MUTANT flag-nothing toy: recall 0 percent (RED on the toy-recall check)" 1 "$(echo "$bad_toy_none" | grep -c '  0.0% \[')"

# ---- precision check, and its mutation (drop the decoys) -------------------------------------------------------------------------
prec_ok() { # a flag-everything scanner must read precision <= 55 percent: only decoys make it fall. 0 = check passes
  M false 2>&1 | row ALL | awk '{n=0; for(i=1;i<=NF;i++) if($i ~ /%$/) {n++; v=$i; sub(/%/,"",v); if(n==2) r=(v+0<=55)?0:1}} END{print r}'
}
# flag-everything must exit nonzero: `false`
check "precision check is GREEN with the decoys (flag-everything reads 50 percent)" 0 "$(prec_ok)"
check "MUTANT no-decoys generator: the precision check is RED (flag-everything reads 100 percent)" 1 "$(HELDOUT_MUTATE=nodecoys prec_ok)"
check "MUTANT no-decoys really emits no decoy" 0 "$(HELDOUT_MUTATE=nodecoys gen --out "$T/nd" --seed 1 --n 60 >/dev/null; awk -F'\t' '$3=="decoy"' "$T/nd/labels.tsv" | wc -l | tr -d ' ')"
# a generator that ignores the seed: the seed-varies check (diff of two seeds) would go RED on it
mkdir -p "$T/mut"; cp "$hd/gen.py" "$hd/spec.json" "$T/mut/"; sed -i.bak 's/rng = random.Random(seed)/rng = random.Random(0)/' "$T/mut/gen.py"
python3 -I -B "$T/mut/gen.py" --out "$T/m1" --seed 1 --n 60 >/dev/null; python3 -I -B "$T/mut/gen.py" --out "$T/m2" --seed 2 --n 60 >/dev/null
check "MUTANT seed-ignoring generator: two seeds give the same corpus (the 'another seed differs' check is RED on it)" 0 "$(diff -r "$T/m1" "$T/m2" >/dev/null 2>&1; echo $?)"
check "the mutation really changed the generator" 1 "$(cmp -s "$hd/gen.py" "$T/mut/gen.py" && echo 0 || echo 1)"

# ---- sealed: aggregate only, --reveal refuses unless HELDOUT_OWNER=1 -----------------------------------------------------------------
check "--reveal without HELDOUT_OWNER refuses (exit 3)" 3 "$(env -u HELDOUT_OWNER bash "$hd/measure.sh" --reveal --seed 1 --n 30 false >/dev/null 2>&1; echo $?)"
check "--reveal with HELDOUT_OWNER=0 refuses" 3 "$(HELDOUT_OWNER=0 bash "$hd/measure.sh" --reveal --seed 1 --n 30 false >/dev/null 2>&1; echo $?)"
check "--reveal refusal prints no case line" 0 "$(env -u HELDOUT_OWNER bash "$hd/measure.sh" --reveal --seed 1 --n 30 false 2>&1 | grep -c 'REVEAL')"
check "--reveal as owner lists the false flags" 1 "$(HELDOUT_OWNER=1 bash "$hd/measure.sh" --reveal --seed 1 --n 30 false 2>&1 | grep -c 'REVEAL FALSE-FLAG' | awk '{print ($1>0)?1:0}')"
check "score.py --reveal refuses on its own too" 3 "$(env -u HELDOUT_OWNER python3 -I -B "$hd/score.py" --reveal --labels "$T/a/labels.tsv" --flagged /dev/null >/dev/null 2>&1; echo $?)"
check "default report never says REVEAL" 0 "$(M false 2>&1 | grep -c REVEAL)"
wil() { python3 -I -B -c "
import importlib.util
s=importlib.util.spec_from_file_location('sc','$hd/score.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
lo,hi=m.wilson($1,$2);print(round(lo,3),round(hi,3))"; }
check "Wilson interval of 0 of 30" "0.0 0.114" "$(wil 0 30)"
check "Wilson interval of 30 of 30" "0.886 1.0" "$(wil 30 30)"

echo "$ok ok, $bad failed"
[[ "$bad" -eq 0 ]]
