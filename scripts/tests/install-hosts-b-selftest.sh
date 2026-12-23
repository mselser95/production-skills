#!/usr/bin/env bash
# install-hosts-b-selftest.sh -- part b of the install-hosts selftest (the ownership table of the core lists its cases).
# The engine and the ownership table (one owner per case, checked in every part) are lib/install-hosts-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
# MUTATION CASES (p726): the ownership rule of the engine is the gate here; each mutant is ONE planted change in its OWN copy of the engine, and the copy
# lives INSIDE its own root (<tmp>/m-<name>) next to the table it judges (the engine reads itself). The anchor must hit exactly once, the copy must PARSE
# (bash -n), and the real copy and the mutant must print EXACTLY the expected rc plus text; a crash is not RED.
# shellcheck disable=SC2016,SC2154,SC1091  # anchors are program text, not expansions; ok/bad/skipped are the sourced engine's counters
mfails=0
mtmp="$(mktemp -d "${TMPDIR:-/tmp}/ihb-mut.XXXXXX")" || exit 2
mutant() { # name anchor replacement awk-program-making-the-real-input real-want mutant-want
  local md="$mtmp/m-$1" r m rr mr
  mkdir -p "$md"
  awk "$4" "$HERE/lib/install-hosts-core.sh" >"$md/real.sh"
  if ! MA="$2" MB="$3" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["MA"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["MB"]))' || cmp -s "$md/real.sh" "$md/mut.sh"; then
    echo "  FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)" >&2; mfails=$((mfails+1)); return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/mut.sh" 2>/dev/null; then echo "  FAIL [mutation $1]: the mutant does not parse" >&2; mfails=$((mfails+1)); return 0; fi
  mkdir -p "$md/real" "$md/mut"; mv "$md/real.sh" "$md/real/install-hosts-core.sh"; mv "$md/mut.sh" "$md/mut/install-hosts-core.sh"
  r="$(SELFTEST_OWNERSHIP_ONLY=1 SELFTEST_PART='' SELFTEST_ONLY='' bash "$md/real/install-hosts-core.sh" 2>&1)"; rr=$?
  m="$(SELFTEST_OWNERSHIP_ONLY=1 SELFTEST_PART='' SELFTEST_ONLY='' bash "$md/mut/install-hosts-core.sh" 2>&1)"; mr=$?
  local red=0
  if [[ "$rr:$r" == "$5" && "$mr:$m" == "$6" ]]; then red=1; fi
  if (( red )); then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='${rr}:${r}' want '$5'; mutant='${mr}:${m}' want '$6'" >&2; mfails=$((mfails+1)); fi
}
lt='<' # kept out of the source text: the mutation strings carry no literal process substitution (tmp-hygiene)
# 1. the "owned twice" refusal dropped -> a case two parts both run is called fine
mutant owned-twice-ignored 'dup="$(uniq -d <<<"$owned")"' 'dup=""' \
  '{print} /^#own c_usage /{print}' \
  '1:FAIL ownership: owned twice: c_usage ' '0:ownership: ok'
# 2. the "owned by no part" refusal dropped -> a case no part runs falls out of the union unseen
mutant owned-by-no-part-ignored 'miss="$(comm -23 '"$lt"'(printf '"'"'%s\n'"'"' "$used") '"$lt"'(uniq <<<"$owned"))"' 'miss=""' \
  '!/^#own c_usage /' \
  '1:FAIL ownership: owned by no part: c_usage ' '0:ownership: ok'
# 3. the "owned but run by no case" refusal dropped -> a row for a case nothing runs stays
mutant stray-row-ignored 'extra="$(comm -13 '"$lt"'(printf '"'"'%s\n'"'"' "$used") '"$lt"'(uniq <<<"$owned"))"' 'extra=""' \
  '{print} /^#own c_usage /{print "#own c_no_such_case a"}' \
  '1:FAIL ownership: owned but run by no case: c_no_such_case ' '0:ownership: ok'
rm -rf "$mtmp"
. "$HERE/lib/install-hosts-core.sh"
mrc=$?
if (( mfails != 0 )); then echo "install-hosts-b selftest: ${mfails} mutation case(s) failed" >&2; exit 1; fi
# shellcheck disable=SC2154
echo "install-hosts-b selftest (core cases plus 3 mutation cases): $((ok + 3)) ok, ${bad} failed, ${skipped} skipped"
exit "$mrc"
