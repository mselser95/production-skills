#!/usr/bin/env bash
# selftest-budget-selftest.sh -- selftest of scripts/selftest-budget.sh: a green control, then ONE mutant per check, each asserted
# applied (the mutated input differs from the control) and RED with the exact message.
# provenance: candidate; ttl: 2027-03-03
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
gate="$root/scripts/selftest-budget.sh"
t=$(mktemp -d "${TMPDIR:-/tmp}/budget-selftest.XXXXXX") || exit 2
trap 'rm -rf "$t"' EXIT
ok=0; fail=0
say() { fail=$((fail+1)); echo "FAIL $1"; }
mline() { printf 'v3\tselftest:%s\tx\tx\t%s\tx\tx\tx\tx\tr\tx\tx\tx\tx\n' "$1" "$2"; }
printf '# w\na\t15\nb\t16\nc\t3\n' > "$t/w"
printf '# l\nb\t2027-01-10\tsplit\n' > "$t/l"
printf 'a\nb\nc\n' > "$t/s"
printf '# base\nb\t2027-02-03\tsplit\n' > "$t/base"
{ mline a 1000; mline b 16000; mline c 2000; } > "$t/m"
run() { bash "$gate" --today 2026-12-05 --suites "$t/s" "$@"; }
# expect NAME RC MESSAGE -- args : exact equality on rc and the whole output
expect() { local n="$1" wrc="$2" wm="$3"; shift 4; local o rc; o=$(run "$@" 2>&1); rc=$?
  if [[ "$rc" == "$wrc" && "$o" == "$wm" ]]; then ok=$((ok+1)); else say "$n: rc=$rc want $wrc; out: [$o] want: [$wm]"; fi; }
# mutate NAME FILE SED-EXPR : copy control FILE to $t/NAME.<kind>, apply the edit, assert it changed
mutate() { cp "$t/$2" "$t/$1.$2"; sed -i.bak "$3" "$t/$1.$2"; rm -f "$t/$1.$2.bak"
  if cmp -s "$t/$2" "$t/$1.$2"; then say "$1: mutation did not apply"; fi; }
G="selftest-budget: ok (3 suites, 1 in the ledger)"
expect control 0 "$G" -- --measured "$t/m" --base-ledger "$t/base" "$t/w" "$t/l"
# 1 over budget, no ledger row
printf '# l\n' > "$t/l0"; cmp -s "$t/l" "$t/l0" && say "over-budget: not applied"
expect over-budget 1 "selftest-budget: OVER BUDGET: b weighs 16 s (limit 15) and is not in the ledger" -- "$t/w" "$t/l0"
# 2 stale ledger row (suite weighs 15 or less) and a row with no weight row
mutate stale l 's/^b\t/a\t/'
expect stale 1 "selftest-budget: OVER BUDGET: b weighs 16 s (limit 15) and is not in the ledger
selftest-budget: STALE LEDGER: a now weighs 15 s (15 or less): remove its row" -- "$t/w" "$t/stale.l"
mutate noweight l 's/^b\t/gone\t/'
expect no-weight-row 1 "selftest-budget: OVER BUDGET: b weighs 16 s (limit 15) and is not in the ledger
selftest-budget: STALE LEDGER: gone has no weight row" -- "$t/w" "$t/noweight.l"
# 3 empty weights, missing and unknown rows
printf '# w\n' > "$t/we"
expect empty 1 "selftest-budget: EMPTY WEIGHTS: no suite has a weight row
selftest-budget: MISSING WEIGHT ROW: a
selftest-budget: MISSING WEIGHT ROW: b
selftest-budget: MISSING WEIGHT ROW: c
selftest-budget: STALE LEDGER: b has no weight row" -- "$t/we" "$t/l"
mutate missing w '/^c\t/d'
expect missing-row 1 "selftest-budget: MISSING WEIGHT ROW: c" -- "$t/missing.w" "$t/l"
mutate unknown w 's/^c\t/zz\t/'
expect unknown-row 1 "selftest-budget: MISSING WEIGHT ROW: c
selftest-budget: UNKNOWN SUITE: zz has a weight row and is not a suite" -- "$t/unknown.w" "$t/l"
# 4 duplicate weight row, malformed weight, malformed ledger: exit 2
mutate dupw w 's/^c\t3/a\t3/'
expect dup-weight 2 "selftest-budget: malformed: $t/dupw.w:4: duplicate weight row a" -- "$t/dupw.w" "$t/l"
mutate badw w 's/^c\t3/c\tx/'
expect bad-weight 2 "selftest-budget: malformed: $t/badw.w:4: want suite<TAB>seconds" -- "$t/badw.w" "$t/l"
cp "$t/l" "$t/dupl.l"
printf 'b\t2027-01-11\tsplit\n' >> "$t/dupl.l"; cmp -s "$t/l" "$t/dupl.l" && say 'dup-ledger: not applied'
expect dup-ledger 2 "selftest-budget: malformed: $t/dupl.l: duplicate b" -- "$t/w" "$t/dupl.l"
mutate baddate l 's/2027-01-10/soon/'
expect bad-date 2 "selftest-budget: malformed: $t/baddate.l: want suite<TAB>YYYY-MM-DD<TAB>plan: b	soon	split" -- "$t/w" "$t/baddate.l"
# 5 expiry: past and more than 60 days ahead (2027-02-03 is the last allowed day)
mutate expired l 's/2027-01-10/2026-12-04/'
expect expired 1 "selftest-budget: EXPIRED: b ledger date 2026-12-04 is before 2026-12-05" -- "$t/w" "$t/expired.l"
mutate far l 's/2027-01-10/2027-02-04/'
expect too-far 1 "selftest-budget: DATE TOO FAR: b ledger date 2027-02-04 is more than 60 days after 2026-12-05" -- "$t/w" "$t/far.l"
mutate edge l 's/2027-01-10/2027-02-03/'
expect last-allowed-day 0 "$G" -- "$t/w" "$t/edge.l"
# 6 growing ledger (any row absent from the base ledger FAILS)
cp "$t/l" "$t/grow.l"; printf 'c\t2027-01-10\tsplit\n' >> "$t/grow.l"; cmp -s "$t/l" "$t/grow.l" && say 'grow: not applied'
expect ledger-grew 1 "selftest-budget: STALE LEDGER: c now weighs 3 s (15 or less): remove its row
selftest-budget: LEDGER GREW: c is not in the base ledger (a new heavy suite needs a split, not a waiver)" -- --base-ledger "$t/base" "$t/w" "$t/grow.l"
# 7 measured: over 15 s with no row, and over 2x the weight
mutate m15 m 's/^\(v3\tselftest:a\t[^\t]*\t[^\t]*\t\)1000/\116000/'
expect measured-over-budget 1 "selftest-budget: MEASURED OVER BUDGET: a took 16000 ms (limit 15000) and is not in the ledger" -- --measured "$t/m15.m" "$t/w" "$t/l"
mutate m2x m 's/\t2000\t/\t8000\t/'
expect weight-is-a-lie 1 "selftest-budget: WEIGHT IS A LIE: c took 8000 ms, over 2x its weight of 3 s and at least 5 s above it" -- --measured "$t/m2x.m" "$t/w" "$t/l"
# the absolute floor: 1 s weighted measured 2.5 s ok; 10 s weighted measured 40 s FAIL; 4 s weighted measured 8.5 s ok (over 2x, under +5)
printf '# w\nx\t1\ny\t10\nz\t4\n' > "$t/w2"; printf 'x\ny\nz\n' > "$t/s2"; printf '# l\n' > "$t/l2"
{ mline x 2500; mline y 10000; mline z 8500; } > "$t/m3"
run2() { bash "$gate" --today 2026-12-05 --suites "$t/s2" --measured "$1" "$t/w2" "$t/l2" 2>&1; }
o=$(run2 "$t/m3"); [[ "$o" == "selftest-budget: ok (3 suites, 0 in the ledger)" ]] && ok=$((ok+1)) || say "floor-noise-ok: [$o]"
{ mline x 2500; mline y 40000; mline z 8500; } > "$t/m4"
o=$(run2 "$t/m4"); [[ "$o" == "selftest-budget: MEASURED OVER BUDGET: y took 40000 ms (limit 15000) and is not in the ledger
selftest-budget: WEIGHT IS A LIE: y took 40000 ms, over 2x its weight of 10 s and at least 5 s above it" ]] && ok=$((ok+1)) || say "floor-real-lie: [$o]"
# mutant: the floor removed turns the 1 s -> 2.5 s case RED
mkdir -p "$t/nofloor/scripts"; sed 's/ \&\& ms\[s\] >= 1000 \* (w\[s\] + 5)//' "$gate" > "$t/nofloor/scripts/selftest-budget.sh"
cmp -s "$gate" "$t/nofloor/scripts/selftest-budget.sh" && say "no-floor: mutation did not apply"
o=$(bash "$t/nofloor/scripts/selftest-budget.sh" --today 2026-12-05 --suites "$t/s2" --measured "$t/m3" "$t/w2" "$t/l2" 2>&1)
[[ "$o" == "selftest-budget: WEIGHT IS A LIE: x took 2500 ms, over 2x its weight of 1 s and at least 5 s above it
selftest-budget: WEIGHT IS A LIE: z took 8500 ms, over 2x its weight of 4 s and at least 5 s above it" ]] && ok=$((ok+1)) || say "no-floor-red: [$o]"

# usage
expect usage 2 "selftest-budget: usage: selftest-budget.sh [--ci] [--bootstrap] [--measured F] [--cache-hits F] [--base-weights F] [--base-ledger F] [--suites F] [--today D] [WEIGHTS LEDGER]" -- onlyone
expect missing-file 2 "selftest-budget: missing file: $t/none" -- "$t/w" "$t/none"
# the committed tree, on the REAL weights and ledger and the real suite list (no patched copy)
o=$(bash "$gate" 2>&1); rc=$?
if [[ "$rc" == 0 && "$o" == "selftest-budget: ok ("* ]]; then ok=$((ok+1)); else say "real-tree: rc=$rc [$o]"; fi
# --- new rules: each case exact, each with ONE mutant of the gate (asserted applied) that must NOT give the same answer
# mutgate NAME SED : a copy of the gate with one rule broken, at $t/mut/NAME/scripts/selftest-budget.sh
mutgate() { mkdir -p "$t/mut/$1/scripts"; sed "$2" "$gate" > "$t/mut/$1/scripts/selftest-budget.sh"
  if cmp -s "$gate" "$t/mut/$1/scripts/selftest-budget.sh"; then say "$1: gate mutation did not apply"; fi; }
# redmut NAME WANT-OUTPUT args... : the mutant gate run with the same args must differ from WANT-OUTPUT
redmut() { local n="$1" want="$2"; shift 2; local o; o=$(bash "$t/mut/$n/scripts/selftest-budget.sh" "$@" 2>&1)
  if [[ "$o" != "$want" ]]; then ok=$((ok+1)); else say "$n: the mutant still answers [$o]"; fi; }
# measured: zero parsed lines (another format), a listed suite with no measurement
sed 's/^v3/v4/' "$t/m" > "$t/m.v4"; cmp -s "$t/m" "$t/m.v4" && say "v4: not applied"
W="selftest-budget: malformed: $t/m.v4: no v3 selftest line parsed (want 14 tab columns, v3, selftest:<suite>, ms in column 5)"
expect measured-v4 2 "$W" -- --measured "$t/m.v4" "$t/w" "$t/l"
mutgate nozero 's/nm == 0 \&\& nh == 0) bad(/0) bad(/'
redmut nozero "$W" --today 2026-12-05 --suites "$t/s" --measured "$t/m.v4" "$t/w" "$t/l"
grep -v 'selftest:c' "$t/m" > "$t/m.nc"; cmp -s "$t/m" "$t/m.nc" && say "nc: not applied"
W="selftest-budget: malformed: $t/m.nc: no measurement for suite c"
expect measured-missing-suite 2 "$W" -- --measured "$t/m.nc" "$t/w" "$t/l"
mutgate nomiss 's/if (!(sorder\[i\] in ms) \&\& !(sorder\[i\] in hit)) bad(/if (0) bad(/'
redmut nomiss "$W" --today 2026-12-05 --suites "$t/s" --measured "$t/m.nc" "$t/w" "$t/l"
# an expiry may only stay or move earlier than the base's
printf '# base\nb\t2027-01-09\tsplit\n' > "$t/base.e"; cmp -s "$t/base" "$t/base.e" && say "base.e: not applied"
W="selftest-budget: LEDGER EXTENDED: b expiry 2027-01-10 is later than the base ledger expiry 2027-01-09"
expect ledger-extended 1 "$W" -- --base-ledger "$t/base.e" "$t/w" "$t/l"
mutgate noext 's/led\[s\] > bd\[s\]/0/'
redmut noext "$W" --today 2026-12-05 --suites "$t/s" --base-ledger "$t/base.e" "$t/w" "$t/l"
# impossible dates are malformed (a ledger date and --today)
mutate feb31 l 's/2027-01-10/2027-02-31/'
W="selftest-budget: malformed: $t/feb31.l: want suite<TAB>YYYY-MM-DD<TAB>plan: b	2027-02-31	split"
expect impossible-date 2 "$W" -- "$t/w" "$t/feb31.l"
mutgate nodim 's/if (d > lim) return -1/if (0) return -1/'
redmut nodim "$W" --today 2026-12-05 --suites "$t/s" "$t/w" "$t/feb31.l"
W="selftest-budget: malformed: --today 2027-02-30 is not a real date"
expect impossible-today 2 "$W" -- --today 2027-02-30 "$t/w" "$t/l"
mutgate notoday 's/if (td < 0) { bad(/if (0) { bad(/'
redmut notoday "$W" --suites "$t/s" --today 2027-02-30 "$t/w" "$t/l"
# --ci: alone it is the strict mode; each refusal is exit 2 and has a mutant
printf "# h\n" > "$t/h0"; cp "$t/w2" "$t/bw2"
cp "$t/l2" "$t/lb"
cia() { bash "$gate" --ci --cache-hits "$t/h0" --base-weights "$t/bw2" --suites "$t/s2" --measured "$t/m3" --base-ledger "$t/lb" "$@" "$t/w2" "$t/l2" 2>&1; }
o=$(cia); [[ "$o" == "selftest-budget: ok (3 suites, 0 in the ledger)" ]] && ok=$((ok+1)) || say "ci-control: [$o]"
W="selftest-budget: --ci refuses --today (CI uses the real date)"
o=$(cia --today 2026-12-05); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "ci-today: rc=$rc [$o]"
mutgate cit 's/\[\[ "$today_set" == 0 \]\] ||/true ||/'
o=$(bash "$t/mut/cit/scripts/selftest-budget.sh" --ci --today 2026-12-05 --suites "$t/s2" --measured "$t/m3" --base-ledger "$t/lb" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "cit: still refuses"
for k in measured base suites hits bweights; do
  case "$k" in
    measured) A=(--suites "$t/s2" --base-ledger "$t/lb" --cache-hits "$t/h0" --base-weights "$t/bw2"); R="--measured"; V=measured;;
    base) A=(--suites "$t/s2" --measured "$t/m3" --cache-hits "$t/h0" --base-weights "$t/bw2"); R="--base-ledger"; V=base;;
    suites) A=(--measured "$t/m3" --base-ledger "$t/lb" --cache-hits "$t/h0" --base-weights "$t/bw2"); R="--suites"; V=suites;;
    hits) A=(--suites "$t/s2" --measured "$t/m3" --base-ledger "$t/lb" --base-weights "$t/bw2"); R="--cache-hits"; V=hits;;
    bweights) A=(--suites "$t/s2" --measured "$t/m3" --base-ledger "$t/lb" --cache-hits "$t/h0"); R="--base-weights"; V=bweights;;
  esac
  W="selftest-budget: --ci requires $R"
  o=$(bash "$gate" --ci "${A[@]}" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "ci-no-$k: rc=$rc [$o]"
  mutgate "cir$k" "s/\\[\\[ -n \"\\\$$V\" \\]\\] || { echo \"selftest-budget: --ci requires/true || { echo \"selftest-budget: --ci requires/"
  o=$(bash "$t/mut/cir$k/scripts/selftest-budget.sh" --ci "${A[@]}" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "cir$k: still refuses"
done
# --cache-hits: a hit suite did not run (no measurement needed), but keeps its weight/ledger checks
grep -v 'selftest:y' "$t/m3" > "$t/m5"; cmp -s "$t/m3" "$t/m5" && say "m5: not applied"
printf 'v1\ty\tkey123456789\t77\tci\n' > "$t/h1"
printf 'v1\ty\n' > "$t/hbad"
base2=(--today 2026-12-05 --suites "$t/s2" --base-ledger "$t/lb")
o=$(bash "$gate" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/h1" "$t/w2" "$t/l2" 2>&1); [[ "$o" == "selftest-budget: ok (3 suites, 0 in the ledger)" ]] && ok=$((ok+1)) || say "hit-control: [$o]"
W="selftest-budget: malformed: $t/m5: no measurement for suite y"
o=$(bash "$gate" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/h0" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "neither-measured-nor-hit: rc=$rc [$o]"
mutgate nohit 's/ \&\& !(sorder\[i\] in hit)) bad(/) bad(/'
o=$(bash "$t/mut/nohit/scripts/selftest-budget.sh" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/h1" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "selftest-budget: ok (3 suites, 0 in the ledger)" ]] && ok=$((ok+1)) || say "nohit: the exemption still works"
W="selftest-budget: malformed: $t/h1: y is both measured and a cache hit"
o=$(bash "$gate" "${base2[@]}" --measured "$t/m3" --cache-hits "$t/h1" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "both: rc=$rc [$o]"
mutgate noboth 's/if (h in ms) bad(/if (0) bad(/'
o=$(bash "$t/mut/noboth/scripts/selftest-budget.sh" "${base2[@]}" --measured "$t/m3" --cache-hits "$t/h1" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "noboth: still refuses"
W="selftest-budget: malformed: $t/hbad: want v1<TAB>suite<TAB>key<TAB>run<TAB>mode: v1	y
selftest-budget: malformed: $t/m5: no measurement for suite y"
o=$(bash "$gate" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/hbad" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "hit-malformed: rc=$rc [$o]"
mutgate nohbad 's/if (n != 5 || f\[1\] != "v1"/if (0 \&\& n != 5 || f[1] != "v1"/'
o=$(bash "$t/mut/nohbad/scripts/selftest-budget.sh" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/hbad" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nohbad: still refuses"
# a hit suite weighing over 15 s with no ledger row is still OVER BUDGET
printf '# w\nx\t1\ny\t16\nz\t4\n' > "$t/w3"
W="selftest-budget: OVER BUDGET: y weighs 16 s (limit 15) and is not in the ledger"
o=$(bash "$gate" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/h1" "$t/w3" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 1 && "$o" == "$W" ]] && ok=$((ok+1)) || say "hit-weight: rc=$rc [$o]"
mutgate hitskip 's/if (w\[s\] > 15) {/if (w[s] > 15 \&\& !(s in hit)) {/'
o=$(bash "$t/mut/hitskip/scripts/selftest-budget.sh" "${base2[@]}" --measured "$t/m5" --cache-hits "$t/h1" "$t/w3" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "hitskip: still checked"
# --base-weights: a cache-hit suite must be measured when its weight went DOWN or it is new
printf '# bw\nx\t1\ny\t40\nz\t4\n' > "$t/bwhi"; printf '# bw\nx\t1\ny\t5\nz\t4\n' > "$t/bwlo"; printf '# bw\nx\t1\nz\t4\n' > "$t/bwnew"; printf '# bw\n' > "$t/bwempty"
c3=(--today 2026-12-05 --suites "$t/s2" --base-ledger "$t/lb" --cache-hits "$t/h1")
W="selftest-budget: WEIGHT LOWERED WITHOUT A MEASUREMENT: y 40→10 s"
o=$(bash "$gate" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwhi" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 1 && "$o" == "$W" ]] && ok=$((ok+1)) || say "lowered-hit: rc=$rc [$o]"
mutgate nolow 's/if (w\[s\] < bw\[s\]) {/if (0) {/'
o=$(bash "$t/mut/nolow/scripts/selftest-budget.sh" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwhi" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nolow: still refuses"
G="selftest-budget: ok (3 suites, 0 in the ledger)"
o=$(bash "$gate" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwlo" "$t/w2" "$t/l2" 2>&1); [[ "$o" == "$G" ]] && ok=$((ok+1)) || say "raised-hit-ok: [$o]"
o=$(bash "$gate" --today 2026-12-05 --suites "$t/s2" --base-ledger "$t/lb" --measured "$t/m3" --base-weights "$t/bwhi" "$t/w2" "$t/l2" 2>&1); [[ "$o" == "$G" ]] && ok=$((ok+1)) || say "lowered-measured-ok: [$o]"
W="selftest-budget: NEW SUITE WITHOUT A MEASUREMENT: y is a cache hit and absent from the base weights"
o=$(bash "$gate" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwnew" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 1 && "$o" == "$W" ]] && ok=$((ok+1)) || say "new-hit: rc=$rc [$o]"
mutgate nonew 's/else if (!(nbw == 0 \&\& bootstrap == 1)) {/else if (0) {/'
o=$(bash "$t/mut/nonew/scripts/selftest-budget.sh" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwnew" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nonew: still refuses"
# an empty base weights is the first landing: refused without --bootstrap, allowed with it
W="selftest-budget: NEW SUITE WITHOUT A MEASUREMENT: y is a cache hit and absent from the base weights"
o=$(bash "$gate" "${c3[@]}" --measured "$t/m5" --base-weights "$t/bwempty" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 1 && "$o" == "$W" ]] && ok=$((ok+1)) || say "empty-bw-refused: rc=$rc [$o]"
o=$(bash "$gate" "${c3[@]}" --bootstrap --measured "$t/m5" --base-weights "$t/bwempty" "$t/w2" "$t/l2" 2>&1); [[ "$o" == "$G" ]] && ok=$((ok+1)) || say "empty-bw-bootstrap: [$o]"
mutgate nobsw 's/nbw == 0 \&\& bootstrap == 1/nbw == 0 \&\& bootstrap == 7/'
o=$(bash "$t/mut/nobsw/scripts/selftest-budget.sh" "${c3[@]}" --bootstrap --measured "$t/m5" --base-weights "$t/bwempty" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$G" ]] && ok=$((ok+1)) || say "nobsw: bootstrap still allowed"
# base files: a duplicate row (the last would win) and a base that is the same file as the current one: exit 2
cp "$t/bw2" "$t/bwdup"; printf 'x\t1\n' >> "$t/bwdup"; cmp -s "$t/bw2" "$t/bwdup" && say "bwdup: not applied"
W="selftest-budget: malformed: $t/bwdup: duplicate x"
d3=(--today 2026-12-05 --suites "$t/s2")
o=$(bash "$gate" "${d3[@]}" --base-weights "$t/bwdup" "$t/w2" "$t/l2" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "dup-base-weights: rc=$rc [$o]"
mutgate nodbw 's/if (f\[1\] in bw) {/if (0) {/'
o=$(bash "$t/mut/nodbw/scripts/selftest-budget.sh" "${d3[@]}" --base-weights "$t/bwdup" "$t/w2" "$t/l2" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nodbw: still refuses"
cp "$t/base" "$t/based"; printf 'b\t2027-02-03\tsplit\n' >> "$t/based"; cmp -s "$t/base" "$t/based" && say "based: not applied"
W="selftest-budget: malformed: $t/based: duplicate b"
o=$(bash "$gate" --today 2026-12-05 --suites "$t/s" --base-ledger "$t/based" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "dup-base-ledger: rc=$rc [$o]"
mutgate nodbl 's/if (f\[1\] in inbase) {/if (0) {/'
o=$(bash "$t/mut/nodbl/scripts/selftest-budget.sh" --today 2026-12-05 --suites "$t/s" --base-ledger "$t/based" "$t/w" "$t/l" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nodbl: still refuses"
W="selftest-budget: base and current are the same file: $t/l"
o=$(bash "$gate" --today 2026-12-05 --suites "$t/s" --base-ledger "$t/l" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "same-ledger: rc=$rc [$o]"
mutgate nosl 's#"$base" -ef "$ledger"#"$base" -ef "/nonexistent"#'
o=$(bash "$t/mut/nosl/scripts/selftest-budget.sh" --today 2026-12-05 --suites "$t/s" --base-ledger "$t/l" "$t/w" "$t/l" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nosl: still refuses"
W="selftest-budget: base and current are the same file: $t/w"
o=$(bash "$gate" --today 2026-12-05 --suites "$t/s" --base-weights "$t/w" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "same-weights: rc=$rc [$o]"
mutgate nosw 's#"$bweights" -ef "$weights"#"$bweights" -ef "/nonexistent"#'
o=$(bash "$t/mut/nosw/scripts/selftest-budget.sh" --today 2026-12-05 --suites "$t/s" --base-weights "$t/w" "$t/w" "$t/l" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nosw: still refuses"
# --bootstrap: the first landing, an EMPTY base ledger, every row allowed as new; without it every row GREW
W="selftest-budget: BOOTSTRAP: b allowed as new (empty base ledger)
selftest-budget: ok (3 suites, 1 in the ledger)"
b0=(--today 2026-12-05 --suites "$t/s")
o=$(bash "$gate" "${b0[@]}" --bootstrap --base-ledger "$t/lb" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 0 && "$o" == "$W" ]] && ok=$((ok+1)) || say "bootstrap: rc=$rc [$o]"
W="selftest-budget: LEDGER GREW: b is not in the base ledger (a new heavy suite needs a split, not a waiver)"
o=$(bash "$gate" "${b0[@]}" --base-ledger "$t/lb" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 1 && "$o" == "$W" ]] && ok=$((ok+1)) || say "empty-base-grew: rc=$rc [$o]"
mutgate nobs 's/ \&\& bootstrap == 1) print/ \&\& bootstrap == 7) print/'
o=$(bash "$t/mut/nobs/scripts/selftest-budget.sh" "${b0[@]}" --bootstrap --base-ledger "$t/lb" "$t/w" "$t/l" 2>&1); [[ "$o" != "selftest-budget: BOOTSTRAP: b allowed as new (empty base ledger)
selftest-budget: ok (3 suites, 1 in the ledger)" ]] && ok=$((ok+1)) || say "nobs: still bootstraps"
W="selftest-budget: --bootstrap needs an empty base ledger"
o=$(bash "$gate" "${b0[@]}" --bootstrap --base-ledger "$t/base" "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "bootstrap-nonempty: rc=$rc [$o]"
mutgate nobsn 's/\[\[ "$bootstrap" == 1 \]\] \&\& grep/[[ "$bootstrap" == 9 ]] \&\& grep/'
o=$(bash "$t/mut/nobsn/scripts/selftest-budget.sh" "${b0[@]}" --bootstrap --base-ledger "$t/base" "$t/w" "$t/l" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nobsn: still refuses"
W="selftest-budget: --bootstrap requires --base-ledger"
o=$(bash "$gate" "${b0[@]}" --bootstrap "$t/w" "$t/l" 2>&1); rc=$?; [[ "$rc" == 2 && "$o" == "$W" ]] && ok=$((ok+1)) || say "bootstrap-nobase: rc=$rc [$o]"
mutgate nobsb 's/\[\[ "$bootstrap" == 0 || -n "$base" \]\]/true/'
o=$(bash "$t/mut/nobsb/scripts/selftest-budget.sh" "${b0[@]}" --bootstrap "$t/w" "$t/l" 2>&1); [[ "$o" != "$W" ]] && ok=$((ok+1)) || say "nobsb: still refuses"
if [[ "$fail" == 0 ]]; then echo "selftest-budget-selftest: $ok ok"; exit 0; fi
echo "selftest-budget-selftest: $ok ok, $fail FAILED"; exit 1
