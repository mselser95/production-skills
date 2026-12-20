#!/usr/bin/env bash
# suite-inputs-confirm-selftest.sh -- scripts/suite-inputs-confirm.sh with a proposals FILE and a STUB tracer (no strace needed).
# Cases: CONFIRMED prints the ready-to-paste line; KEEP-DOT prints the undeclared read; a `.` proposal is REFUSED and never traced;
# tool:/@ columns of the real row are carried into the scratch tsv; missing strace exits 64; the real tsv is never written.
# Mutations (a copy of the script via CONFIRM_SCRIPT): one that writes the real tsv -> RED, one that confirms despite an
# undeclared read -> RED.
# derived-from: the suite-inputs-confirm.sh header (what it prints and when) -- candidate, pinning: false, ttl: 2027-06-30
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
set -uo pipefail
umask 022
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
self="${BASH_SOURCE[0]}"
script="${CONFIRM_SCRIPT:-$here/scripts/suite-inputs-confirm.sh}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/sic-confirm-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
T=$'\t'

real="$tmp/real.tsv"
printf '@tools\ttool:bash\ttool:git\n' >"$real"
printf 'a-selftest.sh\t.\n' >>"$real"
printf 'keep-selftest.sh\t.\ttool:make\t@git\n' >>"$real"
printf 'dot-selftest.sh\t.\n' >>"$real"
printf 'carry-selftest.sh\t.\ttool:env\t@git\t@warm-go\n' >>"$real"
cp "$real" "$tmp/real.orig"

{
  printf 'a-selftest.sh\tlib/a-selftest.sh\treason\n'
  printf 'keep-selftest.sh\tlib/keep-selftest.sh\treason\n'
  printf 'dot-selftest.sh\t.\tglob over the repo root\n'
  printf 'carry-selftest.sh\tlib/x.sh;@git;lib/y.sh\treason\n'
} >"$tmp/props"
cat >"$tmp/tracer" <<'S'
#!/usr/bin/env bash
# args: --root R --tsv F suite...
tsv=$4; shift 4
[ -n "${FAKE_CAPTURE:-}" ] && cp "$tsv" "$FAKE_CAPTURE"
echo "$*" >>"${FAKE_CALLS:-/dev/null}"
rc=0
for s in "$@"; do
  case $s in
    keep-*) echo "UNDECLARED $s reads data/secret.txt"; echo "suite-inputs: $s: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1"; rc=2 ;;
    *) echo "suite-inputs: $s: VERDICT=ok exit=0 reads=3" ;;
  esac
done
exit $rc
S
chmod +x "$tmp/tracer"
run() { # run <script> args... ; stdout+stderr to $tmp/out, rc echoed
  CONFIRM_TRACER="$tmp/tracer" CONFIRM_STRACE_BIN=sh FAKE_CAPTURE="$tmp/cap" FAKE_CALLS="$tmp/calls" \
    "$@" >"$tmp/out" 2>&1
}

: >"$tmp/calls"
run bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real" a-selftest.sh; rc=$?
if [ $rc -eq 0 ] && grep -q '^CONFIRMED a-selftest.sh' "$tmp/out" && grep -qxF "  a-selftest.sh${T}lib/a-selftest.sh" "$tmp/out"; then
  pass "CONFIRMED prints the ready-to-paste tsv line"
else fail "CONFIRMED" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi

run bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real" keep-selftest.sh; rc=$?
if [ $rc -eq 1 ] && grep -q '^KEEP-DOT keep-selftest.sh' "$tmp/out" && grep -q 'UNDECLARED keep-selftest.sh reads data/secret.txt' "$tmp/out" && ! grep -q '^CONFIRMED' "$tmp/out"; then
  pass "KEEP-DOT prints the undeclared read and exits 1"
else fail "KEEP-DOT" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi

: >"$tmp/calls"
run bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real" dot-selftest.sh; rc=$?
if [ $rc -eq 1 ] && grep -q '^REFUSED dot-selftest.sh' "$tmp/out" && ! [ -s "$tmp/calls" ]; then
  pass "a '.' proposal is REFUSED and never traced"
else fail "dot refused" "rc=$rc calls=$(cat "$tmp/calls")"; fi

run bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real" carry-selftest.sh; rc=$?
want="carry-selftest.sh${T}lib/x.sh${T}@git${T}lib/y.sh${T}tool:env${T}@warm-go"
if [ $rc -eq 0 ] && grep -qxF "$want" "$tmp/cap" && grep -q '^@tools' "$tmp/cap"; then
  pass "tool:/@ columns of the real row are carried into the scratch tsv (deduplicated), @tools kept"
else fail "carry-over" "$(tr '\t' '~' <"$tmp/cap" | tr '\n' '|')"; fi

: >"$tmp/calls"
run bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real"; rc=$?
if [ $rc -eq 1 ] && grep -q '^CONFIRMED a-selftest.sh' "$tmp/out" && grep -q '^REFUSED dot-' "$tmp/out" && grep -q '^KEEP-DOT keep-' "$tmp/out"; then
  pass "no suite named: every unmeasured row is handled"
else fail "all unmeasured" "rc=$rc"; fi

CONFIRM_TRACER="$tmp/tracer" CONFIRM_STRACE_BIN=no-such-strace-bin-xyz bash "$script" --root "$here" --proposals "$tmp/props" --tsv "$real" a-selftest.sh >"$tmp/out" 2>&1; rc=$?
if [ $rc -eq 64 ] && grep -q 'strace is not installed' "$tmp/out"; then pass "missing strace exits 64 with a clear message"
else fail "missing strace" "rc=$rc"; fi

bash "$script" --root "$here" --tsv "$real" a-selftest.sh >"$tmp/out" 2>&1; rc=$?
if [ $rc -eq 64 ] && grep -q -- '--proposals FILE is required' "$tmp/out"; then pass "no proposals file exits 64"
else fail "no proposals" "rc=$rc"; fi

if cmp -s "$real" "$tmp/real.orig"; then pass "the real tsv was never written"; else fail "real tsv modified"; fi

# mutation proofs: run this selftest against a broken copy of the script and demand it goes RED
if [ -z "${CONFIRM_SCRIPT:-}" ]; then
  m1="$tmp/m1.sh"; m2="$tmp/m2.sh"
  # m1: also appends to the real tsv
  sed 's|^nconf=0$|nconf=0; printf "x\\t.\\n" >>"$real"|' "$script" >"$m1"
  # m2: confirms whatever the tracer said
  sed 's|^  case \$verdict in$|  verdict=ok; case $verdict in|' "$script" >"$m2"
  cmp -s "$script" "$m1" && fail "mutation 1 did not apply"
  cmp -s "$script" "$m2" && fail "mutation 2 did not apply"
  if CONFIRM_SCRIPT="$m1" bash "$self" >/dev/null 2>&1; then fail "mutation: writing the real tsv stayed green"; else pass "mutation: writing the real tsv -> RED"; fi
  if CONFIRM_SCRIPT="$m2" bash "$self" >/dev/null 2>&1; then fail "mutation: confirming despite an undeclared read stayed green"; else pass "mutation: confirming despite an undeclared read -> RED"; fi
fi
echo "$ok ok, $bad failed"
[ "$bad" -eq 0 ]
