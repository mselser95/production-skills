#!/usr/bin/env bash
# live-selftest.sh -- proves live.py (the live trigger eval) does what its contract says, with a FAKE model
# (a script that answers from a table; no network, no spend).  Cases:
#   1. metrics math: per-skill recall/precision, under- and over-trigger rates pinned to hand-computed values
#   2. cache: a second run makes ZERO model calls; a changed description makes calls again
#   3. cap: --max-calls below the need is refused (exit 3) with ZERO calls; the estimate prints first
#   4. split sealing: heldout refused without --heldout (exit 2, zero calls); with it, numbers only
#   5. mutants: a wrong under-trigger metric and an unsealed split must each turn a case above RED
# Hermetic: python3 + bash, scratch under mktemp, nothing written to the tree.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/live-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok_()  { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
bad_() { printf '  BAD  %s\n       %s\n' "$1" "$2"; bad=$((bad + 1)); }

mkdir -p "$tmp/skills" "$tmp/lib"
cp "$here/live.py" "$here/score.py" "$tmp/lib/"
for n in a b c; do
  mkdir "$tmp/skills/prod-$n"
  printf -- '---\nname: prod-%s\ndescription: skill %s handles the %s work\n---\nbody\n' "$n" "$n" "$n" > "$tmp/skills/prod-$n/SKILL.md"
done
it() { printf '{"id":"%s","request":"%s","expected":"%s","alternates":[%s],"split":"%s","lang":"en","confuses":null}\n' "$1" "$2" "$3" "$4" "$5"; }
{
  it d1 "alpha one" prod-a "" dev;  it d2 "alpha two" prod-a "" dev
  it d3 "bravo one" prod-b "" dev;  it d4 "bravo two" prod-b "" dev
  it d5 "weather one" none "" dev;  it d6 "weather two" none "" dev
  it d7 "charlie one" prod-c '"prod-b"' dev
  it h1 "secret held out text" prod-a "" heldout
} > "$tmp/items.jsonl"
cat > "$tmp/table.json" <<'T'
{"alpha one":"prod-a","alpha two":"none","bravo one":"prod-a","bravo two":"prod-b",
 "weather one":"prod-c","weather two":"none","charlie one":"I would use prod-b.","secret held out text":"prod-a"}
T
cat > "$tmp/fake.py" <<'F'
import json, os, re, sys
p = sys.stdin.read()
q = re.search(r"<message>\n(.*)\n</message>", p, re.S).group(1)
with open(os.environ["FAKE_CALLS"], "a") as f:
    f.write(q + "\n")
print(json.load(open(os.environ["FAKE_TABLE"]))[q])
F
export FAKE_CALLS="$tmp/calls" FAKE_TABLE="$tmp/table.json"
: > "$tmp/calls"
run() { # lib-dir, extra args...
  local lib="$1"; shift
  python3 -I -B "$lib/live.py" --skills-dir "$tmp/skills" --items "$tmp/items.jsonl" --cache-dir "$tmp/cache" \
    --model-cmd "python3 -I -B $tmp/fake.py" --workers 1 "$@" 2>&1
}
ncalls() { wc -l < "$tmp/calls" | tr -d ' '; }

# 1 + 2: first run, metrics pinned
out="$(run "$tmp/lib" --tsv "$tmp/r.tsv")"; rc=$?
[[ $rc -eq 0 && "$(ncalls)" == 7 ]] && ok_ "first dev run makes 7 calls, exit 0" || bad_ "first run" "rc=$rc calls=$(ncalls)"
grep -q "under-trigger 2/5 = 0.400 (answered none 1, another skill 1); over-trigger 1/2 = 0.500" <<<"$out" \
  && ok_ "under/over-trigger rates match hand computation (0.400 / 0.500)" || bad_ "rates" "$(grep under-trigger <<<"$out")"
row() { awk -F'\t' -v s="$1" '$1=="skill" && $2==s {print $3,$4,$5,$6,$7,$8}' "$tmp/r.tsv"; }
[[ "$(row prod-a)" == "2 1 2 1 0.500 0.500" ]] && ok_ "prod-a n/tp/pred/right/recall/precision" || bad_ "prod-a" "$(row prod-a)"
[[ "$(row prod-b)" == "2 1 2 2 0.500 1.000" ]] && ok_ "prod-b (alternate counts as right, prose answer parsed)" || bad_ "prod-b" "$(row prod-b)"
[[ "$(row prod-c)" == "1 1 1 0 1.000 0.000" ]] && ok_ "prod-c (recall via alternate, precision 0 on the over-trigger)" || bad_ "prod-c" "$(row prod-c)"
grep -q "live_top1=0.571" <<<"$out" && ok_ "top1 4/7" || bad_ "top1" "$(grep top1 <<<"$out")"
out="$(run "$tmp/lib")"; rc=$?
[[ $rc -eq 0 && "$(ncalls)" == 7 ]] && ok_ "second run: cache hit, zero new calls" || bad_ "cache" "rc=$rc calls=$(ncalls)"
sed -i.bak 's/handles the a work/handles the a and aa work/' "$tmp/skills/prod-a/SKILL.md"
out="$(run "$tmp/lib")"
[[ "$(ncalls)" == 14 ]] && ok_ "a changed description invalidates the cache (7 more calls)" || bad_ "cache key" "calls=$(ncalls)"
mv "$tmp/skills/prod-a/SKILL.md.bak" "$tmp/skills/prod-a/SKILL.md"

# 3: cap
rm -rf "$tmp/cache"; : > "$tmp/calls"
out="$(run "$tmp/lib" --max-calls 3)"; rc=$?
[[ $rc -eq 3 && "$(ncalls)" == 0 ]] && grep -q "estimated_usd=" <<<"$out" && ok_ "cap: refused (exit 3), estimate printed, zero calls" || bad_ "cap" "rc=$rc calls=$(ncalls)"
out="$(run "$tmp/lib" --max-usd 0.0000001)"; rc=$?
[[ $rc -eq 3 && "$(ncalls)" == 0 ]] && ok_ "usd cap: refused when the estimate exceeds --max-usd" || bad_ "usd cap" "rc=$rc calls=$(ncalls)"

# 4: sealing
out="$(run "$tmp/lib" --split heldout)"; rc=$?
[[ $rc -eq 2 && "$(ncalls)" == 0 ]] && ok_ "heldout refused without --heldout, zero calls" || bad_ "seal" "rc=$rc calls=$(ncalls)"
out="$(run "$tmp/lib" --split heldout --heldout --tsv "$tmp/h.tsv")"; rc=$?
if [[ $rc -eq 0 && "$(ncalls)" == 1 ]] && ! grep -q "h1\|secret" <<<"$out" && ! grep -q "h1\|secret" "$tmp/h.tsv"; then
  ok_ "heldout with --heldout runs, prints and records no item id or text"
else bad_ "heldout run" "rc=$rc calls=$(ncalls)"; fi

# 5: mutants
mkdir "$tmp/m1" "$tmp/m2"; cp "$tmp/lib/"*.py "$tmp/m1/"; cp "$tmp/lib/"*.py "$tmp/m2/"
sed -i.bak 's/under_none = sum(1 for r in trig if r\[2\] in ("none", "unparsed"))/under_none = 0/' "$tmp/m1/live.py"
cmp -s "$tmp/m1/live.py" "$tmp/lib/live.py" && bad_ "mutant 1 did not apply" "sed pattern stale"
rm -rf "$tmp/cache"; out="$(run "$tmp/m1")"
grep -q "under-trigger 2/5 = 0.400" <<<"$out" && bad_ "mutant: under-trigger metric dropped none-answers" "case 1 stayed green" \
  || ok_ "mutant: under-trigger metric without none-answers goes RED"
sed -i.bak 's/if a.split == "heldout" and not a.heldout:/if False:/' "$tmp/m2/live.py"
cmp -s "$tmp/m2/live.py" "$tmp/lib/live.py" && bad_ "mutant 2 did not apply" "sed pattern stale"
rm -rf "$tmp/cache"; : > "$tmp/calls"; run "$tmp/m2" --split heldout >/dev/null; rc=$?
[[ $rc -eq 2 ]] && bad_ "mutant: unsealed split" "still refused" || ok_ "mutant: unsealed held-out split goes RED"

printf 'live-selftest: %d passed, %d failed\n' "$pass" "$bad"
[[ $bad -eq 0 ]]
