#!/usr/bin/env bash
# selftest.sh -- proves the routing gate can fail, and that the proof is not vacuous.
#   1. unmodified copy of the real descriptions           -> check.py passes against the committed baseline
#   2. prod-ops's description rewritten to swallow prod-incident's requests -> FAIL naming
#      prod-incident and the pair prod-incident->prod-ops
#   3. mutant check.py whose verdict is forced to 0       -> the swallow case is NOT red any more, which is
#      exactly what step 2's assertion would catch: proves the assertion bites
#   4. no baseline / no items                             -> exit 2, never a pass
# Hermetic: python3 + bash only, scratch under mktemp, nothing written to the tree.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/routing-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok_()  { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
bad_() { printf '  BAD  %s\n       %s\n' "$1" "$2"; bad=$((bad + 1)); }
py() { python3 -I -B "$@"; }

mkdir "$tmp/skills" "$tmp/mut"
for d in "$root"/prod-*/; do
  n="$(basename "$d")"; [[ -f "$d/SKILL.md" ]] || continue
  mkdir "$tmp/skills/$n"; cp "$d/SKILL.md" "$tmp/skills/$n/SKILL.md"
done
[[ -d "$tmp/skills/prod-ops" && -d "$tmp/skills/prod-incident" ]] || { echo "routing selftest: skills not found under $root" >&2; exit 2; }
check="$here/check.py"; items="$here/items.jsonl"; base="$here/baseline.json"
run() { py "$1" --skills-dir "$2" --items "$items" --baseline "$base" 2>&1; }

out="$(run "$check" "$tmp/skills")"; rc=$?
if [[ $rc -eq 0 ]]; then ok_ "real descriptions pass against the committed baseline"
else bad_ "real descriptions pass against the committed baseline" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-300)"; fi

# swallow: append prod-incident's own description, twice, to prod-ops's description
py - "$tmp/skills" <<'PY'
import re, sys
d = sys.argv[1]
def desc(n):
    t = open(f"{d}/{n}/SKILL.md").read()
    m = re.search(r"^description: >\n((?:[ \t]+.*\n)+)", t, re.M)
    return " ".join(x.strip() for x in m.group(1).splitlines())
swallow = " ".join([desc("prod-incident")] * 2)
t = open(f"{d}/prod-ops/SKILL.md").read()
t2 = re.sub(r"^(description: >\n(?:[ \t]+.*\n)+)", lambda m: m.group(1) + "  " + swallow + "\n", t, count=1, flags=re.M)
assert t2 != t
open(f"{d}/prod-ops/SKILL.md", "w").write(t2)
PY
out="$(run "$check" "$tmp/skills")"; rc=$?
if [[ $rc -eq 1 && "$out" == *"recall of prod-incident"* && "$out" == *"prod-incident->prod-ops"* ]]; then
  ok_ "swallowed neighbour: gate fails naming prod-incident and the pair prod-incident->prod-ops"
else bad_ "swallowed neighbour is caught" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-400)"; fi

# mutation: the verdict of the gate forced to pass.  The swallow case must then NOT fail; if it still
# fails, the mutation did not hit the gate and step 2's assertion would be vacuous.
sed 's/^        return 1$/        return 0/' "$check" > "$tmp/mut/check.py"
cp "$here/score.py" "$tmp/mut/score.py"
if cmp -s "$check" "$tmp/mut/check.py"; then bad_ "mutant is a real change" "sed did not alter check.py (the gate line moved)"
else
  out="$(run "$tmp/mut/check.py" "$tmp/skills")"; rc=$?
  if [[ $rc -eq 0 ]]; then ok_ "always-pass mutant lets the swallow through (so the swallow assertion above is non-vacuous)"
  else bad_ "always-pass mutant lets the swallow through" "rc=$rc: mutation missed the gate"; fi
fi

# cannot run -> exit 2, not 0
py "$check" --skills-dir "$tmp/skills" --items "$items" --baseline "$tmp/none.json" >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok_ "missing baseline exits 2" || bad_ "missing baseline exits 2" "rc=$rc"
mkdir "$tmp/empty"
py "$check" --skills-dir "$tmp/empty" --items "$items" --baseline "$base" >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok_ "no skills exits 2" || bad_ "no skills exits 2" "rc=$rc"

# held-out output carries numbers only: no item text of a held-out item may appear in the scorer output
txt="$(py "$here/score.py")"; leak=0
while IFS= read -r line; do [[ -n "$line" && "$txt" == *"$line"* ]] && leak=1; done < <(py - "$items" <<'PY'
import json, sys
for l in open(sys.argv[1]):
    o = json.loads(l)
    if o["split"] == "heldout": print(o["request"][:30])
PY
)
[[ $leak -eq 0 ]] && ok_ "held-out request text never printed" || bad_ "held-out request text never printed" "a held-out request appeared in score.py output"

echo "routing selftest: $pass ok, $bad bad"
[[ $bad -eq 0 ]]
