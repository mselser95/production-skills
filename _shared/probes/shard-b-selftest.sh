#!/usr/bin/env bash
# shard-b-selftest.sh -- part b of the shard selftest: the scenarios lib/shard-selftest-core.sh's ownership table gives to part b.
# The engine and the table (one owner per scenario, checked in every part) are lib/shard-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SHARD_SELFTEST_PART=b
. "$HERE/lib/shard-selftest-core.sh"

# MUTATION CASES (p696): one planted change per COPY of the probe's --merge/flag gate, each copy and the result files it reads inside its own
# root ($work/mg-<name>). The anchor must hit exactly once, the copy must parse (bash -n) and differ from the original, else FAIL. The REAL
# probe must show <real-rc>/<real-needle> and the mutant EXACTLY <mut-rc>, <mut-has> present and <mut-lacks> absent (measured, not guessed);
# a crash is not RED. The mutant's result files carry the mutant's own sha256, so only the planted change differs.
mfails=0; mred=0
# shellcheck disable=SC2154,SC2016  # work/probe/groups/block come from the sourced core; the mutants' anchors are literal text
shm() { # shm <name> <old> <new> <py body over docs, or ''> <shell on $d, or ''> <real-rc> <real-needle> <mut-rc> <mut-has> <mut-lacks>
  local n="$1" root="$work/mg-$1" v d out rc cnt sha
  rm -rf "$root"; mkdir -p "$root"; cp "$probe" "$root/real.sh"
  cnt="$(OLD="$2" SRC="$root/real.sh" python3 -I -c 'import os;print(open(os.environ["SRC"]).read().count(os.environ["OLD"]))')"
  if [[ "$cnt" != 1 ]]; then echo "  FAIL [mutation $n]: anchor hit ${cnt}x, want exactly once" >&2; mfails=$((mfails+1)); return 0; fi
  OLD="$2" NEW="$3" SRC="$root/real.sh" OUT="$root/mut.sh" python3 -I -c 'import os;s=open(os.environ["SRC"]).read();open(os.environ["OUT"],"w").write(s.replace(os.environ["OLD"],os.environ["NEW"]))'
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if cmp -s "$root/real.sh" "$root/mut.sh" || ! bash -n "$root/mut.sh"; then echo "  FAIL [mutation $n]: the mutant is identical to the original or does not parse" >&2; mfails=$((mfails+1)); return 0; fi
  for v in real mut; do
    d="$root/res-$v"; mkdir -p "$d"; cp "$work"/res/*.json "$d/"
    python3 -I - "$d" "$groups" <<PY
import json,sys,os
d,groups=sys.argv[1],sys.argv[2].split()
docs={g:json.load(open(f"{d}/{g}.json")) for g in groups}
$4
for g in groups:
    if docs[g] is None: os.remove(f"{d}/{g}.json")
    else: json.dump(docs[g],open(f"{d}/{g}.json","w"))
PY
    [[ -z "$5" ]] || eval "$5"
    if [[ "$v" == mut ]]; then
      sha="$(shasum -a 256 "$root/mut.sh" | cut -c1-64)"
      python3 -I - "$d" "$sha" <<'PY'
import json,sys,glob
for f in glob.glob(sys.argv[1]+"/*.json"):
    x=json.load(open(f)); x["probe_sha256"]=sys.argv[2]; json.dump(x,open(f,"w"))
PY
    fi
    clear_records
    out="$(PROBE="$root/$v.sh" runp --merge "$d"/*.json 2>&1)"; rc=$?
    printf '%s\n' "$rc" > "$root/$v.rc"; printf '%s\n' "$out" > "$root/$v.out"
  done
  if [[ "$(cat "$root/real.rc")" == "$6" ]] && grep -qF -- "$7" "$root/real.out" \
     && [[ "$(cat "$root/mut.rc")" == "$8" ]] && grep -qF -- "$9" "$root/mut.out" && ! grep -qF -- "${10}" "$root/mut.out"; then
    mred=$((mred+1)); echo "MUTATION-RED: $n"
  else echo "  FAIL [mutation $n not RED]: real rc=$(cat "$root/real.rc") want $6, needle '$7'; mutant rc=$(cat "$root/mut.rc") want $8 has '$9' lacks '${10}' ($(grep -m3 -E 'REFUSED|^  - |VERDICT' "$root/mut.out" | tr '\n' ' '))" >&2; mfails=$((mfails+1)); fi
}
# 1. the verdict rule dropped (any count of FAIL is "zero") -> one failing row in one group merges to COMPLETE, exit 0
shm fails-never-incomplete '(( fails == 0 )) || { echo "VERDICT: INCOMPLETE — $fails probe(s) failed;' '(( fails >= 0 )) || { echo "VERDICT: INCOMPLETE — $fails probe(s) failed;' "for x in docs:
    for r in docs[x]['rows']:
        if r['verdict']=='FAIL': r['verdict']='PASS'; r['evidence']=r['evidence'] or 'x'
docs['suite']['rows'][0]['verdict']='FAIL'" '' \
  1 "VERDICT: INCOMPLETE" 0 "VERDICT: COMPLETE" "VERDICT: INCOMPLETE"
# 2. the row-in-two-files rule dropped -> a row reported by two shards is no longer named
shm row-in-two-files-unchecked '    if len(fs) > 1:' '    if len(fs) > 99:' 'docs["static"]["rows"].append(dict(docs["suite"]["rows"][0]))' '' \
  1 "appears in 2 files" 1 "but is owned by" "appears in 2 files"
if (( mfails != 0 )); then echo "shard-b-selftest: FAIL -- ${mfails} mutation case(s) not RED" >&2; exit 1; fi
echo "shard-b-selftest: PASS -- $((CASES+mred)) case(s) incl. ${mred} mutation case(s)"
