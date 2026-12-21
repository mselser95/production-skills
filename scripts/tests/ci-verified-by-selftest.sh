#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# shellcheck disable=SC2154 # the sha_<name> variables are assigned by mk() through eval
# ci-verified-by-selftest.sh -- proves scripts/ci-verified-by.py names what vouches for a master commit.
#
# Hermetic: a throwaway git repo (fixed committer dates) and a fake `gh` on PATH that serves the recorded run list
# scripts/tests/fixtures/ci-verified-by/runs.jsonl (the shape `gh api --paginate ... --jq .workflow_runs[]` prints; @cN@ is the sha of
# commit cN). Verdicts: OWN-GREEN (also when an older run of the same sha was red: the newest concluded run wins), OWN-RED, PENDING,
# VERIFIED-BY (a green descendant, through a merge commit too; a red, a cancelled and a non-descendant green are no verifier) and
# UNVERIFIED, each with its exit code; plus the `measure` numbers on the same data.
#
# Usage: ci-verified-by-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch COPY of the subject (the lines carrying `# MUT:<id>`) and require the
#                suite to go RED. Prints one RED/GREEN line each; exit 1 on any GREEN.
# Env:   CI_VERIFIED_BY_SUBJECT  script under test (default ../ci-verified-by.py)
# Output: "N ok, M failed" then "gate-count: N". Exit 0 all ok, 1 any failure.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${CI_VERIFIED_BY_SUBJECT:-$here/../ci-verified-by.py}
SELF="$here/${BASH_SOURCE[0]##*/}"
FX="$here/fixtures/ci-verified-by/runs.jsonl"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }
[ -r "$FX" ] || { echo "no fixture at $FX" >&2; exit 2; }

# default run: prove ONE mutation (the helper below, restricted by MUT_ONLY); MUT_INNER stops the mutated run recursing
if [ -z "${MUT_INNER:-}" ] && [ "${1:-}" != --mutations ]; then MUT_INNER=1 MUT_ONLY=oldest bash "$SELF" --mutations || { echo "FAIL: default-run mutation oldest not caught"; exit 1; }; fi
if [ "${1:-}" = --mutations ]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/civby-mut.XXXXXX"); trap 'rm -rf "$W"' EXIT
  green=0; red=0
  for m in oldest cancelledown nopending anyconclusion nocontain inherited bisectanc bisectgreen bisectown; do
    [ -n "${MUT_ONLY:-}" ] && [ "$m" != "$MUT_ONLY" ] && continue
    case $m in
      oldest) sed "/MUT:oldest/s/^.*\$/    mine = sorted((r for r in runs if r[\"head_sha\"] == sha), key=lambda r: r[\"created_at\"])  # mutated/" "$subject" >"$W/s.py" ;;
      cancelledown) sed "/MUT:cancelledown/s/^.*\$/        if r.get(\"status\") == \"completed\" and r.get(\"conclusion\") in (\"success\", \"failure\", \"cancelled\"):  # mutated/" "$subject" >"$W/s.py" ;;
      nopending) sed "/MUT:nopending/s/^.*\$/        if False:  # mutated/" "$subject" >"$W/s.py" ;;
      anyconclusion) sed "/MUT:anyconclusion/s/^.*\$/    greens = sorted((r for r in runs if r.get(\"status\") == \"completed\"  # mutated/" "$subject" >"$W/s.py" ;;
      nocontain) sed "/MUT:nocontain/s/^.*\$/        if True:  # mutated/" "$subject" >"$W/s.py" ;;
      inherited) sed "/MUT:inherited/s/^.*\$/        if False:  # mutated/" "$subject" >"$W/s.py" ;;
      bisectanc) sed "/MUT:bisectanc/s/^.*\$/        if False:  # mutated/" "$subject" >"$W/s.py" ;;
      bisectgreen) sed "/MUT:bisectgreen/s/^.*\$/        if False:  # mutated/" "$subject" >"$W/s.py" ;;
      bisectown) sed "/MUT:bisectown/s/^.*\$/        if False:  # mutated/" "$subject" >"$W/s.py" ;;
    esac
    cmp -s "$subject" "$W/s.py" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; }
    out=$(CI_VERIFIED_BY_SUBJECT="$W/s.py" bash "$SELF" 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then red=$((red + 1)); echo "RED   $m: $(printf '%s\n' "$out" | grep -m1 '^FAIL')"
    echo "MUTATION-RED: $m"
    else green=$((green + 1)); echo "GREEN $m (the suite did not notice)"; fi
  done
  echo "$red RED, $green not RED"
  [ "$green" -eq 0 ]; exit $?
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/civby-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok:   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; }
[ -n "${MUT_INNER:-}" ] && bad() { echo "FAIL: $1"; exit 1; } # default-run mutation: stop at the first case that kills it, do not run the whole suite
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

# ---- the repo: chain c1..c10 (c9 merges a side branch s cut from c1), plus x on a branch cut from c2 that no master tip contains
R=$T/repo; mkdir -p "$R" "$T/bin"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -C "$R" "$@"; }
mk() { # mk <name> <HH:MM> [git commit args]: a commit of one new file, dated 2026-12-16 at HH:MM
  local n=$1 hm=$2; shift 2
  echo "$n" >"$R/$n"; g add "$n"
  GIT_AUTHOR_DATE="2026-12-16T$hm:00Z" GIT_COMMITTER_DATE="2026-12-16T$hm:00Z" g commit -q -m "$n" "$@"
  eval "sha_$n=$(g rev-parse HEAD)"
}
g init -q -b master . 2>/dev/null || { git init -q "$R"; g checkout -q -b master; }
g remote add origin https://github.com/acme/widgets.git
mk c1 09:59; mk c2 10:09
g checkout -q -b side "$sha_c1"; mk s 10:55
g checkout -q -b other "$sha_c2"; mk x 10:54; sha_x=$(g rev-parse HEAD)
g checkout -q master
mk c3 10:19; mk c4 10:29; mk c5 10:39; mk c6 10:49; mk c7 10:59; mk c8 11:09
GIT_AUTHOR_DATE="2026-12-16T11:19:00Z" GIT_COMMITTER_DATE="2026-12-16T11:19:00Z" g merge -q --no-ff -m c9 side
sha_c9=$(g rev-parse HEAD)
mk c10 11:29
g update-ref refs/remotes/origin/master HEAD

sed -e "s/@c1@/$sha_c1/g;s/@c2@/$sha_c2/g;s/@c3@/$sha_c3/g;s/@c4@/$sha_c4/g;s/@c5@/$sha_c5/g;s/@c6@/$sha_c6/g;s/@c7@/$sha_c7/g;s/@c8@/$sha_c8/g;s/@c9@/$sha_c9/g;s/@c10@/$sha_c10/g;s/@x@/$sha_x/g" "$FX" >"$T/runs.jsonl"

cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = api ] || exit 9
echo "$*" >>"$FAKE_DIR/calls"
cat "$FAKE_DIR/runs.jsonl"
GH
chmod +x "$T/bin/gh"; export FAKE_DIR=$T PATH="$T/bin:$PATH"

V() { (cd "$R" && python3 -I -B "$subject" verdict "$1" 2>&1); }
VR() { V "$1" >/dev/null; }   # exit code of verdict
code() { (cd "$R" && python3 -I -B "$subject" verdict "$1" >/dev/null 2>&1; echo $?); }

eq "an own green run after an own red one (a re-run): OWN-GREEN" "$(V "$sha_c1")" "OWN-GREEN"
eq "OWN-GREEN exits 0" "$(code "$sha_c1")" 0
eq "an own failure: OWN-RED" "$(V "$sha_c2")" "OWN-RED"
eq "OWN-RED exits 1" "$(code "$sha_c2")" 1
eq "a cancelled run, the next tip red, the one after green: VERIFIED-BY that green tip" "$(V "$sha_c3")" "VERIFIED-BY $sha_c5"
eq "VERIFIED-BY exits 10" "$(code "$sha_c3")" 10
eq "own red stays red although a descendant is green" "$(V "$sha_c4")" "OWN-RED"
eq "own green stays own green" "$(V "$sha_c5")" "OWN-GREEN"
eq "cancelled, verified through the merge commit that contains it" "$(V "$sha_c6")" "VERIFIED-BY $sha_c9"
eq "a still-running own run: PENDING" "$(V "$sha_c8")" "PENDING"
eq "PENDING exits 2" "$(code "$sha_c8")" 2
eq "the side commit s (no run of its own) is verified by the merge c9" "$(V "$(git -C "$R" rev-parse side)")" "VERIFIED-BY $sha_c9"
eq "cancelled with only a non-descendant green around: UNVERIFIED" "$(V "$sha_c10")" "UNVERIFIED"
eq "UNVERIFIED exits 3" "$(code "$sha_c10")" 3
eq "an unknown sha exits 64" "$(code deadbeefdeadbeef)" 64
eq "no argument exits 64" "$( (cd "$R" && python3 -I -B "$subject" verdict >/dev/null 2>&1; echo $?) )" 64
grep -q "workflows/pr.yaml/runs?branch=master&event=push" "$T/calls" && ok "the query is pr.yaml push runs of master" || bad "the query is not pr.yaml push runs of master: $(head -1 "$T/calls")"

# ---- measure: 11 tips (c1..c10, x), now = 12:00 so every one is inside 1 day
M=$(cd "$R" && CI_VERIFIED_BY_NOW=2026-12-16T12:00:00Z python3 -I -B "$subject" measure --days 1 2>&1)
tipsblk=$(printf '%s\n' "$M" | sed -n '1,/^$/p')
fpblk=$(printf '%s\n' "$M" | sed '1,/^$/d')
has() { [[ "$2" == *"$3"* ]] && ok "$1" || bad "$1 (no '$3' in: $(printf '%s' "$2" | head -c 300 | tr '\n' '|'))"; }
has "tips: 11 pushed tips in the window" "$tipsblk" "1 days, 11 pushed master tips"
has "tips: own concluded 7 of 11, own-green 4, own-red 3" "$tipsblk" "own concluded run: 7 (63.6%); own-green 4, own-red 3"
has "tips: 4 without own verdict, 3 of them cancelled" "$tipsblk" "no own verdict: 4 (36.4%); of which cancelled 3, no run at all 0; still without a green descendant: 0"
has "tips: the gap to the next green descendant" "$tipsblk" "gap to next green descendant: commits median 1.5 p90 3 max 3; minutes median 22.0 p90 37.0 max 37.0 (n=4)"
has "tips: red onsets, one with 2 suspects, one bisect run" "$tipsblk" "red onsets: 2; with k>1 suspects (culprit had no own verdict among them): 1; max k 2; extra bisect runs sum ceil(log2 k) = 1"
has "first-parent: 10 commits, 6 with an own run" "$fpblk" "1 days, 10 first-parent commits"
has "first-parent: own concluded 6 of 10" "$fpblk" "own concluded run: 6 (60.0%)"

# ---- bisect: the unverified ancestors of a red sha since its last OWN-GREEN ancestor, and the printed (never run) dispatch lines
B() { (cd "$R" && python3 -I -B "$subject" bisect "$1" 2>&1); }
b7=$(B "$sha_c7")
has "bisect c7: one suspect, the cancelled c6 (c5 is its own green, c2 and c4 are own-red)" "$b7" "1 unverified master tip(s) since the last OWN-GREEN ancestor"
has "bisect c7: c6 is listed as cancelled" "$b7" "$sha_c6  cancelled"
has "bisect c7: the dispatch line for c6 is printed" "$b7" "gh workflow run pr.yaml --ref master -f sha=$sha_c6"
case $b7 in *"$sha_c5  "*|*"$sha_c4  "*|*"-f sha=$sha_c5"*) bad "bisect c7 lists a tip with its own verdict" ;; *) ok "bisect c7 lists no tip with its own verdict" ;; esac
case $b7 in *"-f sha=$sha_c9"*|*"-f sha=$sha_c10"*|*"-f sha=$sha_x"*) bad "bisect c7 lists a non-ancestor" ;; *) ok "bisect c7 lists no non-ancestor (c9, c10, x)" ;; esac
has "bisect says the lines are printed, not run" "$b7" "# printed, not run"
grep -q 'subprocess.run(\["gh", "workflow"' "$subject" && bad "the subject calls gh workflow itself" || ok "the subject never calls gh workflow (it only prints the lines)"
has "bisect c2 (own-red, c1 own-green right below): nothing to settle" "$(B "$sha_c2")" "0 unverified master tip(s)"
# a variant where c4 and c5 were cancelled too: c7's suspects widen to c3 c4 c5 c6 (c1 is the last own-green, c2 own-red)
cp "$T/runs.jsonl" "$T/runs.keep"
sed -e '/"head_sha": "'"$sha_c4"'"/s/"conclusion": "failure"/"conclusion": "cancelled"/;/"head_sha": "'"$sha_c5"'"/s/"conclusion": "success"/"conclusion": "cancelled"/' "$T/runs.keep" >"$T/runs.jsonl"
b7=$(B "$sha_c7")
has "bisect c7 with c4 and c5 cancelled: four suspects" "$b7" "4 unverified master tip(s)"
lines=$(printf '%s\n' "$b7" | grep '^gh workflow run' | sed 's/.*sha=//' | tr '\n' ' ')
eq "bisect c7: the four dispatch lines are c3 c4 c5 c6 oldest first" "$lines" "$sha_c3 $sha_c4 $sha_c5 $sha_c6 "
cp "$T/runs.keep" "$T/runs.jsonl"
(cd "$R" && python3 -I -B "$subject" bisect >/dev/null 2>&1); eq "bisect with no sha exits 64" "$?" 64

echo "$pass ok, $fail failed"; echo "gate-count: $pass"
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
