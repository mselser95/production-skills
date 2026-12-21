#!/usr/bin/env bash
# tmp-hygiene-check-selftest.sh -- scripts/tmp-hygiene-check.py on scratch fixture trees. Per pattern (bare mktemp, hardcoded tmp path,
#   process substitution) a NEW occurrence is RED, a templated mktemp / ${TMPDIR:-...} spelling is green; shebang-detected shell files are
#   scanned, .py files are not. RATCHET: a baselined occurrence is green (and survives a line shift: keys carry no line number), a changed
#   line is NEW, a baseline entry that no longer occurs is RED (STALE), --update drops stale entries and REFUSES while there is a new
#   finding (baseline byte-identical afterwards), an allowlist row without a reason is refused (exit 2), a stale allow row is RED.
#   MUTATIONS: per rule a copy of the checker with that rule disabled passes the fixture that breaks it; the exact outcome is compared
#   (exit code AND the exact FAIL-line count for that rule) and `MUTATION-RED: <name>` is printed on the caught path.
#   The forbidden spellings are assembled from pieces below, so this file is itself clean under the checker.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is an operational finding, fixtures are synthetic.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/tmp-hygiene-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/tmphyg.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
MK='mk''temp'; TP='/tm''p/'; PS='<''('; XS='XXXX''XX'

mk() { rm -rf "$T/r"; mkdir -p "$T/r/scripts"; printf '#!/usr/bin/env bash\necho hi\n' > "$T/r/a.sh"; }
sut() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$T/r/${2:-a.sh}"; }
run() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r"; }
rc() { run >/dev/null 2>&1; echo $?; }
n() { run 2>/dev/null | grep -c "^FAIL $1 "; }
seed() { python3 -I -B "$chk" --root "$T/r" --keys > "$T/keys.txt" 2>/dev/null; { echo "# seed"; cat "$T/keys.txt"; } > "$T/r/scripts/tmp-hygiene-baseline.tsv"; }
bl="$T/r/scripts/tmp-hygiene-baseline.tsv"; al="$T/r/scripts/tmp-hygiene-allow.tsv"
upd() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --update; }

mk; check "clean tree: exit 0" 0 "$(rc)"

# --- the three patterns: a NEW occurrence is RED, exactly one FAIL of its rule
mk; sut "d=\$($MK)";            check "bare mktemp: RED" 1 "$(n mktemp)"
mk; sut "d=\$($MK -d)";         check "mktemp -d alone: RED" 1 "$(n mktemp)"
mk; sut "d=\$($MK -u)";         check "mktemp -u alone: RED" 1 "$(n mktemp)"
mk; sut "d=\$($MK -t foo)";     check "mktemp -t prefix, no template: RED" 1 "$(n mktemp)"
mk; sut "d=\$($MK -d \"\$TMPDIR/x.$XS\")"; check "templated mktemp -d: green" 0 "$(rc)"
mk; sut "f=\$($MK \"\${TMPDIR:-/tm''p}/x.$XS\")"; check "templated mktemp with TMPDIR fallback: green" 0 "$(rc)"
mk; sut "d=\$($MK -d) && $MK \"\$TMPDIR/x.$XS\""; check "bare mktemp beside a templated one: RED" 1 "$(n mktemp)"
mk; sut "cp x ${TP}scratch";    check "hardcoded tmp path: RED" 1 "$(n tmp)"
mk; sut "out=\"\${TMPDIR:-/tm''p}/x\""; check "TMPDIR fallback spelling: green" 0 "$(rc)"
mk; sut "diff $PS""sort a) b"; check "process substitution: RED" 1 "$(n procsub)"
mk; sut "echo \$((1 < (2)))";   check "arithmetic with a space before the paren: green" 0 "$(rc)"

# --- scope: shell files only
mk; printf '#!/bin/bash\nd=$(%s)\n' "$MK" > "$T/r/noext"; check "shebang-detected file without .sh: scanned" 1 "$(n mktemp)"
mk; printf '#!/usr/bin/env python3\nd = "%s"\n' "$MK" > "$T/r/tool"; check "python shebang: not scanned" 0 "$(rc)"
mk; printf 'x = "%s"\n' "$MK" > "$T/r/x.py"; check ".py file: not scanned" 0 "$(rc)"
mk; printf '# not shell\n%s\n' "$MK" > "$T/r/notes.txt"; check "text file with no shebang: not scanned" 0 "$(rc)"
mk; printf '#!/usr/bin/env bash\nd=$(%s \\\n  -d "$TMPDIR/x.%s")\n' "$MK" "$XS" > "$T/r/a.sh"; check "continued templated mktemp: green (joined)" 0 "$(rc)"

# --- ratchet
V1="d=\$($MK)"; V2="cp x ${TP}y"
mk; sut "$V1" a.sh; seed
check "baselined occurrence: exit 0" 0 "$(rc)"
sut "echo shifted
$V1" a.sh
check "baselined occurrence survives a line shift (no line numbers in keys)" 0 "$(rc)"
sut "$V1
$V2" a.sh
check "a NEW occurrence beside a baselined one: RED" 1 "$(rc)"
check "  ... and it is the tmp rule" 1 "$(n tmp)"
sut "d=\$($MK) # changed" a.sh
check "a changed baselined line is NEW (key hashes the line)" 1 "$(n mktemp)"
check "  ... and the old key is STALE" 1 "$(run 2>/dev/null | grep -c '^STALE ')"
sut "$V1
$V1" a.sh
check "a duplicate of a baselined line is NEW (occurrence index)" 1 "$(n mktemp)"
mk; sut "$V1" a.sh; seed; sut "echo clean" a.sh
check "stale baseline entry: RED exit 1" 1 "$(rc)"
check "stale baseline entry: STALE line" 1 "$(run 2>/dev/null | grep -c '^STALE ')"
before="$(cksum < "$bl")"; upd >/dev/null 2>&1; check "--update drops the stale entry: exit 0" 0 "$?"
check "--update then run: green" 0 "$(rc)"
check "--update shrank the file" 0 "$(grep -vc '^#' "$bl")"
mk; sut "$V1" a.sh; seed; sut "$V1
$V2" a.sh; before="$(cksum < "$bl")"
upd >"$T/u.out" 2>&1; check "--update with a new finding: REFUSED (exit 1)" 1 "$?"
check "--update refusal: baseline byte-identical" "$before" "$(cksum < "$bl")"
check "--update refusal says REFUSED" 1 "$(grep -c REFUSED "$T/u.out")"
mk; sut "$V1" a.sh
upd >/dev/null 2>&1; check "--update with no baseline file and a finding: refused" 1 "$([[ -e $bl ]] && echo 0 || echo 1)"
mk; sut "echo clean" a.sh; printf '# h\nmktemp\ta.sh\tdeadbeef0000#1\n' > "$bl"
upd >/dev/null 2>&1; check "--update never ADDS: a hand-made entry is only ever removed" 0 "$(grep -vc '^#' "$bl")"

# --- allowlist
mk; sut "# see $MK and ${TP}x in the docs" a.sh
python3 -I -B "$chk" --root "$T/r" --keys > "$T/k2.txt" 2>/dev/null
check "comment mentioning the patterns is a finding before the allowlist" 2 "$(wc -l < "$T/k2.txt" | tr -d ' ')"
{ while IFS= read -r k; do printf '%s\tcomment line, not a command\n' "$k"; done < "$T/k2.txt"; } > "$al"
check "allowlisted with reasons: green" 0 "$(rc)"
{ while IFS= read -r k; do printf '%s\n' "$k"; done < "$T/k2.txt"; } > "$al"
check "allowlist row WITHOUT a reason: refused (exit 2)" 2 "$(rc)"
{ while IFS= read -r k; do printf '%s\t \n' "$k"; done < "$T/k2.txt"; } > "$al"
check "allowlist row with a blank reason: refused (exit 2)" 2 "$(rc)"
{ while IFS= read -r k; do printf '%s\tcomment line, not a command\n' "$k"; done < "$T/k2.txt"; } > "$al"
sut "# edited $MK note" a.sh
check "edited allowlisted line is NEW (waiver bound to the text)" 1 "$(n mktemp)"
check "  ... and its waiver is STALE-ALLOW" 2 "$(run 2>/dev/null | grep -c '^STALE-ALLOW ')"

# --- mutations: the rule disabled in a copy must flip RED -> green. Exact outcome: exit code AND the FAIL count of that rule.
smut() { # name, switch, fixture fn, rule, mutated-switch-value
  local name="$1"
  python3 -I - "$chk" "$T/mut.py" "$2 = True" "$2 = False" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  if [[ $? != 0 ]]; then echo "FAIL mutant $name: switch not found in checker"; bad=$((bad + 1)); return; fi
  python3 -I -B -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[1] + ".pyc-check", doraise=True)' "$T/mut.py" 2>/dev/null || { echo "FAIL mutant $name: the mutant does not parse (a syntax error is not a catch)"; bad=$((bad + 1)); return; }
  "$3"
  local u m ur mr
  u="$(SCRIPT="$chk" n "$4")"; ur="$(SCRIPT="$chk" rc)"
  m="$(SCRIPT="$T/mut.py" n "$4")"; mr="$(SCRIPT="$T/mut.py" rc)"
  check "mutant $name: unmutated is RED with exactly 1 $4 FAIL" "1/1" "$u/$ur"
  check "mutant $name: mutated flips to green with 0 $4 FAIL" "0/0" "$m/$mr"
  if [[ "$u/$ur/$m/$mr" == "1/1/0/0" ]]; then echo "MUTATION-RED: $name"; fi
}
f_mk() { mk; sut "d=\$($MK -d)"; }
f_tp() { mk; sut "cp x ${TP}scratch"; }
f_ps() { mk; sut "diff $PS""sort a) b"; }
f_join() { mk; printf '#!/usr/bin/env bash\ncp x \\\n  %sscratch\n' "$TP" > "$T/r/a.sh"; printf '#!/usr/bin/env bash\ncp x \\\n  y\n' > "$T/r/b.sh"; }
smut mktemp-rule R_MKTEMP f_mk mktemp
smut tmp-rule R_TMP f_tp tmp
smut procsub-rule R_PROCSUB f_ps procsub

# reason mandatory: mutated checker accepts a reasonless row
f_reason() { mk; sut "# $MK note"; python3 -I -B "$chk" --root "$T/r" --keys > "$T/k3.txt"; while IFS= read -r k; do printf '%s\t \n' "$k"; done < "$T/k3.txt" > "$al"; }
f_reason
python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "(R_REASON and not c[3].strip())"
sys.exit(3) if a not in s else open(sys.argv[2], "w").write(s.replace(a, "False", 1))
PY
if [[ $? == 0 ]] && python3 -I -B -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[1] + ".pyc-check", doraise=True)' "$T/mut.py" 2>/dev/null; then
  check "mutant reason: unmutated refuses the reasonless row (exit 2)" 2 "$(SCRIPT="$chk" rc)"
  check "mutant reason: mutated accepts it (exit 0)" 0 "$(SCRIPT="$T/mut.py" rc)"
  [[ "$(SCRIPT="$chk" rc)/$(SCRIPT="$T/mut.py" rc)" == "2/0" ]] && echo "MUTATION-RED: reason-mandatory"
else echo "FAIL mutant reason: pattern not found in checker"; bad=$((bad + 1)); fi

# stale baseline entry must fail; mutated, it passes
f_stale() { mk; sut "d=\$($MK)"; seed; sut "echo clean"; }
f_stale
python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "stale = sorted(base - cur) if R_STALE else []"
sys.exit(3) if a not in s else open(sys.argv[2], "w").write(s.replace(a, "stale = []", 1))
PY
if [[ $? == 0 ]]; then
  check "mutant stale: unmutated RED (exit 1, one STALE)" "1/1" "$(SCRIPT="$chk" rc)/$(SCRIPT="$chk" run 2>/dev/null | grep -c '^STALE ')"
  check "mutant stale: mutated green (exit 0, no STALE)" "0/0" "$(SCRIPT="$T/mut.py" rc)/$(SCRIPT="$T/mut.py" run 2>/dev/null | grep -c '^STALE ')"
  [[ "$(SCRIPT="$chk" rc)/$(SCRIPT="$T/mut.py" rc)" == "1/0" ]] && echo "MUTATION-RED: stale-entry"
else echo "FAIL mutant stale: pattern not found in checker"; bad=$((bad + 1)); fi

# --update must refuse a new finding; mutated, it accepts one (exit 0)
f_upd() { mk; sut "$V1"; seed; sut "$V1
$V2"; }
f_upd
python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "if new and R_REFUSE:"
sys.exit(3) if a not in s else open(sys.argv[2], "w").write(s.replace(a, "if False:", 1))
PY
if [[ $? == 0 ]]; then
  check "mutant update: unmutated refuses the new finding (exit 1)" 1 "$(SCRIPT="$chk" upd >/dev/null 2>&1; echo $?)"
  check "mutant update: mutated accepts it (exit 0)" 0 "$(SCRIPT="$T/mut.py" upd >/dev/null 2>&1; echo $?)"
  [[ "$(SCRIPT="$chk" upd >/dev/null 2>&1; echo $?)/$(SCRIPT="$T/mut.py" upd >/dev/null 2>&1; echo $?)" == "1/0" ]] && echo "MUTATION-RED: update-refusal"
else echo "FAIL mutant update: pattern not found in checker"; bad=$((bad + 1)); fi

# join: a continued bare mktemp... covered by the templated-continuation case; mutated join sees the template line as a bare mktemp
f_jn() { mk; printf '#!/usr/bin/env bash\nd=$(%s \\\n  -d "$TMPDIR/x.%s")\n' "$MK" "$XS" > "$T/r/a.sh"; }
f_jn
python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "R_JOIN = True"
sys.exit(3) if a not in s else open(sys.argv[2], "w").write(s.replace(a, "R_JOIN = False", 1))
PY
if [[ $? == 0 ]]; then
  check "mutant join: unmutated green" 0 "$(SCRIPT="$chk" rc)"
  check "mutant join: mutated RED (the continuation is no longer joined)" 1 "$(SCRIPT="$T/mut.py" rc)"
  [[ "$(SCRIPT="$chk" rc)/$(SCRIPT="$T/mut.py" rc)" == "0/1" ]] && echo "MUTATION-RED: join"
else echo "FAIL mutant join: pattern not found in checker"; bad=$((bad + 1)); fi

echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
