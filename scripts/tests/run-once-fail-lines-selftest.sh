#!/usr/bin/env bash
# run-once-fail-lines-selftest.sh -- a QUIET failure shows WHICH case failed, not only the last 20 lines.
# scripts/run-once.sh --quiet prints every capture line starting with FAIL (the first 50, then one
# "... N more FAIL line(s) omitted" line) before the tail; the Makefile `invariants` recipe does the
# same from ONE run of each invariant script (no second run to get the output).
# provenance: candidate; ttl: 2027-02-27; pinning: true
# Hermetic: a scratch git repo with a copy of run-once.sh, fake suites, and `make -C <scratch> -f
# <Makefile copy> invariants` driving the REAL recipe against a scratch verification/ratified/.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_MAX_AGE MAKEFLAGS MFLAGS
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-72s %s\n' "$1" "$3"
  else printf '  FAIL %-72s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }

# ---- fixtures: fake suites ------------------------------------------------------------------
mkdir -p "$T/fx"
{ echo '#!/usr/bin/env bash'; echo 'for i in $(seq 1 300); do echo "  ok   case $i"; done'
  echo 'echo "FAIL the needle expected=1 actual=2"'; echo 'for i in $(seq 1 100); do echo "  ok   late $i"; done'
  echo 'echo "299 ok, 1 failed"'; echo 'exit 1'; } >"$T/fx/needle.sh"
{ echo '#!/usr/bin/env bash'; echo 'for i in $(seq 1 80); do echo "FAIL case-$i"; done'
  echo 'for i in $(seq 1 30); do echo "  ok   tail $i"; done'; echo 'exit 1'; } >"$T/fx/many.sh"
printf '#!/usr/bin/env bash\nexit 1\n' >"$T/fx/silent.sh"
printf '#!/usr/bin/env bash\nfor i in 1 2 3; do echo "  ok   case $i"; done\necho "3 ok, 0 failed"\n' >"$T/fx/pass.sh"

# ---- run-once: a scratch repo per variant of the script ------------------------------------------
mkrepo() {  # $1 = name, $2 = path of the run-once.sh to install
  local d="$T/$1"; mkdir -p "$d/scripts"; cp "$2" "$d/scripts/run-once.sh"
  git -C "$d" init -q . && git -C "$d" add -A && git -C "$d" -c user.email=t@t -c user.name=t commit -q -m base || exit 2
}
q() {  # $1 = repo name, rest = fake suite; quiet run, stdout+stderr, rc in $RC
  local d="$T/$1"; shift
  (cd "$d" && EVIDENCE_RESULTS="$d/res.tsv" EVIDENCE_RUN_ID=r1 bash scripts/run-once.sh --quiet g -- bash "$@" 2>&1; echo $? >"$T/rc")
}
mkrepo real "$root/scripts/run-once.sh"

out=$(q real "$T/fx/needle.sh"); rc=$(<"$T/rc")
check "needle: exit code is the suite's (1)" 1 "$rc"
check "needle: the FAIL line from the middle is shown" 1 "$(grep -c '^FAIL the needle' <<<"$out")"
check "needle: the summary line (tail) is shown" 1 "$(grep -c '^299 ok, 1 failed' <<<"$out")"
check "needle: the FAIL line comes BEFORE the tail" "FAIL the needle expected=1 actual=2" "$(head -n1 <<<"$out")"
check "needle: an ok line outside the tail is not dumped" 0 "$(grep -c 'case 150' <<<"$out")"
check "needle: nothing is omitted when one FAIL line exists" 0 "$(grep -c 'omitted' <<<"$out")"

out=$(q real "$T/fx/many.sh"); rc=$(<"$T/rc")
check "many: exit code 1" 1 "$rc"
check "many: exactly 50 distinct FAIL lines come first (head -n 50)" 50 "$(head -n 50 <<<"$out" | grep -c '^FAIL case-')"
check "many: the 50th is case-50, in order" "FAIL case-50" "$(sed -n 50p <<<"$out")"
check "many: line 51 is the omitted count (30)" "… 30 more FAIL line(s) omitted" "$(sed -n 51p <<<"$out")"
check "many: case-51 is not printed in the FAIL block" 0 "$(head -n 51 <<<"$out" | grep -c 'case-51$')"
check "many: the tail follows the FAIL block" 1 "$(sed -n '52,$p' <<<"$out" | grep -c 'tail 30')"

rm -f "$T/real/res.tsv"; out=$(q real "$T/fx/silent.sh"); rc=$(<"$T/rc")
check "silent: a failing suite that prints nothing exits 1 without crashing" "1" "$rc"
check "silent: ...and prints nothing" "" "$out"
check "silent: ...and is still recorded" 1 "$(wc -l <"$T/real/res.tsv" | tr -d ' ')"

out=$(q real "$T/fx/pass.sh"); rc=$(<"$T/rc")
check "pass: exit 0" 0 "$rc"
check "pass: nothing printed in quiet mode" "" "$out"
check "pass: no capture file is left behind" 0 "$(find "$T/real" "${TMPDIR:-/tmp}" -maxdepth 1 -name 'run-once.*' -newer "$T/fx/pass.sh" 2>/dev/null | wc -l | tr -d ' ')"

# ---- invariants: the REAL recipe, run once ------------------------------------------------------
mkinv() {  # $1 = scratch dir name, $2 = Makefile copy
  local d="$T/$1"; mkdir -p "$d/verification/ratified"; : >"$d/runs"
  printf '#!/usr/bin/env bash\necho x >>"$(dirname "$0")/../../runs"\nif [ "$(wc -l <"$(dirname "$0")/../../runs")" -le 1 ]; then\n  for i in $(seq 1 40); do echo "  ok   step $i"; done\n  echo "FAIL the real invariant output"\n  for i in $(seq 1 30); do echo "  ok   after $i"; done\n  exit 1\nfi\necho "second run passed"\n' >"$d/verification/ratified/inv-first-run-fails.sh"
  cp "$2" "$d/Makefile"
}
runinv() { (cd "$T/$1" && make -s -f Makefile invariants 2>&1; echo $? >"$T/rc"); }
mkinv inv-real "$root/Makefile"
out=$(runinv inv-real); rc=$(<"$T/rc")
check "invariants: a script failing on its first run is reported failed (non-zero)" 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check "invariants: ...and it ran exactly once" 1 "$(wc -l <"$T/inv-real/runs" | tr -d ' ')"
check "invariants: ...its real FAIL line is shown" 1 "$(grep -c '^FAIL the real invariant output' <<<"$out")"
check "invariants: ...the row says FAIL" 1 "$(grep -c 'inv-first-run-fails.sh *FAIL' <<<"$out")"
check "invariants: no capture file is left behind" 0 "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' -newer "$T/fx/pass.sh" -user "$(id -u)" -exec grep -l 'the real invariant output' {} + 2>/dev/null | wc -l | tr -d ' ')"
mkinv inv-ok "$root/Makefile"; echo x >>"$T/inv-ok/runs"   # already ran once: passes
out=$(runinv inv-ok); rc=$(<"$T/rc")
check "invariants: a passing script gives exit 0 and the 'hold' line" "0 1" "$rc $(grep -c 'invariants: 1 ratified invariant(s) hold' <<<"$out")"

# ---- mutants: patch a copy, RED against the real scenario, with a GREEN control -----------------------
mutate() {  # $1 = src file, $2 = dst file, $3 = old text, $4 = new text ("" = identity control)
  local s; s=$(<"$1"); if [ -n "$3" ]; then s="${s/"$3"/"$4"}"; fi; printf '%s\n' "$s" >"$2"
  if [ -n "$3" ] && cmp -s "$1" "$2"; then echo "PATCH-DID-NOT-APPLY"; return 1; fi
}
scen_run() {  # needle shown? -> 1/0
  mkrepo "$1" "$2"; out=$(q "$1" "$T/fx/needle.sh"); grep -c '^FAIL the needle' <<<"$out"
}
mutate "$root/scripts/run-once.sh" "$T/ro-ctl.sh" "" "" ; check "mutant run-once control (unmutated copy): needle shown" 1 "$(scen_run ctl "$T/ro-ctl.sh")"
awkline=$(grep -F "awk '/^FAIL/" "$root/scripts/run-once.sh" | head -n1)
mutate "$root/scripts/run-once.sh" "$T/ro-mut.sh" "$awkline" ":"; mrc=$?
check "mutant run-once: FAIL-line printing removed -> needle NOT shown (RED)" "0 0" "$mrc $(scen_run mut "$T/ro-mut.sh")"

scen_inv() {  # runs of the invariant script after one `make invariants`
  mkinv "$1" "$2"; runinv "$1" >/dev/null; wc -l <"$T/$1/runs" | tr -d ' '
}
mutate "$root/Makefile" "$T/ctl.mk" "" ""; check "mutant invariants control (unmutated copy): script ran once" 1 "$(scen_inv mk-ctl "$T/ctl.mk")"
mutate "$root/Makefile" "$T/mut.mk" 'else echo FAIL;' 'else echo FAIL; bash "$$t" >"$$out" 2>&1;'; mrc=$?
check "mutant invariants: recipe re-runs on failure -> script ran twice (RED)" "0 2" "$mrc $(scen_inv mk-mut "$T/mut.mk")"

echo "$((CASES-FAILED)) ok, $FAILED failed"
(( FAILED == 0 ))
