#!/usr/bin/env bash
# evidence-shard-selftest.sh -- the selftest set split over N parallel CI jobs (scripts/evidence-record.sh):
#   --list suites          the resolved suite list, one path per line
#   --shard-plan N         `index<TAB>suite` for every suite, LPT bin packing over benchmarks/selftest-weights.tsv
#   --run selftests --shard i/N   runs only shard i's suites, records them as always, writes .evidence/shard-<i>-of-<N>.tsv
#   --attest               with manifests, under CI, or with a run id: ONE line per suite (a duplicate fails), the
#                          manifests complete and consistent, and no silent fallback to executing the suites.
# provenance: candidate; ttl: 2027-03-03; pinning: true
# Hermetic: a scratch git repo holds the REAL run-once.sh and a copy of evidence-record.sh whose suite arrays are replaced by
# seven fake suites. Mutants are IGNORED copies (scripts/ev-*.sh, in .git/info/exclude) so the tree identity the recorded lines
# carry is the same for the control and the mutant; every mutant has a control copy placed the same way that must behave as
# the real script before the mutant counts.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_MAX_AGE MAKEFLAGS MFLAGS EVIDENCE_CLEAN_ENV CI SELFTEST_JOBS GATE_CACHE
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
LOG="$T/exec.log"; : > "$LOG"
CASES=0; FAILED=0; RED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-84s %s\n' "$1" "$3"
  else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }

R="$root/scripts/evidence-record.sh"
# ---- the real tree: the plan covers every suite exactly once, for N = 1..8, and is deterministic -----------------------
bash "$R" --list suites > "$T/real.list"; real_n=$(awk 'END{print NR}' "$T/real.list")
check "real tree: --list suites prints the suites, one path per line, each an existing file" "0" "$(while IFS= read -r s; do [ -f "$root/$s" ] || echo "$s"; done < "$T/real.list" | awk 'END{print NR}')"
check "real tree: the list is not tiny (the resolved list, not a stub)" "yes" "$([ "$real_n" -ge 60 ] && echo yes || echo "no:$real_n")"
for n in 1 2 3 4 5 6 7 8; do
  bash "$R" --shard-plan "$n" > "$T/real.plan.$n"
  got=$(awk -F'\t' -v n="$n" -v want="$real_n" -v lf="$T/real.list" '
    BEGIN { while ((getline l < lf) > 0) exp1[l] = 1 }
    NF != 2 || $1 !~ /^[0-9]+$/ || $1 + 0 >= n { bad++ ; next }
    !($2 in exp1) { bad++; next }
    ($2 in seen) { dup++; next }
    { seen[$2] = 1; c++ }
    END { if ((bad + dup + 0) == 0 && c == want) print "exactly-once"; else print "bad=" bad+0 " dup=" dup+0 " n=" c+0 }' "$T/real.plan.$n")
  check "real tree: --shard-plan $n assigns every suite to exactly one index 0..$((n-1))" "exactly-once" "$got"
done
bash "$R" --shard-plan 5 > "$T/real.plan.5b"
check "real tree: the plan is deterministic (byte-identical on a second run)" "same" "$(cmp -s "$T/real.plan.5" "$T/real.plan.5b" && echo same || echo differs)"
check "real tree: every row of benchmarks/selftest-weights.tsv names a suite that exists in the list" "0" "$(awk -F'\t' -v lf="$T/real.list" 'BEGIN { while ((getline l < lf) > 0) s[l] = 1 } /^[[:space:]]*(#|$)/ { next } !($1 in s) || $2 !~ /^[0-9]+$/ { print $1 }' "$root/benchmarks/selftest-weights.tsv" | awk 'END{print NR}')"
check "real tree: EVERY suite of the list has a weight row (a new suite must be weighed with scripts/selftest-weights.sh)" "0" "$(awk -F'\t' -v wf="$root/benchmarks/selftest-weights.tsv" 'BEGIN { while ((getline l < wf) > 0) { split(l, f, "\t"); if (l !~ /^#/) w[f[1]] = 1 } } !($0 in w) { print }' "$T/real.list" | awk 'END { print NR }')"
# The three heaviest suites are DERIVED from the weights table (a rename or a split cannot empty the check again). Verdict: "ok",
# "packed" (two share an index), "missing:<suite>" (a heavy suite has no plan row), or "few" (fewer than 3 weighed suites).
heavy_verdict() { # heavy_verdict <weights.tsv> <plan.tsv>
  local top; top=$(awk -F'\t' '/^[[:space:]]*(#|$)/ { next } $2 ~ /^[0-9]+$/ { print $2 "\t" $1 }' "$1" | sort -t$'\t' -k1,1nr -k2,2 | head -3 | cut -f2)
  [ "$(printf '%s\n' "$top" | awk 'NF' | awk 'END{print NR}')" = 3 ] || { echo few; return; }
  # The suite list goes through ENVIRON, not -v: BSD awk refuses a newline inside a -v value ("newline in string").
  HV_TOP="$top" awk -F'\t' 'BEGIN { n = split(ENVIRON["HV_TOP"], a, "\n"); for (i = 1; i <= n; i++) h[a[i]] = 1 }
    $2 in h { if ($1 in used) packed = 1; used[$1] = 1; seen[$2] = 1 }
    END { for (s in h) if (!(s in seen)) { print "missing:" s; exit }
          print (packed ? "packed" : "ok") }' "$2"
}
for hn in 4 8; do
  check "real tree: the heaviest suites (top 3 of the weights table) are NOT packed together (N=$hn)" "ok" "$(heavy_verdict "$root/benchmarks/selftest-weights.tsv" "$T/real.plan.$hn")"
done
printf 's1\t9\ns2\t8\ns3\t7\ns4\t1\n' > "$T/hw.tsv"
check "heavy check: synthetic plan packing two heavy suites is RED (packed)" "packed" "$(printf '0\ts1\n0\ts2\n1\ts3\n2\ts4\n' | heavy_verdict "$T/hw.tsv" /dev/stdin)"
check "heavy check: synthetic spread plan is green (control)" "ok" "$(printf '0\ts1\n1\ts2\n2\ts3\n3\ts4\n' | heavy_verdict "$T/hw.tsv" /dev/stdin)"
check "heavy check: a heavy suite with no plan row is RED, never silent" "missing:s3" "$(printf '0\ts1\n1\ts2\n2\ts4\n' | heavy_verdict "$T/hw.tsv" /dev/stdin)"
check "heavy check: fewer than 3 weighed suites is RED (an emptied table cannot pass)" "few" "$(printf 's1\t9\n' > "$T/hw1.tsv"; printf '0\ts1\n' | heavy_verdict "$T/hw1.tsv" /dev/stdin)"

# ---- a scratch repo with seven fake suites ---------------------------------------------------------------------------
B="$T/repo"
mkdir -p "$B/scripts/tests" "$B/gates" "$B/benchmarks"
cp "$root/scripts/run-once.sh" "$B/scripts/run-once.sh"
R_GATES='  "probe-selftests|bash gates/agg.sh"' R_SUITE_GLOBS="  'scripts/tests/*-selftest.sh'" R_SUITE_TEMPLATE='' R_SUITE_REQUIRED='' R_PRE_IDS='' R_POST_IDS='' R_AGG_IDS='probe-selftests' \
awk '
  /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("; t = ENVIRON["R_" n]; if (t != "") print t; print ")"; skip = 1; next }
  skip { if ($0 ~ /^\)/) skip = 0; next }
  /^(PRE_IDS|POST_IDS|AGG_IDS)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=(" ENVIRON["R_" n] ")"; next }
  { print }' "$R" > "$B/scripts/evidence-record.sh"
printf '#!/usr/bin/env bash\necho agg >> "%s"\necho agg-ran\nexit 0\n' "$LOG" > "$B/gates/agg.sh"
for s in a b c d e f g; do printf '#!/usr/bin/env bash\necho %s >> "%s"\necho "1 ok, 0 failed"\nexit 0\n' "$s" "$LOG" > "$B/scripts/tests/$s-selftest.sh"; done
printf '# weights\nscripts/tests/a-selftest.sh\t10\nscripts/tests/b-selftest.sh\t7\nscripts/tests/c-selftest.sh\t6\nscripts/tests/d-selftest.sh\t5\nscripts/tests/e-selftest.sh\t4\nscripts/tests/f-selftest.sh\t3\nscripts/tests/g-selftest.sh\t5\n' > "$B/benchmarks/selftest-weights.tsv"
cp "$root/scripts/selftest-weights.sh" "$B/scripts/selftest-weights.sh"
git -C "$B" init -q . && printf '.evidence/\n.prod/\nscripts/ev-*.sh\n' >> "$B/.git/info/exclude" && git -C "$B" add -A && git -C "$B" -c user.email=t@t -c user.name=t commit -q -m base
HEADC=$(git -C "$B" rev-parse HEAD)
# mutate <dest> <old> <new>: an ignored copy of the recorder with one text replaced; refuses a replacement that changes nothing
mutate() {
  # awk, not ${s/pat/rep}: bash 3.2 takes minutes (or hangs) on a substitution inside a 60 KB string. RS=\001 reads the file as one record.
  MUT_OLD="$2" MUT_NEW="$3" awk 'BEGIN { RS = "\001" } { i = index($0, ENVIRON["MUT_OLD"]); if (i == 0) exit 3; printf "%s%s%s", substr($0, 1, i - 1), ENVIRON["MUT_NEW"], substr($0, i + length(ENVIRON["MUT_OLD"])) }' "$B/scripts/evidence-record.sh" > "$B/scripts/$1" || { echo "mutate: pattern not found: $2" >&2; return 1; }
}
cp "$B/scripts/evidence-record.sh" "$B/scripts/ev-ctl.sh"
rr() { (cd "$B" && EVIDENCE_RUN_ID="${RUN:-rA}" EVIDENCE_RESULTS="${RES:-$T/res.tsv}" bash "scripts/${SCRIPT:-evidence-record.sh}" "$@"); }

# plan: exact LPT on the weights (a10 b7 c6 d5 g5 e4 f3), N=2: a,d,e | b,c,g,f
plan2=$(rr --shard-plan 2 | awk -F'\t' 'BEGIN { prev = "x" } { printf "%s%s", ($1 == prev ? " " : (NR > 1 ? " | " : "")), substr($2, 15, 1); prev = $1 } END { print "" }')
check "plan: LPT packs weights 10,7,6,5,5,4,3 over 2 bins as a,d,e | b,c,g,f" "a d e | b c f g" "$plan2"
for n in 1 2 3 4 5 6 7 8; do
  got=$(rr --shard-plan "$n" | awk -F'\t' -v n="$n" '$1 + 0 < n { c++ } { s[$2]++ } END { u = 0; for (k in s) if (s[k] == 1) u++; print c + 0 " " u }')
  check "plan: scratch N=$n gives 7 lines, 7 distinct suites, every index < N" "7 7" "$got"
done
check "plan: the list prints the suites in resolve order" "a b c d e f g" "$(rr --list suites | awk '{ printf "%s%s", (NR > 1 ? " " : ""), substr($0, 15, 1) } END { print "" }')"
rr --shard-plan 3 > "$T/p3a"; rr --shard-plan 3 > "$T/p3b"
check "plan: deterministic on the scratch tree" "same" "$(cmp -s "$T/p3a" "$T/p3b" && echo same || echo differs)"
printf 'scripts/tests/a-selftest.sh\tfast\n' > "$B/benchmarks/selftest-weights.tsv.bad"; cp "$B/benchmarks/selftest-weights.tsv" "$T/w.ok"; cp "$B/benchmarks/selftest-weights.tsv.bad" "$B/benchmarks/selftest-weights.tsv"
out=$(rr --shard-plan 2 2>&1 >/dev/null); rc=$?
check "plan: a malformed weights row refuses (exit 2, names the row)" "2 1" "$rc $(printf '%s' "$out" | grep -c 'malformed row')"
grep -v 'g-selftest' "$T/w.ok" > "$B/benchmarks/selftest-weights.tsv"
out=$(rr --shard-plan 2 2>&1 >/dev/null); rc=$?
check "plan: a suite WITHOUT a weight row refuses (exit 2, names the suite) -- new suites must be weighed" "2 1" "$rc $(printf '%s' "$out" | grep -c 'no weight row for: scripts/tests/g-selftest.sh')"
rr --run selftests --shard 0/2 >/dev/null 2>&1; check "plan: ...and so does a shard run (nothing runs on a plan that cannot be made)" "2" "$?"
cp "$T/w.ok" "$B/benchmarks/selftest-weights.tsv"; rm -f "$B/benchmarks/selftest-weights.tsv.bad"

# ---- shards: each runs exactly its slice, records it, writes its manifest ---------------------------------------------
: > "$LOG"; RUN=rA; RES="$T/res0.tsv"; rr --run selftests --shard 0/2 >"$T/o0" 2>&1; rc0=$?
log0=$(awk '{ printf "%s%s", (NR > 1 ? " " : ""), $0 } END { print "" }' "$LOG" | tr ' ' '\n' | sort | tr '\n' ' ')
check "shard 0/2: exit 0 and exactly its slice (a d e) executed" "0 a d e " "$rc0 $log0"
check "shard 0/2: one run-once line per suite of the slice, in ITS results file" "3" "$(awk 'END{print NR}' "$T/res0.tsv")"
man0=$(cat "$B/.evidence/shard-0-of-2.tsv" 2>/dev/null)
check "shard 0/2: the manifest names shard, N, run id, HEAD and the slice" "shard 0 2 rA $HEADC|suite scripts/tests/a-selftest.sh|suite scripts/tests/d-selftest.sh|suite scripts/tests/e-selftest.sh" "$(printf '%s\n' "$man0" | awk -F'\t' '{ printf "%s%s", (NR > 1 ? "|" : ""), $1 " " $2 ($3 != "" ? " " $3 " " $4 " " $5 : "") } END { print "" }')"
: > "$LOG"; RES="$T/res1.tsv"; rr --run selftests --shard 1/2 >"$T/o1" 2>&1; rc1=$?
log1=$(sort "$LOG" | tr '\n' ' ')
check "shard 1/2: exit 0 and exactly its slice (b c f g) executed" "0 b c f g " "$rc1 $log1"
mkdir -p "$T/man"; cp "$B/.evidence"/shard-*.tsv "$T/man/"
check "shard: two manifests exist, nothing else is named shard-*" "shard-0-of-2.tsv shard-1-of-2.tsv" "$(for f in "$B/.evidence"/shard-*; do printf '%s ' "${f##*/}"; done | sed 's/ $//')"
ec=0; for a in "--run selftests --shard 2/2" "--run selftests --shard 0/0" "--run selftests --shard x" "--run g --shard 0/2"; do rr $a >/dev/null 2>&1; [ $? -eq 2 ] || ec=$((ec+1)); done
check "shard: bad --shard values and a non-selftests target are refused (exit 2)" "0" "$ec"
(cd "$B" && env -u EVIDENCE_RUN_ID bash scripts/evidence-record.sh --run selftests --shard 0/2 >/dev/null 2>&1); check "shard: without EVIDENCE_RUN_ID the shard refuses (exit 2)" "2" "$?"

# ---- attest ----------------------------------------------------------------------------------------------------------
cat "$T/res0.tsv" "$T/res1.tsv" > "$T/resfull.tsv"
awk 'NR == 1' "$T/res0.tsv" > "$T/line1"
# ---- the weight generator (scripts/selftest-weights.sh): results TSV -> one row per suite, resolve order, seconds rounded UP ----
# EVERY duration fed to the generator below is pinned (resround.tsv): the suites' own measured wall time (res0/res1) varies with the runner
# (CI measured f and g at 3 s on 9eb12498 where the row expects 1), so no weight row may depend on it.
G="$T/gen"; mkdir -p "$G"; cp -R "$B/scripts" "$B/benchmarks" "$G/"; rm -f "$G/benchmarks/selftest-weights.tsv"
gen() { (cd "$G" && bash scripts/selftest-weights.sh "$@" 2>&1); }
rows() { awk -F'\t' '!/^#/ && NF { printf "%s%s:%s", (n++ ? " " : ""), substr($1, 15, 1), $2 } END { print "" }' "$G/benchmarks/selftest-weights.tsv"; }
awk -F'\t' -v OFS='\t' '$2 == "selftest:scripts/tests/a-selftest.sh" { $5 = 1001 } $2 == "selftest:scripts/tests/b-selftest.sh" { $5 = 2000 } $2 == "selftest:scripts/tests/c-selftest.sh" { $5 = 0 } $2 == "selftest:scripts/tests/d-selftest.sh" { $5 = 1 } $2 == "selftest:scripts/tests/e-selftest.sh" { $5 = 1000 } $2 == "selftest:scripts/tests/f-selftest.sh" { $5 = 999 } $2 == "selftest:scripts/tests/g-selftest.sh" { $5 = 1 } { print }' "$T/resfull.tsv" > "$T/resround.tsv"
gen "$T/resround.tsv" rA >/dev/null; rc=$?
check "weights generator: exit 0; one row per suite in resolve order; seconds rounded UP, at least 1 (1001 ms -> 2, 2000 -> 2, 0 -> 1, 1 -> 1, 999 -> 1, 1000 -> 1)" "0 a:2 b:2 c:1 d:1 e:1 f:1 g:1" "$rc $(rows)"
check "weights generator: the generated table makes the plan work (exit 0)" "0" "$(cd "$G" && bash scripts/evidence-record.sh --shard-plan 3 >/dev/null 2>&1; echo $?)"
cp "$G/benchmarks/selftest-weights.tsv" "$T/gen.ok"
grep -v 'g-selftest' "$T/resfull.tsv" > "$T/resnog.tsv"; out=$(gen "$T/resnog.tsv" rA); rc=$?
check "weights generator: a suite with no results line -> exit 2 naming it, the table is left as it was" "2 1 same" "$rc $(printf '%s' "$out" | grep -c 'no usable selftest line for: scripts/tests/g-selftest.sh') $(cmp -s "$T/gen.ok" "$G/benchmarks/selftest-weights.tsv" && echo same || echo changed)"
gen "$T/resfull.tsv" rZ >/dev/null; rc=$?
check "weights generator: a run id with no lines -> exit 2" "2" "$rc"
cp "$root/scripts/selftest-weights.sh" "$G/scripts/gen-ctl.sh"
MUT_OLD='ms[$0] + 999' MUT_NEW='ms[$0] + 0' awk 'BEGIN { RS = "\001" } { i = index($0, ENVIRON["MUT_OLD"]); if (i == 0) exit 3; printf "%s%s%s", substr($0, 1, i - 1), ENVIRON["MUT_NEW"], substr($0, i + length(ENVIRON["MUT_OLD"])) }' "$root/scripts/selftest-weights.sh" > "$G/scripts/gen-mut.sh" || echo "weights mutant did not apply" >&2
rg1() { (cd "$G" && bash "scripts/$1" "$T/resround.tsv" rA >/dev/null 2>&1; rows); }
gc=$(rg1 gen-ctl.sh); gm=$(rg1 gen-mut.sh)
if [ "$gc" = "a:2 b:2 c:1 d:1 e:1 f:1 g:1" ] && [ "$gm" != "$gc" ]; then CASES=$((CASES+1)); RED=$((RED+1)); printf '  ok   %-84s RED (%s)\n' "mutant generator-rounds-down -> rounding case turns" "$gm"
  echo "MUTATION-RED: generator-rounds-down"
else CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %-84s control=%s mutant=%s\n' "mutant generator-rounds-down" "$gc" "$gm"; fi
# ---- the weight generator, --merge: measured rows rewritten, untouched rows kept, unknown suites still an error ----
awk -F'\t' -v OFS='\t' '$2 == "selftest:scripts/tests/a-selftest.sh" { $5 = 5000; print }' "$T/resround.tsv" > "$T/resonly.tsv"
# mp <script> <results> <table-mode: full|nog|extra> <flags...> -> "rc rows" (the table is reset from gen.ok first)
mp() {
  local sc="$1" rs="$2" tm="$3"; shift 3
  case "$tm" in
    full) cp "$T/gen.ok" "$G/benchmarks/selftest-weights.tsv" ;;
    nog) grep -v 'g-selftest' "$T/gen.ok" > "$G/benchmarks/selftest-weights.tsv" ;;
    extra) { cat "$T/gen.ok"; printf 'scripts/tests/z-selftest.sh\t9\n'; } > "$G/benchmarks/selftest-weights.tsv" ;;
    dup) { cat "$T/gen.ok"; printf 'scripts/tests/b-selftest.sh\t9\n'; } > "$G/benchmarks/selftest-weights.tsv" ;;
    cmt) awk '{ print } /^scripts\/tests\/a-selftest.sh/ { print ""; print "# a note inside the table"; print "   " }' "$T/gen.ok" > "$G/benchmarks/selftest-weights.tsv" ;;
    bad) awk -F'\t' -v OFS='\t' '$1 ~ /b-selftest/ { $2 = "fast" } { print }' "$T/gen.ok" > "$G/benchmarks/selftest-weights.tsv" ;;
  esac
  (cd "$G" && bash "scripts/$sc" "$@" "$rs" "${RUNID:-rA}" >"$T/mp.out" 2>&1; echo "$? $(rows)")
}
mkmut() { MUT_OLD="$1" MUT_NEW="$2" awk 'BEGIN { RS = "\001" } { i = index($0, ENVIRON["MUT_OLD"]); if (i == 0) exit 3; printf "%s%s%s", substr($0, 1, i - 1), ENVIRON["MUT_NEW"], substr($0, i + length(ENVIRON["MUT_OLD"])) }' "$root/scripts/selftest-weights.sh" > "$G/scripts/$3" || echo "weights mutant $3 did not apply" >&2; }
# mcase <title> <expected> <mutant file> <control output> <mutant output>: the control must equal the expectation, the mutant must differ
mcase() {
  CASES=$((CASES+1))
  if [ "$4" = "$2" ] && [ "$5" != "$4" ]; then RED=$((RED+1)); printf '  ok   %-84s RED (%s)\n' "mutant $1 -> its case turns" "$5"
  echo "MUTATION-RED: $1"
  else FAILED=$((FAILED+1)); printf '  FAIL %-84s control=%s mutant=%s\n' "mutant $1" "$4" "$5"; fi
}
check "weights --merge: a suite with no results line KEEPS its row; the measured one is rewritten (a 1001 ms->5 s; b stays 2)" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" "$(mp selftest-weights.sh "$T/resonly.tsv" full --merge)"
check "weights --merge: a suite with neither a line nor a row -> exit 2 naming it, the table is left as it was" "2 a:2 b:2 c:1 d:1 e:1 f:1 1" "$(mp selftest-weights.sh "$T/resonly.tsv" nog --merge) $(grep -c 'no usable selftest line for:.*g-selftest.sh' "$T/mp.out")"
check "weights --merge: a row of a suite no longer in the list is dropped and the output names it" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1 1" "$(mp selftest-weights.sh "$T/resonly.tsv" extra --merge) $(grep -c 'dropped.*z-selftest.sh' "$T/mp.out")"
check "weights default mode is unchanged: the same partial results file is refused (exit 2), the table is left as it was" "2 a:2 b:2 c:1 d:1 e:1 f:1 g:1" "$(mp selftest-weights.sh "$T/resonly.tsv" full)"
mkmut '!($0 in ms) && ($0 in prev)' '0' gen-m1.sh
mkmut '!($0 in ms) && ($0 in prev)' '($0 in prev)' gen-m2.sh
mkmut '!($0 in ms) && ($0 in prev))' '!($0 in ms))' gen-m3.sh
mkmut 'merge=0;' 'merge=1;' gen-m4.sh
mcase "merge-drops-untouched-row" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" full --merge)" "$(mp gen-m1.sh "$T/resonly.tsv" full --merge)"
mcase "merge-prefers-old-row-over-measured" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" full --merge)" "$(mp gen-m2.sh "$T/resonly.tsv" full --merge)"
mcase "merge-accepts-suite-with-neither" "2 a:2 b:2 c:1 d:1 e:1 f:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" nog --merge)" "$(mp gen-m3.sh "$T/resonly.tsv" nog --merge)"
mcase "default-mode-merges" "2 a:2 b:2 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" full)" "$(mp gen-m4.sh "$T/resonly.tsv" full)"
mp selftest-weights.sh "$T/resonly.tsv" full --merge >/dev/null; hdr=$(grep -c '^# MERGED' "$G/benchmarks/selftest-weights.tsv"); sm=$(grep -c 'kept 6 / measured 1 / dropped 0' "$T/mp.out")
check "weights --merge: stderr says kept 6 / measured 1 / dropped 0, the header says MERGED; the default-mode table says GENERATED (no summary)" "1 1 1 0" "$hdr $sm $(grep -c '^# GENERATED' "$T/gen.ok") $(grep -c 'kept ' "$T/gen.ok")"
check "weights --merge: duplicate rows of the old table -> the LAST wins, one row per suite out (b 2 then b 9 -> b:9)" "0 a:5 b:9 c:1 d:1 e:1 f:1 g:1" "$(mp selftest-weights.sh "$T/resonly.tsv" dup --merge)"
check "weights --merge: a comment and blank lines inside the old table are skipped, not errors" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" "$(mp selftest-weights.sh "$T/resonly.tsv" cmt --merge)"
check "weights --merge: a malformed old row -> exit 2 naming it, the table is left as it was" "2 a:2 b:fast c:1 d:1 e:1 f:1 g:1 1" "$(mp selftest-weights.sh "$T/resonly.tsv" bad --merge) $(grep -c 'malformed row in the existing table' "$T/mp.out")"
{ cat "$T/resonly.tsv"; awk -F'\t' -v OFS='\t' '{ $10 = "rB"; $5 = 9000; print }' "$T/resonly.tsv"; } > "$T/resmix.tsv"
check "weights --merge + run id: rA measures a=5 (rB's 9 s line is ignored); rB measures a=9" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1|0 a:9 b:2 c:1 d:1 e:1 f:1 g:1" "$(mp selftest-weights.sh "$T/resmix.tsv" full --merge)|$(RUNID=rB mp selftest-weights.sh "$T/resmix.tsv" full --merge)"
mkmut 'prev[g[1]] = g[2]' 'if (!(g[1] in prev)) prev[g[1]] = g[2]' gen-m5.sh
mkmut '/^[[:space:]]*(#|$)/' '/^#nomatch#/' gen-m6.sh
# gen-m7 disables BOTH checks that refuse a malformed old row (the BEGIN block's own regex and wload's wrow rule: "fast" fails both), each anchor
# hitting exactly once; disabling only one is EQUIVALENT (the other still refuses). Owner-approved narrow edit (standing "hace todo vos"): the
# earlier pattern did not exist in selftest-weights.sh, so gen-m7.sh was EMPTY and the case was RED for the wrong reason (the mutant never ran).
mkmut2() { # mkmut2 <old> <new> <file under $G/scripts>: a second replacement on an already-mutated file; the anchor must hit exactly once
  [ "$(MUT_OLD="$1" awk 'BEGIN { RS = "\001"; o = ENVIRON["MUT_OLD"] } { n = 0; s = $0; while ((i = index(s, o)) > 0) { n++; s = substr(s, i + length(o)) } print n }' "$G/scripts/$3")" = 1 ] || { echo "mutant $3: anchor not unique" >&2; return 1; }
  MUT_OLD="$1" MUT_NEW="$2" awk 'BEGIN { RS = "\001" } { i = index($0, ENVIRON["MUT_OLD"]); printf "%s%s%s", substr($0, 1, i - 1), ENVIRON["MUT_NEW"], substr($0, i + length(ENVIRON["MUT_OLD"])) }' "$G/scripts/$3" > "$G/scripts/$3.tmp" && mv "$G/scripts/$3.tmp" "$G/scripts/$3"
}
mkmut 'g[1] == "" || g[2] !~ /^[0-9]+(\.[0-9]+)?$/) { print "selftest-weights: malformed row' '0) { print "selftest-weights: malformed row' gen-m7.sh
mkmut2 'f[1] == "" || f[2] !~ /^[0-9]+(\.[0-9]+)?$/ || f[2] + 0 < 1 || f[2] + 0 > 1e300) return 2' '0) return 2' gen-m7.sh
# hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
m7ok=0; { [ -s "$G/scripts/gen-m7.sh" ] && bash -n "$G/scripts/gen-m7.sh" && ! cmp -s "$G/scripts/gen-m7.sh" "$root/scripts/selftest-weights.sh"; } && m7ok=1
mkmut 'if (run != "" && f[10] != run) continue' '' gen-m8.sh
mcase "merge-first-duplicate-wins" "0 a:5 b:9 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" dup --merge)" "$(mp gen-m5.sh "$T/resonly.tsv" dup --merge)"
mcase "merge-comment-in-table-is-an-error" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resonly.tsv" cmt --merge)" "$(mp gen-m6.sh "$T/resonly.tsv" cmt --merge)"
# the exact degraded outcome: the malformed row ACCEPTED (rc 0, a re-measured, b:fast carried through, no refusal text); the control still refuses (rc 2, refusal named)
m7c=$(mp gen-ctl.sh "$T/resonly.tsv" bad --merge); m7cr=$(grep -c 'malformed row in the existing table' "$T/mp.out")
m7m=$(mp gen-m7.sh "$T/resonly.tsv" bad --merge); m7mr=$(grep -c 'malformed row in the existing table' "$T/mp.out")
CASES=$((CASES+1))
if [ "$m7ok" = 1 ] && [ "$m7c" = "2 a:2 b:fast c:1 d:1 e:1 f:1 g:1" ] && [ "$m7cr" = 1 ] && [ "$m7m" = "0 a:5 b:fast c:1 d:1 e:1 f:1 g:1" ] && [ "$m7mr" = 0 ]; then
  RED=$((RED+1)); printf '  ok   %-84s RED (%s)\n' "mutant merge-malformed-old-row-accepted -> its case turns" "$m7m"
  echo "MUTATION-RED: merge-malformed-old-row-accepted"
else FAILED=$((FAILED+1)); printf '  FAIL %-84s guard=%s control=%s/%s mutant=%s/%s\n' "mutant merge-malformed-old-row-accepted" "$m7ok" "$m7c" "$m7cr" "$m7m" "$m7mr"; fi
mcase "merge-ignores-run-id" "0 a:5 b:2 c:1 d:1 e:1 f:1 g:1" x "$(mp gen-ctl.sh "$T/resmix.tsv" full --merge)" "$(mp gen-m8.sh "$T/resmix.tsv" full --merge)"
cp "$T/gen.ok" "$G/benchmarks/selftest-weights.tsv"
resetman() { rm -f "$B/.evidence"/shard-*; cp "$T/man"/* "$B/.evidence/"; }
# scen <name> -> "rc gate-verdict source detail-flag" for the attest in the scenario (uses SCRIPT for the recorder copy)
# mans: the manifests in .evidence as `file:run-id`; stale_scen: a manifest of run rA is lying around, shards 0 and 1 of run rS run
mans() { local f rid o=""; for f in "$B/.evidence"/shard-*; do [ -f "$f" ] || continue; IFS=$'\t' read -r _ _ _ rid _ < "$f"; o="$o${o:+ }${f##*/}:$rid"; done; printf '%s' "$o"; }
stale_scen() {
  local a b
  resetman; : > "$LOG"
  RES="$T/rs0.tsv" RUN=rS rr --run selftests --shard 0/2 >/dev/null 2>&1; a=$(mans)
  RES="$T/rs1.tsv" RUN=rS rr --run selftests --shard 1/2 >/dev/null 2>&1; b=$(mans)
  printf 'after0=[%s] after1=[%s]' "$a" "$b"
}
scen() {
  local name="$1" res="$T/res.$1.tsv" env_ci="" out rc agg_ran f
  if [ "$name" = stale ]; then stale_scen; return; fi
  if [ "$name" = plan_unweighted ]; then # a suite without a weight row: the plan must refuse (rc and the number of lines naming it)
    cp "$B/benchmarks/selftest-weights.tsv" "$T/w.keep"; grep -v 'g-selftest' "$T/w.keep" > "$B/benchmarks/selftest-weights.tsv"
    out=$(rr --shard-plan 2 2>&1 >/dev/null); rc=$?; cp "$T/w.keep" "$B/benchmarks/selftest-weights.tsv"
    printf '%s %s' "$rc" "$(printf '%s\n' "$out" | grep -c 'no weight row for')"; return
  fi
  resetman; RES="$res"; RUN=rA
  case "$name" in
    man_attempt)   awk -F'\t' -v OFS='\t' '{ $10 = "rA-1"; print }' "$T/resfull.tsv" > "$res"; env_ci=1
                   for f in "$T/man"/shard-*; do sed 's/\trA\t/\trA-1\t/' "$f" > "$B/.evidence/${f##*/}"; done ;;
    full_ci)       cat "$T/resfull.tsv" > "$res"; env_ci=1 ;;
    drop_ci)       cat "$T/res0.tsv" > "$res"; env_ci=1 ;;
    dup_ci)        cat "$T/resfull.tsv" "$T/line1" > "$res"; env_ci=1 ;;
    dup_local)     cat "$T/resfull.tsv" "$T/line1" > "$res"; rm -f "$B/.evidence"/shard-* ;;
    miss_noman_ci) cat "$T/res0.tsv" > "$res"; env_ci=1; rm -f "$B/.evidence"/shard-* ;;
    full_noman_ci) cat "$T/resfull.tsv" > "$res"; env_ci=1; rm -f "$B/.evidence"/shard-* ;;
    full_local)    cat "$T/resfull.tsv" > "$res"; rm -f "$B/.evidence"/shard-* ;;
    miss_local)    cat "$T/res0.tsv" > "$res"; rm -f "$B/.evidence"/shard-* ;;
    man_missing)   cat "$T/resfull.tsv" > "$res"; env_ci=1; rm -f "$B/.evidence/shard-1-of-2.tsv" ;;
    man_missing_sole) cat "$T/resfull.tsv" > "$res"; env_ci=1; rm -f "$B/.evidence"/shard-*
                   { printf 'shard\t0\t3\trA\t%s\n' "$HEADC"; awk -F'\t' '$1 == "suite"' "$T/man/shard-0-of-2.tsv" "$T/man/shard-1-of-2.tsv"; } > "$B/.evidence/shard-0-of-3.tsv"
                   printf 'shard\t1\t3\trA\t%s\n' "$HEADC" > "$B/.evidence/shard-1-of-3.tsv" ;;
    man_runid)   cat "$T/resfull.tsv" > "$res"; env_ci=1; sed 's/\trA\t/\trZ\t/' "$T/man/shard-0-of-2.tsv" > "$B/.evidence/shard-0-of-2.tsv" ;;
    man_head)      cat "$T/resfull.tsv" > "$res"; env_ci=1; sed "s/$HEADC/0000000000000000000000000000000000000000/" "$T/man/shard-1-of-2.tsv" > "$B/.evidence/shard-1-of-2.tsv" ;;
    man_n)         cat "$T/resfull.tsv" > "$res"; env_ci=1; rm -f "$B/.evidence/shard-1-of-2.tsv"
                   awk -F'\t' -v OFS='\t' 'NR == 1 { $2 = 1; $3 = 3 } { print }' "$T/man/shard-1-of-2.tsv" > "$B/.evidence/shard-1-of-3.tsv" ;;
    man_twice)     cat "$T/resfull.tsv" > "$res"; env_ci=1; awk -F'\t' -v OFS='\t' 'NR == 1 { $2 = 0; $3 = 3 } { print }' "$T/man/shard-1-of-2.tsv" > "$B/.evidence/shard-0-of-3.tsv" ;;
    man_overlap)   cat "$T/resfull.tsv" > "$res"; env_ci=1; printf 'suite\tscripts/tests/a-selftest.sh\n' >> "$B/.evidence/shard-1-of-2.tsv" ;;
    man_union)     cat "$T/resfull.tsv" > "$res"; env_ci=1; grep -v 'e-selftest' "$T/man/shard-0-of-2.tsv" > "$B/.evidence/shard-0-of-2.tsv" ;;
    man_noci)      cat "$T/res0.tsv" > "$res"; : ;; # manifests present, CI unset, one shard's lines missing
  esac
  : > "$LOG"; rm -f "$B/.prod/evidence"/*.json
  out=$( (cd "$B" && if [ -n "$env_ci" ]; then CI=1; export CI; fi; EVIDENCE_RUN_ID=rA EVIDENCE_RESULTS="$res" bash "scripts/${SCRIPT:-evidence-record.sh}" --attest 2>&1) ); rc=$?
  agg_ran=$(grep -c '^agg$' "$LOG")
  printf '%s %s %s' "$rc" "$(printf '%s\n' "$out" | awk '$1 == "probe-selftests" { print $2 "/" $3 }')" "ran=$agg_ran"
  cat "$B/.prod/evidence"/*.json > "$T/last.rec" 2>/dev/null
}
# exp: the scenario runs in THIS shell (its verdict goes to a file) so ATT_OUT, the full record text, survives for the checks that follow
# diag: what a message check compared, printed on its FAIL line (run-once shows FAIL lines): the verdict the scenario returned, the record
# files the attest left, their length and the head of the evidence text. A failure that cannot be reproduced must name its own cause.
# att_has [F] PATTERN: does the attest record text contain PATTERN? A here-string, never `printf | grep -q`: grep -q leaves at its first match and
# the printf behind it dies of SIGPIPE, which `set -o pipefail` turns into "no" for a text that WAS there (measured: ~2 in 10^4 on a loaded runner).
att_has() { local fl=$1; shift; if [ "$fl" = F ]; then grep -qF -- "$1" <<<"$ATT_OUT"; else grep -q -- "$1" <<<"$ATT_OUT"; fi; }
diag() { printf 'no: verdict=[%s] files=[%s] rec_len=%s probe_selftests_evidence=[%s]' "$(cat "$T/last.v" 2>/dev/null)" "$(cd "$B/.prod/evidence" 2>/dev/null && printf '%s ' *.json)" "${#ATT_OUT}" "$(printf '%s\n' "$ATT_OUT" | grep '"evidence"' | grep -E 'refused|manifest|suite-list' | head -c 800)"; }
exp() { local v; scen "$3" > "$T/last.v"; v=$(cat "$T/last.v"); ATT_OUT=$(cat "$T/last.rec"); check "attest: $1" "$2" "$v"; }
exp "CI, the concatenation of both shards' lines + both manifests -> PASS attested, nothing executed" "0 PASS/attested ran=0" full_ci
exp "CI, shard 1's lines dropped -> FAIL (rejected), the suites are NOT re-executed" "1 FAIL/rejected ran=0" drop_ci
check "attest: ...and the message names what is missing" "yes" "$(att_has "" 'b-selftest.sh: ' && echo yes || echo "no: ${ATT_OUT:0:200}")"
exp "CI, one suite line duplicated (same exit) -> FAIL" "1 FAIL/rejected ran=0" dup_ci
dupname=$(awk -F'\t' '{ sub(/^selftest:/, "", $2); print $2 }' "$T/line1")
check "attest: ...and the message names the duplicated suite ($dupname) with its count" "yes" "$(att_has "F" "duplicate line(s) for this run, each suite must have exactly one: $dupname(x2)" && echo yes || echo no)"
exp "local, run id set, no manifests, one suite line duplicated -> FAIL" "1 FAIL/rejected ran=0" dup_local
exp "CI, no manifests, a suite line missing -> FAIL, never a fallback execution" "1 FAIL/rejected ran=0" miss_noman_ci
exp "CI, no manifests, every suite has its line -> PASS attested" "0 PASS/attested ran=0" full_noman_ci
exp "local, no CI, no manifests, every suite has its line -> PASS attested (as before)" "0 PASS/attested ran=0" full_local
exp "local, no CI, no manifests, a suite line missing -> falls back to EXECUTING (as before)" "0 PASS/executed ran=1" miss_local
exp "manifests present but CI unset, shard 1's lines dropped -> FAIL (manifests alone make it strict)" "1 FAIL/rejected ran=0" man_noci
exp "manifest of index 1 missing -> FAIL" "1 FAIL/rejected ran=0" man_missing
check "attest: ...naming index 1 of 2" "yes" "$(att_has "" 'missing for index 1 of 2' && echo yes || echo no)"
exp "manifest with another run id -> FAIL" "1 FAIL/rejected ran=0" man_runid
check "attest: ...naming the stale manifest file and saying how to clear it" "yes" "$(att_has "F" "shard-0-of-2.tsv: run id 'rZ' is not this run's 'rA' (a stale manifest of another run or CI attempt: in CI re-run ALL jobs, never only the failed ones; locally delete .evidence/shard-*-of-*.tsv)" && echo yes || diag)"
exp "CI re-run of FAILED jobs only: manifests and lines of attempt rA-1 kept, attest under rA -> FAIL (fail closed)" "1 FAIL/rejected ran=0" man_attempt
check "attest: ...and the message says to re-run ALL jobs" "yes" "$(att_has "" "run id 'rA-1' is not this run's 'rA'.*re-run ALL jobs" && echo yes || diag)"
check "stale manifests: a shard of run rS deletes the manifest of run rA, and never the other shard's manifest of its own run" "after0=[shard-0-of-2.tsv:rS] after1=[shard-0-of-2.tsv:rS shard-1-of-2.tsv:rS]" "$(scen stale)"
exp "manifest with another HEAD -> FAIL" "1 FAIL/rejected ran=0" man_head
exp "manifests with a different N (shard-0-of-2 and shard-1-of-3) -> FAIL" "1 FAIL/rejected ran=0" man_n
check "attest: ...naming the N mismatch" "yes" "$(att_has "" 'N=3 but another manifest says N=2' && echo yes || echo no)"
exp "index 0 in two manifests (shard-0-of-2 and shard-0-of-3) -> FAIL" "1 FAIL/rejected ran=0" man_twice
check "attest: ...naming the N mismatch (one index twice is always an N mismatch: one file per i-of-N)" "yes" "$(att_has "" 'N=3 but another manifest says N=2' && echo yes || echo no)"
exp "N=3 with indices 0 and 1 only (a whole list in 0, an empty slice in 1; every other check clean) -> FAIL" "1 FAIL/rejected ran=0" man_missing_sole
check "attest: ...naming index 2 of 3" "yes" "$(att_has "" 'missing for index 2 of 3' && echo yes || echo no)"
exp "a suite in two slices (not disjoint) -> FAIL" "1 FAIL/rejected ran=0" man_overlap
check "attest: ...naming the suite" "yes" "$(att_has "" 'a-selftest.sh is in more than one shard slice' && echo yes || echo no)"
exp "a suite in no slice (union != the list) -> FAIL" "1 FAIL/rejected ran=0" man_union
check "attest: ...naming the suite" "yes" "$(att_has "" 'in no shard slice: scripts/tests/e-selftest.sh' && echo yes || echo no)"

# ---- mutations: break the guarded thing, expect the case to turn; each has a control copy that must pass first ------------
GREENM=""
# mut <name> <scenario> <expected-with-control> <old> <new>: the control (unmutated ignored copy) must give <expected>; the mutant must not
mut() {
  local name="$1" sc="$2" want="$3" old="$4" new="$5" c m
  SCRIPT=ev-ctl.sh; c=$(scen "$sc")
  if [ "$c" != "$want" ]; then check "mutant $name: its control is green first" "$want" "$c"; return; fi
  mutate "ev-mut.sh" "$old" "$new" || { check "mutant $name: the replacement applies" applied "pattern-missing"; return; }
  cmp -s "$B/scripts/ev-mut.sh" "$B/scripts/evidence-record.sh" && { check "mutant $name: the replacement changes the file" changed same; return; }
  SCRIPT=ev-mut.sh; m=$(scen "$sc")
  SCRIPT=
  if [ "$m" != "$want" ]; then CASES=$((CASES+1)); RED=$((RED+1)); printf '  ok   %-84s RED (%s)\n' "mutant $name -> $sc turns" "$m"
  echo "MUTATION-RED: $name"
  else CASES=$((CASES+1)); FAILED=$((FAILED+1)); GREENM="$GREENM $name"; printf '  FAIL %-84s still %s (GREEN)\n' "mutant $name -> $sc must turn" "$m"; fi
}
ST_WANT="after0=[shard-0-of-2.tsv:rS] after1=[shard-0-of-2.tsv:rS shard-1-of-2.tsv:rS]"
mut stale-manifests-kept stale "$ST_WANT" '[[ "$_k" == shard && "$rid" == "${EVIDENCE_RUN_ID:-}" ]] || rm -f "$old"' ': # mutated'
mut same-run-manifests-deleted stale "$ST_WANT" '[[ "$_k" == shard && "$rid" == "${EVIDENCE_RUN_ID:-}" ]] || rm -f "$old"' 'rm -f "$old"'
mut ci-run-id-strict-trigger-off miss_noman_ci "1 FAIL/rejected ran=0" '[[ -z "${CI:-}" || -z "${EVIDENCE_RUN_ID:-}" ]] || SHARD_STRICT=1' ': # mutated'
mut plan-accepts-unweighted plan_unweighted "2 1" 'if (miss != "") { print' 'if (0) { print'
mut dup-check-off dup_ci "1 FAIL/rejected ran=0" 'c[k] > 1' 'c[k] > 99'
mut dup-check-off-local dup_local "1 FAIL/rejected ran=0" 'c[k] > 1' 'c[k] > 99'
mut ci-fallback-allowed miss_noman_ci "1 FAIL/rejected ran=0" 'elif (( SHARD_STRICT )); then' 'elif (( 0 )); then'
mut manifests-do-not-make-strict man_noci "1 FAIL/rejected ran=0" '(( ${#SHARD_MANIFESTS[@]} == 0 )) || SHARD_STRICT=1' ': # mutated'
mut missing-index-unseen man_missing_sole "1 FAIL/rejected ran=0" 'for (( i = 0; i < nmax; i++ ))' 'for (( i = 0; i < 0; i++ ))'
mut run-id-unchecked man_runid "1 FAIL/rejected ran=0" '[[ "$rid" == "${EVIDENCE_RUN_ID:-}" ]] ||' 'true ||'
mut head-unchecked man_head "1 FAIL/rejected ran=0" '[[ "$hd" == "$head_now" ]] ||' 'true ||'
mut n-unchecked man_n "1 FAIL/rejected ran=0" '[[ "$n" == "$nmax" ]] ||' 'true ||'
mut slices-may-overlap man_overlap "1 FAIL/rejected ran=0" 'case "$seen" in *" $t "*) SHARD_ERR' 'case "$seen" in *"~$t~"*) SHARD_ERR'
mut union-unchecked man_union "1 FAIL/rejected ran=0" '[[ -z "$miss" ]] || SHARD_ERR+="${SHARD_ERR:+; }suite(s) in no shard slice' 'true || SHARD_ERR+="${SHARD_ERR:+; }suite(s) in no shard slice'
# plan and slice mutants (not attest scenarios)
SCRIPT=ev-ctl.sh; c=$(rr --shard-plan 3 | awk 'END { print NR }')
mutate ev-mut.sh 'if (asg[i] == b) print' 'if (asg[i] == b && i < m) print' && SCRIPT=ev-mut.sh m=$(rr --shard-plan 3 | awk 'END { print NR }'); SCRIPT=
if [ "$c" = 7 ] && [ "$m" != 7 ]; then CASES=$((CASES+1)); RED=$((RED+1)); printf '  ok   %-84s RED (control %s, mutant %s lines)\n' "mutant plan-drops-a-suite -> plan coverage turns" "$c" "$m"
  echo "MUTATION-RED: plan-drops-a-suite"
else CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %-84s control=%s mutant=%s\n' "mutant plan-drops-a-suite" "$c" "$m"; fi
if mutate ev-mut.sh '[[ "$idx" == "$shard_i" ]] && mine+=("$t")' 'mine+=("$t")'; then applied=1; else applied=0; fi
: > "$LOG"; SCRIPT=ev-ctl.sh RES="$T/resm0.tsv" RUN=rM rr --run selftests --shard 0/2 >/dev/null 2>&1; cn=$(awk 'END { print NR }' "$LOG")
: > "$LOG"; SCRIPT=ev-mut.sh RES="$T/resm1.tsv" RUN=rM rr --run selftests --shard 0/2 >/dev/null 2>&1; mn=$(awk 'END { print NR }' "$LOG")
if [ "$applied" = 1 ] && [ "$cn" = 3 ] && [ "$mn" != 3 ]; then CASES=$((CASES+1)); RED=$((RED+1)); printf '  ok   %-84s RED (control ran %s, mutant ran %s)\n' "mutant shard-runs-everything -> slice case turns" "$cn" "$mn"
  echo "MUTATION-RED: shard-runs-everything"
else CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %-84s applied=%s control=%s mutant=%s\n' "mutant shard-runs-everything" "$applied" "$cn" "$mn"; fi
# ---- cache-aware plan (SHARD_HITS_FILE / SHARD_BASE): predicted hits are sticky and cheap, the rest is re-packed -----------------
# scratch weights a10 b7 c6 d5 e4 f3 g5; hits a and b. Executed load = the weight of every NON-hit suite on the bin.
SA=scripts/tests/a-selftest.sh; SB=scripts/tests/b-selftest.sh
printf '%s\n%s\n' "$SA" "$SB" > "$T/hits.txt"
SCRIPT=ev-ctl.sh rr --shard-plan 3 > "$T/ca.base"; SCRIPT=ev-ctl.sh SHARD_HITS_FILE="$T/hits.txt" rr --shard-plan 3 > "$T/ca.hit"
SCRIPT=ev-ctl.sh SHARD_HITS_FILE="$T/hits.txt" rr --shard-plan 3 > "$T/ca.hit2"
maxload() { awk -F'\t' -v wf="$B/benchmarks/selftest-weights.tsv" -v hf="$T/hits.txt" 'BEGIN { while ((getline l < wf) > 0) { split(l, f, "\t"); if (l !~ /^#/) w[f[1]] = f[2] } while ((getline l < hf) > 0) h[l] = 1 }
  { if (!($2 in h)) ld[$1] += w[$2] } END { for (b in ld) if (ld[b] > mx) mx = ld[b]; print mx + 0 }' "$1"; }
acct() { awk -F'\t' '{ if ($2 in s) d++; s[$2] = 1; c++ } END { print c + 0 "/" d + 0 }' "$1"; }
check "cache-aware: a predicted-hit suite is weighed down: the max EXECUTED shard drops (synthetic: 14 -> 9)" "14 9" "$(maxload "$T/ca.base") $(maxload "$T/ca.hit")"
check "cache-aware: every suite is still planned exactly once (7 rows, 0 duplicates)" "7/0" "$(acct "$T/ca.hit")"
check "cache-aware: a predicted hit stays on the bin the plain plan gave it (its bundle is there)" "same" "$(v=same; for s in "$SA" "$SB"; do [ "$(awk -F'\t' -v s="$s" '$2 == s { print $1 }' "$T/ca.base")" = "$(awk -F'\t' -v s="$s" '$2 == s { print $1 }' "$T/ca.hit")" ] || v=differs; done; echo $v)"
check "cache-aware: two independent computations from the same inputs give the identical plan" "same" "$(cmp -s "$T/ca.hit" "$T/ca.hit2" && echo same || echo differs)"
check "cache-aware: the hits change the plan (the control is not vacuous)" "differs" "$(cmp -s "$T/ca.base" "$T/ca.hit" && echo same || echo differs)"
check "cache-aware: SHARD_BASE unset or unresolvable is the plain plan, byte for byte" "same same" "$(SCRIPT=ev-ctl.sh rr --shard-plan 3 | cmp -s - "$T/ca.base" && echo same || echo differs) $(SCRIPT=ev-ctl.sh SHARD_BASE=no-such-ref rr --shard-plan 3 | cmp -s - "$T/ca.base" && echo same || echo differs)"
mutate ev-mut.sh 'if (asg[i] == b) print' 'if (asg[i] == b && !(s[i] in ish)) print' && cm=$(SCRIPT=ev-mut.sh SHARD_HITS_FILE="$T/hits.txt" rr --shard-plan 3 | awk 'END { print NR }') || cm="applied-no"
if [ "$cm" != 7 ] && [ "$cm" != applied-no ] && [ "$(acct "$T/ca.hit")" = "7/0" ]; then CASES=$((CASES+1)); RED=$((RED+1)); printf '  ok   %-84s RED (control 7 rows, mutant %s)\n' "mutant plan-drops-a-predicted-hit -> exactly-once accounting turns" "$cm"
  echo "MUTATION-RED: plan-drops-a-predicted-hit"
else CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %-84s mutant=%s\n' "mutant plan-drops-a-predicted-hit" "$cm"; fi
echo "$((CASES-FAILED)) ok, $FAILED failed ($RED mutants RED with green controls)"
(( FAILED == 0 ))
