#!/usr/bin/env bash
# run-once-fail-lines-selftest.sh -- a QUIET failure shows WHICH case failed, not only the last 20 lines.
# scripts/run-once.sh --quiet prints every capture line that is a failing case -- `FAIL ` or `FAIL:` at
# column 0 or after blanks; a suite that reports failures another way shows only its tail -- (the first 50, then one
# "... N more FAIL line(s) omitted" line) before the tail; the Makefile `invariants` recipe does the
# same from ONE run of each invariant script (no second run to get the output).
# provenance: candidate; ttl: 2027-02-27; pinning: true
# Hermetic: a scratch git repo with a copy of run-once.sh, fake suites, and `make -C <scratch> -f
# <Makefile copy> invariants` driving the REAL recipe against a scratch verification/ratified/.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_MAX_AGE MAKEFLAGS MFLAGS
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
# every inner run gets its OWN temp dir: under `make selftests` this suite runs nested inside an outer
# run-once whose capture file lives in the shared temp dir and must not be counted as ours
mkdir "$T/tmp" || exit 2
export TMPDIR="$T/tmp"
left() { find "$T/tmp" -mindepth 1 | wc -l | tr -d ' '; }   # entries a run left in its own temp dir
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
# the two other failure-line forms of this repo's suites, and look-alikes that must NOT be pulled up
{ echo '#!/usr/bin/env bash'; echo 'for i in $(seq 1 60); do echo "  ok   case $i"; done'
  echo 'echo "  FAIL indented needle expected=1 actual=2"'; echo 'for i in $(seq 1 60); do echo "  ok   late $i"; done'
  echo 'exit 1'; } >"$T/fx/indented.sh"
{ echo '#!/usr/bin/env bash'; echo 'for i in $(seq 1 60); do echo "  ok   case $i"; done'
  echo 'echo "FAIL: colon needle"'; echo 'for i in $(seq 1 60); do echo "  ok   late $i"; done'
  echo 'exit 1'; } >"$T/fx/colon.sh"
{ echo '#!/usr/bin/env bash'; echo 'echo "  ok   mutant: drop the check -> RED"'; echo 'echo "299 ok, 0 failed"'
  echo 'echo "FAILED_COUNT=0"'; echo 'echo "FAILURES:"'; echo 'for i in $(seq 1 60); do echo "  ok   late $i"; done'
  echo 'exit 1'; } >"$T/fx/lookalike.sh"
mkdir "$T/fakebin"; printf '#!/bin/sh\nexit 1\n' >"$T/fakebin/awk"; chmod +x "$T/fakebin/awk"   # a filter that fails
mkdir "$T/fakebin-mk"; printf '#!/bin/sh\nexit 1\n' >"$T/fakebin-mk/mktemp"; chmod +x "$T/fakebin-mk/mktemp"   # mktemp that fails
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
check "many: line 51 is the omitted count (30)" "... 30 more FAIL line(s) omitted" "$(sed -n 51p <<<"$out")"
check "many: case-51 is not printed in the FAIL block" 0 "$(head -n 51 <<<"$out" | grep -c 'case-51$')"
check "many: the tail follows the FAIL block" 1 "$(sed -n '52,$p' <<<"$out" | grep -c 'tail 30')"

rm -f "$T/real/res.tsv"; out=$(q real "$T/fx/silent.sh"); rc=$(<"$T/rc")
check "silent: a failing suite that prints nothing exits 1 without crashing" "1" "$rc"
check "silent: ...and prints nothing" "" "$out"
check "silent: ...and is still recorded" 1 "$(wc -l <"$T/real/res.tsv" | tr -d ' ')"

out=$(q real "$T/fx/pass.sh"); rc=$(<"$T/rc")
check "pass: exit 0" 0 "$rc"
check "pass: nothing printed in quiet mode" "" "$out"
check "pass: no capture file is left behind (in this suite's own temp dir)" 0 "$(left)"
check "needle/many runs left no capture file either" 0 "$(left)"

out=$(q real "$T/fx/indented.sh"); rc=$(<"$T/rc")
check "indented: the '  FAIL' line from the middle comes first" "  FAIL indented needle expected=1 actual=2" "$(head -n1 <<<"$out")"
check "indented: exit code 1" 1 "$rc"
out=$(q real "$T/fx/colon.sh")
check "colon: the 'FAIL:' line from the middle comes first" "FAIL: colon needle" "$(head -n1 <<<"$out")"
out=$(q real "$T/fx/lookalike.sh")
check "lookalike: 'ok mutant -> RED' is not pulled up (only in the tail window or absent)" 0 "$(grep -c 'mutant: drop' <<<"$out")"
check "lookalike: '299 ok, 0 failed' is not pulled up" 0 "$(grep -c '299 ok' <<<"$out")"
check "lookalike: 'FAILED_COUNT=0' is not pulled up" 0 "$(grep -c 'FAILED_COUNT' <<<"$out")"
check "lookalike: 'FAILURES:' is not pulled up" 0 "$(grep -c 'FAILURES' <<<"$out")"
check "lookalike: the output is exactly the 20-line tail" 20 "$(wc -l <<<"$out" | tr -d ' ')"
out=$(PATH="$T/fakebin:$PATH" q real "$T/fx/needle.sh"); rc=$(<"$T/rc")
check "failing filter: the tail is still printed" 1 "$(grep -c '^299 ok, 1 failed' <<<"$out")"
check "failing filter: exit code is still the suite's (1)" 1 "$rc"
check "indented/colon/lookalike/failing-filter runs left no capture file" 0 "$(left)"

# ---- one pattern: run-once.sh and the Makefile recipe carry the same filter text ----------------------
pat() { grep -o "awk '/[^/]*/" "$1" | sort -u; }
check "the FAIL-line pattern is the same text in run-once.sh and the Makefile" "$(pat "$root/scripts/run-once.sh")" "$(pat "$root/Makefile")"
check "...and it is the indented-or-not, 'FAIL ' or 'FAIL:' form" "awk '/^[ \\t]*FAIL[ :]/" "$(pat "$root/Makefile")"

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
check "invariants: no capture file is left behind after a failure" 0 "$(left)"
mkinv inv-ok "$root/Makefile"; echo x >>"$T/inv-ok/runs"   # already ran once: passes
out=$(runinv inv-ok); rc=$(<"$T/rc")
check "invariants: a passing script gives exit 0 and the 'hold' line" "0 1" "$rc $(grep -c 'invariants: 1 ratified invariant(s) hold' <<<"$out")"
check "invariants: no capture file is left behind after a pass" 0 "$(left)"
mkinv inv-fakeawk "$root/Makefile"
out=$(PATH="$T/fakebin:$PATH" runinv inv-fakeawk); rc=$(<"$T/rc")
check "invariants: a failing filter still prints the tail and exits non-zero" "1 1" "$(grep -c 'after 30' <<<"$out") $([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check "invariants: ...and leaves no capture file" 0 "$(left)"
mkinv inv-nomk "$root/Makefile"
out=$(PATH="$T/fakebin-mk:$PATH" runinv inv-nomk); rc=$(<"$T/rc")
check "invariants: a failing mktemp gives a clear message and exit 2" "1 2" "$(grep -c 'mktemp failed' <<<"$out") $rc"
check "invariants: ...and the script never ran" 0 "$(wc -l <"$T/inv-nomk/runs" | tr -d ' ')"

# ---- mutants: patch a copy, RED against the real scenario, with a GREEN control -----------------------
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
mutate() {  # $1 = src file, $2 = dst file, $3 = old text, $4 = new text ("" = identity control)
  local s; s=$(<"$1"); if [ -n "$3" ]; then sub1_ "$s" "$3" "$4"; s=$REPLY; fi; printf '%s\n' "$s" >"$2"
  if [ -n "$3" ] && cmp -s "$1" "$2"; then echo "PATCH-DID-NOT-APPLY"; return 1; fi
}
scen_run() {  # needle shown? -> 1/0
  mkrepo "$1" "$2"; out=$(q "$1" "$T/fx/needle.sh"); grep -c '^FAIL the needle' <<<"$out"
}
mutate "$root/scripts/run-once.sh" "$T/ro-ctl.sh" "" "" ; check "mutant run-once control (unmutated copy): needle shown" 1 "$(scen_run ctl "$T/ro-ctl.sh")"
awkline=$(grep -F "awk '/^[ \\t]*FAIL" "$root/scripts/run-once.sh" | head -n1)
mutate "$root/scripts/run-once.sh" "$T/ro-mut.sh" "$awkline" ":"; mrc=$?
f0=$FAILED
check "mutant run-once: FAIL-line printing removed -> needle NOT shown (RED)" "0 0" "$mrc $(scen_run mut "$T/ro-mut.sh")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: fail-line-print-removed"
scen_ind() {  # indented needle shown? -> 1/0
  mkrepo "$1" "$2"; out=$(q "$1" "$T/fx/indented.sh"); grep -c '^  FAIL indented needle' <<<"$out"
}
check "mutant run-once control: indented needle shown" 1 "$(scen_ind ctl2 "$T/ro-ctl.sh")"
mutate "$root/scripts/run-once.sh" "$T/ro-col0.sh" "awk '/^[ \\t]*FAIL[ :]/" "awk '/^FAIL/"; mrc=$?
f0=$FAILED
check "mutant run-once: pattern reverted to ^FAIL -> indented needle NOT shown (RED)" "0 0" "$mrc $(scen_ind col0 "$T/ro-col0.sh")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: pattern-col0-run-once"

scen_inv() {  # runs of the invariant script after one `make invariants`
  mkinv "$1" "$2"; runinv "$1" >/dev/null; wc -l <"$T/$1/runs" | tr -d ' '
}
mutate "$root/Makefile" "$T/ctl.mk" "" ""; check "mutant invariants control (unmutated copy): script ran once" 1 "$(scen_inv mk-ctl "$T/ctl.mk")"
mutate "$root/Makefile" "$T/mut.mk" 'else echo FAIL;' 'else echo FAIL; bash "$$t" >"$$out" 2>&1;'; mrc=$?
f0=$FAILED
check "mutant invariants: recipe re-runs on failure -> script ran twice (RED)" "0 2" "$mrc $(scen_inv mk-mut "$T/mut.mk")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: recipe-reruns-on-failure"

# scenario of the recipe: one failing run, one passing run, one failing run with a failing filter; prints
# "<needle shown> <tail shown> <entries left in the temp dir after a failing + a passing run> <tail shown when the filter fails>"
scen_mk() {
  local d="$1" mk="$2" o a b c e
  rm -rf "$T/tmp" && mkdir "$T/tmp"
  mkinv "$d-f" "$mk"; o=$(runinv "$d-f")
  a=$(grep -c '^FAIL the real invariant output' <<<"$o"); b=$(grep -c 'after 30' <<<"$o")
  mkinv "$d-p" "$mk"; echo x >>"$T/$d-p/runs"; runinv "$d-p" >/dev/null
  c=$(left)
  mkinv "$d-a" "$mk"; e=$(PATH="$T/fakebin:$PATH" runinv "$d-a" | grep -c 'after 30')
  echo "$a $b $c $e"
}
scen_mk_ind() {  # an invariant whose failing case is INDENTED: shown? -> 1/0
  mkinv "$1" "$2"
  printf '#!/usr/bin/env bash\necho "  FAIL indented real"\nfor i in $(seq 1 30); do echo "  ok   after $i"; done\nexit 1\n' >"$T/$1/verification/ratified/inv-first-run-fails.sh"
  runinv "$1" | grep -c '^  FAIL indented real'
}
mutate "$root/Makefile" "$T/ctl2.mk" "" ""
check "mutant recipe control (unmutated copy): needle, tail, clean temp dir, tail with a failing filter" "1 1 0 1" "$(scen_mk c2 "$T/ctl2.mk")"
check "mutant recipe control: indented FAIL line shown" 1 "$(scen_mk_ind c2i "$T/ctl2.mk")"
mutate "$root/Makefile" "$T/norm.mk" 'then echo ok; rm -f "$$out";' 'then echo ok;'; mrc=$?
f0=$FAILED
check "mutant recipe: rm -f removed on the SUCCESS path -> temp file leaks (RED)" "0 1 1 1 1" "$mrc $(scen_mk m1 "$T/norm.mk")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: rm-removed-success-path"
mutate "$root/Makefile" "$T/notail.mk" 'tail -n 20 "$$out" || true; ' ''; mrc=$?
f0=$FAILED
check "mutant recipe: tail -n 20 removed -> the tail is missing (RED)" "0 1 0 0 0" "$mrc $(scen_mk m2 "$T/notail.mk")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: tail-removed"
mutate "$root/Makefile" "$T/col0.mk" "awk '/^[ \\t]*FAIL[ :]/" "awk '/^FAIL/"; mrc=$?
f0=$FAILED
check "mutant recipe: pattern reverted to ^FAIL -> indented FAIL line not shown (RED)" "0 0" "$mrc $(scen_mk_ind mk-ind "$T/col0.mk")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: pattern-col0-recipe"
mutate "$root/Makefile" "$T/noor.mk" '"$$out" || true; tail -n 20' '"$$out"; tail -n 20'; mrc=$?
f0=$FAILED
check "mutant recipe: '|| true' removed from the filter -> a failing filter aborts before the tail (RED)" "0 1 1 0 0" "$mrc $(scen_mk m3 "$T/noor.mk")"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: or-true-removed"

echo "$((CASES-FAILED)) ok, $FAILED failed"
(( FAILED == 0 ))
