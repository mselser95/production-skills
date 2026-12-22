#!/usr/bin/env bash
# mutant-lib-selftest.sh -- scripts/tests/lib/mutant.sh (p748): every refusal of mut_make / mut_expect has its own case with an exact
#   outcome (rc and the exact message): anchor 0 times, anchor 2 times, empty result, identical result, duplicate hash, stillborn .sh and
#   .py, wrong rc, wrong text; plus the accepted path. MUTATIONS OF THE HELPER ITSELF: a copy of the lib with the exactly-once check, the cmp
#   guard, the duplicate-hash check or the parse guard neutered accepts the bad mutant that the real lib refuses (`MUTATION-RED: <name>` on
#   the caught branch); a CRASH copy (syntax error planted) and a NEUTER copy (replacement == anchor) must each be refused, never RED.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; synthetic fixtures, no ratified clause behind the exact messages.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$root/scripts/tests/lib/mutant.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/mutlibst.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
# shellcheck source=lib/mutant.sh
. "$LIB"
fresh() { MUT_STATE="$T/state.$1"; mkdir -p "$MUT_STATE"; export MUT_STATE; mut_init; }
printf 'echo one\necho two\necho two\n' > "$T/s2.sh"
printf 'echo hello\n' > "$T/s1.sh"
printf 'x = 1\nprint(x)\n' > "$T/s.py"
mk() { local o; o="$("$@" 2>&1)"; echo "$?|$o"; }   # rc|stderr of a mut_make call

fresh a0; check "anchor 0 times is refused" "1|  FAIL [mutant d]: anchor occurs 0 times in $T/s1.sh, must be exactly once" "$(mk mut_make "$T/s1.sh" "$T/d" 'nope' 'x')"
check "  and leaves no mutant behind" "no" "$([ -e "$T/d" ] && echo yes || echo no)"
fresh a2; check "anchor 2 times is refused" "1|  FAIL [mutant d]: anchor occurs 2 times in $T/s2.sh, must be exactly once" "$(mk mut_make "$T/s2.sh" "$T/d" 'echo two' 'echo 2')"
fresh em; check "empty result is refused" "1|  FAIL [mutant d]: the mutant is empty" "$(mk mut_make "$T/s1.sh" "$T/d" $'echo hello\n' '')"
fresh id; check "identical result is refused" "1|  FAIL [mutant d]: the mutant is byte-identical to $T/s1.sh (equivalent)" "$(mk mut_make "$T/s1.sh" "$T/d" 'echo hello' 'echo hello')"
fresh du
check "first copy of a mutant is accepted" "0|" "$(mk mut_make "$T/s1.sh" "$T/d1.sh" 'hello' 'bye')"
h="$(_mut_sha "$T/d1.sh")"
check "duplicate hash is refused" "1|  FAIL [mutant d2.sh]: duplicate mutant (sha256 $h already produced in this run)" "$(mk mut_make "$T/s1.sh" "$T/d2.sh" 'hello' 'bye')"
fresh sb; check "stillborn .sh is refused" "1|  FAIL [mutant d.sh]: stillborn: bash -n rejects it" "$(mk mut_make "$T/s1.sh" "$T/d.sh" 'hello' 'hello ( ;; fi')"
fresh sp; check "stillborn .py is refused" "1|  FAIL [mutant d.py]: stillborn: python3 -m py_compile rejects it" "$(mk mut_make "$T/s.py" "$T/d.py" 'print(x)' 'print(x')"
fresh ok1; check "a good .py mutant is accepted and differs" "0||differs" "$(mk mut_make "$T/s.py" "$T/g.py" 'x = 1' 'x = 2')|$(cmp -s "$T/s.py" "$T/g.py" || echo differs)"

# p768: an anchor INSIDE an embedded awk / python3 -c program passes bash -n; the embedded program is parsed too.
printf '#!/usr/bin/env bash\nawk '"'"'BEGIN { print "a" }\nEND { print "b" }'"'"' /dev/null\npython3 -c '"'"'print(1)\nprint(2)'"'"'\n' > "$T/e.sh"
fresh ea; check "stillborn awk program is refused" "1|  FAIL [mutant d.sh]: stillborn: embedded awk program (lines 2-3) does not parse" "$(mk mut_make "$T/e.sh" "$T/d.sh" 'print "a" }' 'print "a" ')"
fresh ep; check "stillborn python3 -c program is refused" "1|  FAIL [mutant d.sh]: stillborn: embedded py program (lines 4-5) does not parse" "$(mk mut_make "$T/e.sh" "$T/d.sh" 'print(2)' 'print(2')"
fresh ev; check "a valid awk mutant is accepted" "0|" "$(mk mut_make "$T/e.sh" "$T/d.sh" 'print "b"' 'print "c"')"
fresh ev2; check "a valid python3 -c mutant is accepted" "0|" "$(mk mut_make "$T/e.sh" "$T/d.sh" 'print(2)' 'print(3)')"

check "mut_expect right rc and text prints MUTATION-RED" "MUTATION-RED: n1" "$(mut_expect n1 3 'foo' -- bash -c 'echo foo bar; exit 3')"
w="$(mut_expect n2 3 'foo' -- bash -c 'echo foo; exit 0' 2>&1; echo "rc=$?")"
check "mut_expect wrong rc is refused" "  FAIL [mutation n2 not RED]: want rc=3 text='foo'; got rc=0 output='foo'
rc=1" "$w"
w="$(mut_expect n3 0 'foo' -- bash -c 'echo bar; exit 0' 2>&1; echo "rc=$?")"
check "mut_expect wrong text is refused" "  FAIL [mutation n3 not RED]: want rc=0 text='foo'; got rc=0 output='bar'
rc=1" "$w"
w="$(mut_expect n4 0 '' -- bash -c 'echo bar' 2>&1; echo "rc=$?")"
check "mut_expect empty wanted text is refused" "1" "${w##*rc=}"

# --- the helper's own mutations. The probe asks one refusal question of whatever lib it is given.
cat > "$T/probe.sh" <<'PROBE'
#!/usr/bin/env bash
# usage: probe.sh LIB DIR CASE ; prints REFUSED or ACCEPTED for one bad mutant request
lib="$1"; d="$2"; c="$3"
. "$lib"
MUT_STATE="$d/st"; mkdir -p "$MUT_STATE"; export MUT_STATE; mut_init
printf 'echo one\necho two\necho two\n' > "$d/p.sh"
case "$c" in
  count)  mut_make "$d/p.sh" "$d/o.sh" 'echo two' 'echo 2' 2>/dev/null ;;
  cmp)    mut_make "$d/p.sh" "$d/o.sh" 'echo one' 'echo one' 2>/dev/null ;;
  dup)    mut_make "$d/p.sh" "$d/o1.sh" 'echo one' 'echo 1' 2>/dev/null; mut_make "$d/p.sh" "$d/o.sh" 'echo one' 'echo 1' 2>/dev/null ;;
  embed)  printf 'awk '"'"'BEGIN { print 1 }'"'"' /dev/null\n' > "$d/p.sh"; mut_make "$d/p.sh" "$d/o.sh" 'print 1 }' 'print 1 ' 2>/dev/null ;;
  parse)  mut_make "$d/p.sh" "$d/o.sh" 'echo one' 'echo ( ;; fi' 2>/dev/null ;;
esac && echo ACCEPTED || echo REFUSED
PROBE
lm() { # NAME CASE ANCHOR REPLACEMENT : mutate the lib, prove the real lib refuses and the mutant lib accepts
  fresh "m$1"
  check "helper mutant $1: real lib refuses" "REFUSED" "$(bash "$T/probe.sh" "$LIB" "$T/pr.$1" "$2" 2>&1 | tail -n 1)"
  if mut_make "$LIB" "$T/lib-$1.sh" "$3" "$4"; then
    mut_expect "helper-$1" 0 ACCEPTED -- bash "$T/probe.sh" "$T/lib-$1.sh" "$T/pm.$1" "$2" || bad=$((bad + 1))
    # CRASH: a syntax error planted in the same replacement must be refused as stillborn, never become a RED mutant
    check "helper mutant $1: CRASH variant is refused (stillborn)" "1" "$(mut_make "$LIB" "$T/crash-$1.sh" "$3" "$4"$'\n@@@ ( syntax error' >/dev/null 2>&1; echo $?)"
    # NEUTER: replacement == anchor is refused as identical
    check "helper mutant $1: NEUTER variant is refused (identical)" "1" "$(mut_make "$LIB" "$T/neuter-$1.sh" "$3" "$3" >/dev/null 2>&1; echo $?)"
  else bad=$((bad + 1)); echo "FAIL helper mutant $1 could not be built"; fi
  ok=$((ok + 1))
}
lm exactly-once count '[ "$n" = 1 ] ||' '[ "$n" -ge 0 ] ||'
lm cmp-guard cmp 'cmp -s "$src" "$dst" &&' 'false &&'
lm dup-hash dup 'if [ "$n" != 0 ]; then' 'if false; then'
lm parse-guard parse '*.sh) mutant_parses "$dst" >/dev/null 2>&1 ||' '*.sh) true ||'
lm embedded-guard embed 'n="$(_mut_embedded_check "$src" "$dst")" ||' 'n="$(true)" ||'
# a lib that really crashes (raw append, bypassing mut_make) must NOT print MUTATION-RED: the probe prints nothing
{ cat "$LIB"; echo '@@@ ( syntax error'; } > "$T/lib-crash.sh"
w="$(mut_expect crash-lib 0 ACCEPTED -- bash "$T/probe.sh" "$T/lib-crash.sh" "$T/pc" count 2>&1; echo "rc=$?")"
check "a crashing helper mutant is never MUTATION-RED" "1" "${w##*rc=}"
check "  and prints no MUTATION-RED line" "0" "$(printf '%s' "$w" | grep -c '^MUTATION-RED')"

echo "$ok ok, $bad failed"
[[ "$bad" == 0 ]]
