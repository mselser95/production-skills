#!/usr/bin/env bash
# mirror-drift-check-selftest.sh -- scripts/mirror-drift-check.sh in throwaway roots (a copy of install.sh and of the 17 mirrored pairs).
# Proves: a clean root passes naming the pair count install.sh's `mirrors=(` array holds; ONE drifted mirror exits 1 naming exactly that
# pair; two drifted mirrors name both; a missing side is MIRROR MISSING; an install.sh without the array exits 2 (never a silent pass);
# --pairs prints one copy<TAB>original line per array entry. Mutants (each in its OWN fresh scratch root, anchor matching exactly once,
# cmp guard against an empty or identical mutant, bash -n parse guard, exact-outcome assertion): A the comparison neutered -> a drifted
# pair passes; B the pair list truncated to its first pair -> a drift in the LAST pair passes. Every mutant also runs as a CRASH (a syntax
# error planted after its replacement) and as a NEUTER (replacement == original); neither may print MUTATION-RED, else the suite FAILs.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$here/scripts/mirror-drift-check.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/mirrordrift-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}" >&2; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }
pairs="$(bash "$chk" --pairs)"; [ -n "$pairs" ] || { echo "FAIL: no pairs from the real check" >&2; exit 1; }
npairs="$(printf '%s\n' "$pairs" | wc -l | tr -d ' ')"
first_copy="$(printf '%s\n' "$pairs" | head -n 1 | cut -f1)"; first_orig="$(printf '%s\n' "$pairs" | head -n 1 | cut -f2)"
last_copy="$(printf '%s\n' "$pairs" | tail -n 1 | cut -f1)"; last_orig="$(printf '%s\n' "$pairs" | tail -n 1 | cut -f2)"
mkroot() { # [script] -> a fresh root holding the check (or the given script), install.sh and every pair side
  local d f s="${1:-$chk}"; d="$(mktemp -d "$work/root.XXXXXX")" || return 1
  mkdir -p "$d/scripts"; cp "$s" "$d/scripts/mirror-drift-check.sh"; cp "$here/install.sh" "$d/install.sh"
  printf '%s\n' "$pairs" | tr '\t' '\n' >"$work/pairlist.$$"
  while IFS= read -r f; do mkdir -p "$d/$(dirname "$f")"; cp "$here/$f" "$d/$f"; done <"$work/pairlist.$$"
  printf '%s' "$d"
}
run() { local d="$1"; shift; (cd "$d" && bash scripts/mirror-drift-check.sh "$@" 2>&1; echo "rc=$?"); }
r="$(mkroot)"; o="$(run "$r")"
[[ "$o" == *"$npairs mirrored pair(s) identical"* && "$o" == *rc=0 ]] && _rc=0 || _rc=1; check "clean root passes and counts $npairs pairs" "$_rc" "$o"
r="$(mkroot)"; printf '# drift\n' >>"$r/$first_copy"; o="$(run "$r")"
[[ "$o" == *rc=1 && "$o" == *"MIRROR DRIFT: $first_copy differs from $first_orig"* && "$(grep -c 'MIRROR DRIFT' <<<"$o")" == 1 ]] && _rc=0 || _rc=1; check "one drifted mirror exits 1 naming exactly that pair" "$_rc" "$o"
r="$(mkroot)"; printf '# drift\n' >>"$r/$first_copy"; printf '# drift\n' >>"$r/$last_orig"; o="$(run "$r")"
[[ "$o" == *rc=1 && "$o" == *"$first_copy differs"* && "$o" == *"$last_copy differs"* && "$(grep -c 'MIRROR DRIFT' <<<"$o")" == 2 ]] && _rc=0 || _rc=1; check "two drifts name both pairs" "$_rc" "$o"
r="$(mkroot)"; rm "$r/$last_copy"; o="$(run "$r")"
[[ "$o" == *rc=1 && "$o" == *"MIRROR MISSING: $last_copy"* ]] && _rc=0 || _rc=1; check "a missing side is MIRROR MISSING, exit 1" "$_rc" "$o"
r="$(mkroot)"; sed 's/^mirrors=(/mirrorz=(/' "$here/install.sh" >"$r/install.sh"; o="$(run "$r")"
[[ "$o" == *rc=2 && "$o" == *"could not derive any mirror"* ]] && _rc=0 || _rc=1; check "install.sh without the array exits 2" "$_rc" "$o"
r="$(mkroot)"; o="$(run "$r" --pairs)"
[[ "$o" == "$pairs"$'\n'rc=0 ]]; check "--pairs prints every array entry" $? "$o"
_mut_fail=0
mutant() { # name old new  (drifted case: the LAST pair drifted, so a truncated list misses it)
  local md s real m; md="$(mktemp -d "$work/m-$1.XXXXXX")" || return 1; s="$md/check.sh"
  if ! OLD="$2" NEW="$3" SRC="$chk" OUT="$s" python3 -I -c '
import os,sys
t=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if t.count(o)!=1: sys.exit(1)
open(os.environ["OUT"],"w").write(t.replace(o,os.environ["NEW"]))'; then echo "  FAIL [mutation $1 anchor]: not exactly one match" >&2; _mut_fail=$((_mut_fail+1)); return 1; fi
  if [ ! -s "$s" ] || cmp -s "$chk" "$s"; then echo "  FAIL [mutation $1 empty or identical mutant]" >&2; _mut_fail=$((_mut_fail+1)); return 1; fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$s" 2>/dev/null; then echo "  FAIL [mutation $1 parse]: the mutant does not parse" >&2; _mut_fail=$((_mut_fail+1)); return 1; fi
  real="$(mkroot)"; printf '# drift\n' >>"$real/$last_copy"; real="$(run "$real" | tail -n 1)"
  m="$(mkroot "$s")"; printf '# drift\n' >>"$m/$last_copy"; m="$(run "$m" | tail -n 1)"
  if [[ "$real" == rc=1 && "$m" == rc=0 ]]; then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='$real' want 'rc=1'; mutant='$m' want 'rc=0'" >&2; _mut_fail=$((_mut_fail+1)); fi
}
mcase() { # name old new
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] && _rc=0 || _rc=1; check "mutant $1 as a CRASH is refused" "$_rc" "${o:0:200}"
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]]; check "mutant $1 as a NEUTER is refused" $? "${o:0:200}"
}
mcase A-compare-neutered 'if ! cmp -s "$copy" "$orig"; then' 'if false; then'
mcase B-pair-list-truncated "awk -F: '{print \$1 \"\\t\" \$2}')" "awk -F: '{print \$1 \"\\t\" \$2}' | head -n 1)"
check "every mutant RED (none escaped)" "$_mut_fail" "$_mut_fail not RED"
echo "$ok ok, $bad failed"; [ "$bad" = 0 ]
