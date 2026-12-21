#!/usr/bin/env bash
# clock-verdict-selftest.sh -- scripts/clock-verdict-check.py, the static probe that flags a selftest whose verdict depends on the
# wall clock: (1) `timeout <N>` with N < 30 whose rc 124/137/143 is read, (2) `sleep <N>` then an assertion with no wait loop,
# (3) a numeric elapsed-time comparison, (4) a bounded (>= 10 s) poll loop for a file/line with no liveness check of the emitting process. Fixtures per pattern (flagged and clean), the allowlist rules, the repo itself, and one
# mutant per pattern (dropping it must turn the matching fixture RED).
# Why: on 2026-12-14 about ten flakes shared one root cause, a verdict on a wall-clock bound that load breaks (`timeout 4` before a fake
# was ready, a 0.6 s cap, a 700 ms "exits at once"); the fixes were event-based. This keeps NEW ones out.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: the probe header (rules, allowlist, exit codes) -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
probe="$here/scripts/clock-verdict-check.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/clock-verdict.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { # <name> <want rc> <got rc> <text> [<needle>]
  if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 ${5:+needle '$5'} out: $(head -c 200 <<<"${4:-}")"; fi
}
run_probe() { local p="$1"; shift; out="$(python3 -I -B "$p" "$@" 2>&1)"; rc=$?; }
mk() { rm -rf "$tmp/t"; mkdir -p "$tmp/t/scripts/tests"; : >"$tmp/t/scripts/clock-verdict-allow.tsv"; }
put() { cat >"$tmp/t/scripts/tests/x-selftest.sh"; }
chk() { # <name> <flagged|clean> <rule> -- fixture on stdin
  mk; put; run_probe "$probe" --root "$tmp/t"
  if [[ "$2" == flagged ]]; then want "$1" 1 "$rc" "$out" "[$3]"; else want "$1" 0 "$rc" "$out" "0 findings"; fi
}

# ---- rule 1: timeout-rc
chk "timeout 5 then rc 124 expected is flagged" flagged timeout-rc <<'X'
timeout 5 ./run >/dev/null 2>&1; rc=$?
[[ $rc -eq 124 ]] && pass "times out"
X
chk "timeout -k 2 4 with rc 137 on the same line is flagged" flagged timeout-rc <<'X'
timeout -k 2 4 ./run; [ $? -eq 137 ] && ok
X
chk "timeout 29 with rc 143 four lines later is flagged" flagged timeout-rc <<'X'
timeout 29 ./run
r=$?
echo x
echo y
case $r in 143) ok;; esac
X
chk "timeout 60 (a hang guard) with rc 124 is clean" clean timeout-rc <<'X'
timeout 60 ./run; [[ $? -eq 124 ]] && fail hang
X
chk "timeout 5 whose rc is never compared to 124/137/143 is clean" clean timeout-rc <<'X'
timeout 5 ./run; [[ $? -eq 0 ]] && pass ok
X
chk "a fake script written by heredoc that calls timeout 3 is skipped" clean timeout-rc <<'X'
cat >"$d/fake" <<'F'
timeout 3 ./x; [ $? = 124 ]
F
X
# ---- rule 2: sleep-assert
chk "sleep 2 then a [[ assertion is flagged" flagged sleep-assert <<'X'
./start &
sleep 2
[[ -f "$tmp/ready" ]] || fail "not ready"
X
chk "sleep 0.5 then grep is flagged" flagged sleep-assert <<'X'
start_fake
sleep 0.5
grep -q ready "$log" && pass "up"
X
chk "sleep inside a while loop (a poll) is clean" clean sleep-assert <<'X'
while [[ ! -f "$tmp/ready" ]]; do
  sleep 0.1
  [[ $((n++)) -lt 100 ]] || break
done
X
chk "sleep inside a for loop is clean" clean sleep-assert <<'X'
for i in 1 2 3; do
  sleep 1
  [[ -f x ]] && break
done
X
chk "a sleep after the loop closed is flagged again" flagged sleep-assert <<'X'
for i in 1 2; do :; done
sleep 1
[[ -f x ]] || fail y
X
chk "sleep followed by no assertion (a pace) is clean" clean sleep-assert <<'X'
sleep 1
echo going on
X
chk "sleep written into a fake by heredoc is clean" clean sleep-assert <<'X'
cat >"$d/srv" <<'F'
sleep 5
[ -f x ]
F
X
# ---- rule 3: elapsed-cmp
chk "a double-paren SECONDS difference is flagged" flagged elapsed-cmp <<'X'
t0=$SECONDS; ./run; (( SECONDS - t0 <= 1 )) && pass fast
X
chk "a single-bracket SECONDS difference with -lt is flagged" flagged elapsed-cmp <<'X'
[ $((SECONDS - t0)) -lt 12 ] || fail slow
X
chk "a variable assigned from \$SECONDS and compared -le is flagged" flagged elapsed-cmp <<'X'
t0=$SECONDS
./run
el=$((SECONDS - t0))
[[ $el -le 5 ]] && pass bounded
X
chk "a variable assigned from \$(date +%s) compared -lt is flagged" flagged elapsed-cmp <<'X'
t0=$(date +%s)
t1=$(date +%s)
[ $((t1 - t0)) -lt 3 ] && ok
X
chk "an EPOCHREALTIME comparison is flagged" flagged elapsed-cmp <<'X'
s=$EPOCHREALTIME
[[ $EPOCHREALTIME < 9999999999 ]] && ok
X
chk "a test with the clock difference inside \$(( )) and the comparison outside is flagged" flagged elapsed-cmp <<'X'
T1=$SECONDS
run
T2=$SECONDS
check "took about a second" test $((T2 - T1)) -le 4
X
chk "a test with a non-clock \$(( )) and the comparison outside is clean" clean elapsed-cmp <<'X'
check "count" test $((N + 1)) -le 4
X
chk "a counter compared -lt (not a clock) is clean" clean elapsed-cmp <<'X'
n=0; while [ "$n" -lt 60 ]; do n=$((n + 1)); done
[ "$n" -ge 60 ] && ok
X
chk "a redirect > inside a test is not a comparison" clean elapsed-cmp <<'X'
[ -n "$(find . 2>/dev/null)" ] && printf 'x' > "$f"
X
chk "SECONDS only assigned, never compared, is clean" clean elapsed-cmp <<'X'
t0=$SECONDS; ./run; echo "took $((SECONDS - t0)) s"
X
chk "a comment mentioning SECONDS -lt is clean" clean elapsed-cmp <<'X'
# [ $((SECONDS - t0)) -lt 12 ]
X
# ---- rule 4: poll-no-liveness
chk "a 60 s poll for a log line with no liveness check is flagged" flagged poll-no-liveness <<'X'
for ((i = 0; i < 600; i++)); do
  grep -q '^READY$' "$log" 2>/dev/null && break
  sleep 0.1
done
X
chk "the one-line helper with /bin/sleep (the java jw_ready shape) is flagged" flagged poll-no-liveness <<'X'
jw_ready() { local i; for ((i = 0; i < 600; i++)); do grep -q '^READY$' "$1" 2>/dev/null && return 0; /bin/sleep 0.1; done; return 1; }
X
chk "a seq-bounded poll for a file (-s), 50 s, is flagged" flagged poll-no-liveness <<'X'
for i in $(seq 1 100); do [ -s "$f" ] && break; sleep 0.5; done
X
chk "a while-loop poll with a counter bound (-lt 300 x 0.1 s) is flagged" flagged poll-no-liveness <<'X'
n=0
while ! grep -q 'acquired' "$err" 2>/dev/null && [[ $n -lt 300 ]]; do sleep 0.1; n=$((n + 1)); done
X
chk "a poll whose only liveness is a different loop's kill -0 is flagged" flagged poll-no-liveness <<'X'
while kill -0 "$a" 2>/dev/null; do sleep 1; done
for i in $(seq 100); do [ -e "$f" ] && break; sleep 0.2; done
X
chk "a poll with kill -0 on the emitter and one final check is clean" clean poll-no-liveness <<'X'
for ((i = 0; i < 600; i++)); do grep -q READY "$log" && break; kill -0 "$pid" 2>/dev/null || { grep -q READY "$log"; break; }; sleep 0.1; done
X
chk "a poll with wait -n in the body is clean" clean poll-no-liveness <<'X'
for i in $(seq 200); do [ -s "$f" ] && break; wait -n 2>/dev/null; sleep 0.1; done
X
chk "a poll that reads /proc/<pid> is clean" clean poll-no-liveness <<'X'
while [ ! -s "$f" ] && [ -d "/proc/$pid" ] && [ $n -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
X
chk "a poll with ps -p is clean" clean poll-no-liveness <<'X'
for i in $(seq 100); do [ -e "$f" ] && break; ps -p "$pid" >/dev/null || break; sleep 0.2; done
X
chk "a poll through a *_alive helper is clean" clean poll-no-liveness <<'X'
for i in $(seq 100); do [ -e "$f" ] && break; proc_alive "$pid" || break; sleep 0.2; done
X
chk "a multi-line poll with kill -0 on its own line is clean" clean poll-no-liveness <<'X'
for i in $(seq 100); do
  [ -e "$f" ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.2
done
X
chk "a poll bounded under 10 s (50 x 0.1 s) is clean" clean poll-no-liveness <<'X'
for i in $(seq 50); do [ -e "$f" ] && break; sleep 0.1; done
X
chk "a loop with no file or line condition (a pace) is clean" clean poll-no-liveness <<'X'
for i in $(seq 100); do echo "$i"; sleep 1; done
X
chk "a loop with no derivable bound is clean (not guessed)" clean poll-no-liveness <<'X'
while ! grep -q READY "$log"; do sleep 1; done
X
chk "a poll loop inside a quoted string handed to another shell is clean" clean poll-no-liveness <<'X'
bash -c 'for i in $(seq 600); do grep -q READY "$1" && break; sleep 0.1; done' _ "$log"
echo "for i in $(seq 600); do grep -q x f; sleep 1; done"
X
chk "a poll loop in a trailing comment is clean" clean poll-no-liveness <<'X'
echo ready   # for i in $(seq 600); do grep -q x f; sleep 1; done
X
chk "a poll loop written into a fake by heredoc is clean" clean poll-no-liveness <<'X'
cat >"$d/fake" <<'F'
for i in $(seq 600); do grep -q x f && break; sleep 0.1; done
F
X
chk "a full-line comment holding a poll loop is clean" clean poll-no-liveness <<'X'
# for i in $(seq 600); do grep -q x f && break; sleep 0.1; done
X
# ---- allowlist
mk; put <<'X'
[ $((SECONDS - t0)) -lt 12 ] || fail slow
X
printf 'scripts/tests/x-selftest.sh\telapsed-cmp\t-lt 12\tmechanism: tests a kill path\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlisted hit (file + rule + fragment + reason) is clean" 0 "$rc" "$out" "1 allowlisted"
printf 'scripts/tests/x-selftest.sh\telapsed-cmp\t-lt 12\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlist row without a reason is refused (exit 2)" 2 "$rc" "$out" "needs file"
printf 'scripts/tests/x-selftest.sh\tsleep-assert\t-lt 12\tr\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlist row for another rule does not hide the hit, and is stale" 1 "$rc" "$out" "stale allowlist row"
printf 'scripts/tests/x-selftest.sh\telapsed-cmp\t-lt 99\tr\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "a fragment that does not match the line hides nothing" 1 "$rc" "$out" "[elapsed-cmp]"
printf 'scripts/tests/x-selftest.sh\tbogus-rule\t-lt 12\tr\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an unknown rule in the allowlist is refused (exit 2)" 2 "$rc" "$out"
printf 'scripts/tests/gone-selftest.sh\telapsed-cmp\tx\tr\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlist row nothing matches is a finding (stale)" 1 "$rc" "$out" "stale allowlist row"
mk; put <<'X'
for i in $(seq 100); do [ -e "$f" ] && break; sleep 0.2; done
X
printf 'scripts/tests/x-selftest.sh\tpoll-no-liveness\tseq 100\tdebt: the emitter pid is known\n' >"$tmp/t/scripts/clock-verdict-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "a poll-no-liveness hit is allowlistable by file + rule + fragment + reason" 0 "$rc" "$out" "1 allowlisted"
# ---- the repo itself
run_probe "$probe" --root "$here"; want "the repo's own selftests: every hit is allowlisted with a reason" 0 "$rc" "$out" "0 findings"
n="$(grep -oE '[0-9]+ files' <<<"$out" | grep -oE '[0-9]+')"
if [[ "${n:-0}" -ge 100 ]]; then pass "the scan reaches the repo's selftests ($n files, >= 100: not vacuous)"; else fail "scan vacuous" "files seen: ${n:-none}"; fi
h="$(grep -oE '[0-9]+ hits' <<<"$out" | grep -oE '[0-9]+')"
if [[ "${h:-0}" -ge 1 ]]; then pass "the scan finds the known exceptions ($h hits, all allowlisted)"; else fail "no hits on the repo" "the allowlist cannot be exercised"; fi

# ---- mutants of the probe: dropping a pattern must flip its fixture from flagged to clean (RED here)
mut() { # <name> <sed expr> <rule> <fixture text> [clean]: the fixture is flagged by the real probe (default) or clean (then the mutant must flag it)
  sed "$2" "$probe" >"$tmp/mut.py"; cmp -s "$probe" "$tmp/mut.py" && { fail "mutant $1: the patch did not apply"; return; }
  mk; printf '%s\n' "$4" | put; run_probe "$probe" --root "$tmp/t"   # precondition: the REAL probe gives the verdict the mutant must flip (a fixture neither flagged nor clean would pass vacuously)
  if [[ "${5:-}" == clean ]]; then [[ $rc -eq 0 ]] || { fail "mutant $1: its fixture is not clean under the real probe" "rc=$rc"; return; }; else [[ $rc -eq 1 ]] || { fail "mutant $1: its fixture is not flagged under the real probe" "rc=$rc"; return; }; fi
  local ok0=$ok
  run_probe "$tmp/mut.py" --root "$tmp/t"
  if [[ "${5:-}" == clean ]]; then want "mutant $1 is RED (its clean fixture is now flagged)" 1 "$rc" "$out"
  elif [[ $rc -eq 0 ]]; then pass "mutant $1 is RED (its fixture is no longer flagged)"; else fail "mutant $1 survived" "rc=$rc"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: $1"; fi
}
mut "timeout-rc dropped" 's/if tm and float/if False and float/' timeout-rc 'timeout 5 ./run; [[ $? -eq 124 ]] && ok'
mut "timeout bound raised to 3 s" 's/float(tm.group(2)) < 30/float(tm.group(2)) < 3/' timeout-rc 'timeout 5 ./run; [[ $? -eq 124 ]] && ok'
mut "sleep-assert dropped" 's/depth == 0 and bare_sleep/False and bare_sleep/' sleep-assert $'sleep 2\n[[ -f x ]] || fail y'
mut "loop tracking dropped" 's/            depth += 1/            pass/' sleep-assert $'while [[ ! -f r ]]; do\n  sleep 1\n  [[ -f r ]] && break\ndone' clean
mut "quoted-sleep guard dropped" 's/if pre.count("\x27") % 2 == 0 and pre.count(\x27"\x27) % 2 == 0:/if True:/' sleep-assert $'bash -c \'x; sleep 1\'\n[[ -f y ]]' clean
read -r -d '' fx_cmp <<'F'
[ $((SECONDS - t0)) -lt 12 ] || fail slow
F
mut "elapsed-cmp dropped" 's/if CMP.search(seg) and/if False and/' elapsed-cmp "$fx_cmp"
mut "clock-variable tracking dropped" 's/clock_vars.add(m.group(1))/pass/' elapsed-cmp $'t0=$SECONDS\nel=$((SECONDS - t0))\n[[ $el -le 5 ]] && ok'
fx_out=$'T1=$SECONDS\nrun\nT2=$SECONDS\ncheck x test \x24((T2 - T1)) -le 4'
mut "outside-comparison form dropped" 's/for am in ARITH_CMP.finditer(ln):/for am in []:/' elapsed-cmp "$fx_out"
mut "poll-no-liveness dropped" 's/    out += poll_loops(rows)/    pass/' poll-no-liveness 'for i in $(seq 100); do [ -e "$f" ] && break; sleep 0.2; done'
mut "liveness check ignored" 's/ or LIVENESS.search(loop)//' poll-no-liveness 'for i in $(seq 100); do [ -e "$f" ] && break; kill -0 "$p" 2>/dev/null || break; sleep 0.2; done' clean
mut "10 s bound raised to 1000 s" 's/^POLL_MIN_SECONDS = 10/POLL_MIN_SECONDS = 1000/' poll-no-liveness 'for i in $(seq 100); do [ -e "$f" ] && break; sleep 0.2; done'
mut "10 s bound dropped" 's/^POLL_MIN_SECONDS = 10/POLL_MIN_SECONDS = 0/' poll-no-liveness 'for i in $(seq 10); do [ -e "$f" ] && break; sleep 0.2; done' clean
mut "file/line condition not required" 's/not POLL_COND.search(own) or //' poll-no-liveness 'for i in $(seq 100); do echo x; sleep 1; done' clean
mut "quote and comment guard dropped" 's/^def _unq(text, pos):/def _unq(text, pos):\n    return True/' poll-no-liveness 'echo "x; for i in $(seq 100); do [ -e "$f" ] && break; sleep 1; done"' clean
mut "sleep not recognised (the /bin/sleep spelling)" 's/sleep\\s+(/slxp\\s+(/' poll-no-liveness 'for i in $(seq 100); do [ -e "$f" ] && break; /bin/sleep 0.2; done'
mut "seq bound not read" 's/\\bseq\\s+/\\bSEQ\\s+/' poll-no-liveness 'for i in $(seq 100); do [ -e "$f" ] && break; sleep 0.2; done'
# a mutant that stops the allowlist from matching must turn the repo case RED
sed 's/r\[2\] in ln/False/' "$probe" >"$tmp/mut.py"
if cmp -s "$probe" "$tmp/mut.py"; then fail "mutant allowlist: the patch did not apply"
if ! cmp -s "$probe" "$tmp/mut.py" && [[ $rc -ne 0 ]]; then echo "MUTATION-RED: allowlist-never-matches"; fi
else run_probe "$tmp/mut.py" --root "$here"; if [[ $rc -ne 0 ]]; then pass "mutant (allowlist never matches) is RED on the repo"; else fail "mutant allowlist survived"; fi; fi

echo "$ok ok, $bad failed"
[[ $bad -eq 0 && $ok -gt 0 ]] || exit 1
