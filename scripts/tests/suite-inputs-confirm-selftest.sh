#!/usr/bin/env bash
# suite-inputs-confirm-selftest.sh -- scripts/suite-inputs-confirm.sh with a proposals FILE and a STUB tracer (no strace needed).
# Cases: CONFIRMED prints the ready-to-paste line; KEEP-DOT prints the undeclared read; a `.` proposal is REFUSED and never traced;
# tool:/@ columns of the real row are carried into the scratch tsv; missing strace exits 64; the real tsv is never written.
# Invalid proposals (CRLF/control char, absolute, `..`, symlink out of the root, `.` inside a list, empty file, wrong field count,
# unknown suite, duplicate suite) exit 2 before any tracing; reads=0, no reads=, UNTRACED, TRACE-FAULT, NO-TRACE and an UNDECLARED
# line next to an ok verdict are never CONFIRMED.
# Mutations (a copy of the script via CONFIRM_SCRIPT, m1..m12, each run only on the case group that guards it, CONFIRM_GROUPS): each -> RED,
# among them the prefix-match root test (repo vs repo2), the root itself, a symlink loop / dangling link (strict resolution).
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
# CONFIRM_GROUPS (a mutant's own run): only these case groups run (A basic, R rejected proposals, N never-confirmed); unset = all
# R splits further: R_sym (symlinks out of the root), R_canon (non-canonical paths), R_root (the root itself), R_loop (loops, dangling),
# R_pre (validate before strace), R_misc (the rest). g <group>... is true when no filter is set or when it names any of them.
g() { local x; [ -z "${CONFIRM_GROUPS:-}" ] && return 0; for x in "$@"; do case " $CONFIRM_GROUPS " in *" $x "*) return 0 ;; esac; done; return 1; }

real="$tmp/real.tsv"
printf '@tools\ttool:bash\ttool:git\n' >"$real"
printf 'a-selftest.sh\t.\n' >>"$real"
printf 'keep-selftest.sh\t.\ttool:make\t@git\n' >>"$real"
printf 'dot-selftest.sh\t.\n' >>"$real"
printf 'carry-selftest.sh\t.\ttool:env\t@git\t@warm-go\n' >>"$real"
for p in zero noreads untr fault notr outside okfault faultok okok; do printf '%s-selftest.sh\t.\n' "$p" >>"$real"; done
printf 'b+(x)-selftest.sh\t.\n' >>"$real"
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
    zero-*) echo "suite-inputs: $s: VERDICT=ok exit=0 reads=0" ;;
    noreads-*) echo "suite-inputs: $s: VERDICT=ok exit=0" ;;
    untr-*) echo "suite-inputs: $s: VERDICT=UNTRACED exit=0 until=2027-01-01" ;;
    fault-*) echo "suite-inputs: $s: VERDICT=TRACE-FAULT exit=0 in_a_row=1" ;;
    notr-*) echo "suite-inputs: $s: VERDICT=NO-TRACE exit=3"; rc=3 ;;
    outside-*) echo "UNDECLARED $s reads data/secret.txt"; echo "suite-inputs: $s: VERDICT=ok exit=0 reads=2" ;;
    okfault-*) echo "suite-inputs: $s: VERDICT=ok exit=0 reads=3"; echo "suite-inputs: $s: VERDICT=TRACE-FAULT exit=0 in_a_row=1" ;;
    faultok-*) echo "suite-inputs: $s: VERDICT=TRACE-FAULT exit=0 in_a_row=1"; echo "suite-inputs: $s: VERDICT=ok exit=0 reads=3" ;;
    okok-*) echo "suite-inputs: $s: VERDICT=ok exit=0 reads=3"; echo "suite-inputs: $s: VERDICT=ok exit=0 reads=3" ;;
    'b+(x)'-*) echo "UNDECLARED $s reads data/secret.txt"; echo "suite-inputs: $s: VERDICT=ok exit=0 reads=1" ;;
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

if g A; then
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
fi

# proposals that must be rejected before any trace (exit 2, a specific message, the tracer never called)
rootd="$tmp/rootd"; mkdir -p "$rootd"; ln -s /etc "$rootd/out-link"
reject() { # reject <name> <message regex> <printf format for the props file> [args]
  local name=$1 msg=$2 grp; shift 2
  case $msg in
    "resolves outside the root") grp=R_sym ;; "non-canonical" | "whitespace" | "empty element") grp=R_canon ;;
    "resolves to the root itself") grp=R_root ;; "cannot resolve") grp=R_loop ;; *) grp=R_misc ;;
  esac
  g R "$grp" || return 0
  printf "$@" >"$tmp/bad.props"
  : >"$tmp/calls"
  run bash "$script" --root "$rootd" --proposals "$tmp/bad.props" --tsv "$real" a-selftest.sh; rc=$?
  if [ $rc -eq 2 ] && grep -Eq "$msg" "$tmp/out" && ! grep -q '^CONFIRMED' "$tmp/out" && ! [ -s "$tmp/calls" ]; then pass "rejected before tracing: $name"
  else fail "reject $name" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi
}
if g R R_sym R_canon R_root R_loop R_pre R_misc; then
reject "parent traversal" "'\.\.' component" 'a-selftest.sh\t../../etc/passwd\tr\n'
reject "absolute path" "absolute path" 'a-selftest.sh\t/etc/passwd\tr\n'
reject "dot inside a list" "'\.' inside the path list" 'a-selftest.sh\tx.sh;.\tr\n'
reject "symlink out of the root" "resolves outside the root" 'a-selftest.sh\tout-link/passwd\tr\n'
reject "CRLF" "control character" 'a-selftest.sh\tlib/a.sh\tr\r\n'
reject "control char in a path" "control character" 'a-selftest.sh\tlib/\001a.sh\tr\n'
reject "empty file" "file is empty" ''
reject "only comments" "no row" '# nothing\n'
reject "row with one field" "1 tab-separated fields" 'a-selftest.sh\n'
reject "row with four fields" "4 tab-separated fields" 'a-selftest.sh\tlib/a.sh\tr\textra\n'
reject "unknown suite" "not a row of" 'nope-selftest.sh\tlib/a.sh\tr\n'
reject "duplicate suite" "duplicate row" 'a-selftest.sh\tlib/a.sh\tr\na-selftest.sh\tlib/b.sh\tr\n'
mkdir -p "$rootd/lib" "$tmp/outside"; : >"$tmp/outside/f"
ln -s ../../outside/f "$rootd/lib/rel2"; ln -s rel2 "$rootd/lib/chain"; ln -s ../../outside/nofile "$rootd/lib/dang"; ln -s ../.. "$rootd/lib/dotdot"
reject "relative file symlink with .. out of the root" "resolves outside the root" 'a-selftest.sh\tlib/rel2\tr\n'
reject "chain of symlinks out of the root" "resolves outside the root" 'a-selftest.sh\tlib/chain\tr\n'
reject "dangling symlink to outside" "resolves outside the root" 'a-selftest.sh\tlib/dang\tr\n'
reject "symlink to ../.. then into outside" "resolves outside the root" 'a-selftest.sh\tlib/dotdot/outside/f\tr\n'
reject "trailing slash" "non-canonical" 'a-selftest.sh\tlib/\tr\n'
reject "leading ./" "non-canonical" 'a-selftest.sh\t./x\tr\n'
reject "double slash" "non-canonical" 'a-selftest.sh\ta//b\tr\n'
reject "leading space" "whitespace" 'a-selftest.sh\t lib/a.sh\tr\n'
reject "trailing space" "whitespace" 'a-selftest.sh\tlib/a.sh \tr\n'
reject "empty element" "empty element" 'a-selftest.sh\tlib/a.sh;;lib/b.sh\tr\n'

# the proposals file is validated BEFORE the strace check: invalid + no strace exits 2, not 64
if g R R_pre; then
printf 'a-selftest.sh\t/etc/passwd\tr\n' >"$tmp/bad.props"
CONFIRM_TRACER="$tmp/tracer" CONFIRM_STRACE_BIN=no-such-strace-bin-xyz bash "$script" --root "$rootd" --proposals "$tmp/bad.props" --tsv "$real" a-selftest.sh >"$tmp/out" 2>&1; rc=$?
if [ $rc -eq 2 ] && grep -q 'absolute path' "$tmp/out"; then pass "invalid proposals exit 2 even with strace missing"
else fail "validate before strace" "rc=$rc"; fi
printf 'a-selftest.sh\tlib/ok-link\tr\n' >"$tmp/p3"; ln -s ../lib "$rootd/lib/ok-link"
run bash "$script" --root "$rootd" --proposals "$tmp/p3" --tsv "$real" a-selftest.sh; rc=$?
if [ $rc -eq 0 ] && grep -q '^CONFIRMED a-selftest.sh' "$tmp/out"; then pass "a symlink that stays inside the root is accepted"
else fail "inside symlink" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi
fi
# a symlink to a SIBLING directory whose name starts with the root's name (rootd vs rootd2) is outside the root
mkdir -p "$tmp/rootd2"; : >"$tmp/rootd2/f"; ln -s ../../rootd2/f "$rootd/lib/sib"
reject "symlink to a sibling directory sharing the root's name prefix" "resolves outside the root" 'a-selftest.sh\tlib/sib\tr\n'
# the root itself is never an input (a proposal that resolves to it would make the row cover the whole repo)
ln -s .. "$rootd/lib/up"; ln -s . "$rootd/self"
reject "symlink up to the root" "resolves to the root itself" 'a-selftest.sh\tlib/up\tr\n'
reject "symlink to . at the root" "resolves to the root itself" 'a-selftest.sh\tself\tr\n'
# loops and dangling links cannot be resolved strictly
ln -s loopB "$rootd/lib/loopA"; ln -s loopA "$rootd/lib/loopB"; ln -s nowhere "$rootd/lib/dang-in"
reject "symlink loop" "cannot resolve" 'a-selftest.sh\tlib/loopA\tr\n'
reject "dangling symlink inside the root" "cannot resolve" 'a-selftest.sh\tlib/dang-in\tr\n'
fi

if g N; then
# a pass that proves nothing, or that is no pass, is never CONFIRMED
printf '%s-selftest.sh\tlib/%s.sh\tr\n' zero zero noreads noreads untr untr fault fault notr notr outside outside okfault okfault faultok faultok okok okok >"$tmp/p2"
for c in zero noreads untr fault notr outside okfault faultok okok; do
  run bash "$script" --root "$here" --proposals "$tmp/p2" --tsv "$real" $c-selftest.sh; rc=$?
  case $c in outside) want='^KEEP-DOT ' ;; *) want='^UNVERIFIED ' ;; esac
  if [ $rc -eq 1 ] && grep -q "$want$c-selftest.sh" "$tmp/out" && ! grep -q '^CONFIRMED' "$tmp/out"; then pass "$c is not CONFIRMED"
  else fail "$c not confirmed" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi
done

printf 'b+(x)-selftest.sh\tlib/b.sh\tr\n' >"$tmp/p4"
run bash "$script" --root "$here" --proposals "$tmp/p4" --tsv "$real" 'b+(x)-selftest.sh'; rc=$?
if [ $rc -eq 1 ] && grep -qF 'KEEP-DOT b+(x)-selftest.sh' "$tmp/out" && ! grep -q '^CONFIRMED' "$tmp/out"; then pass "a suite name with regex metacharacters is compared as a string"
else fail "regex suite name" "rc=$rc $(tr '\n' '|' <"$tmp/out")"; fi
fi

if cmp -s "$real" "$tmp/real.orig"; then pass "the real tsv was never written"; else fail "real tsv modified"; fi

# mutation proofs: run this selftest against a broken copy of the script and demand it goes RED. Each mutant runs only the case
# groups that guard it (CONFIRM_GROUPS), not the whole selftest: the cost of the loop is the sum of the guards, not 12 full runs.
if [ -z "${CONFIRM_SCRIPT:-}" ]; then
  mut() { # mut <id> <groups> <description> <sed expression> -- a copy of the script with the edit; demand RED on the groups
    local id=$1 groups=$2 desc=$3 expr=$4
    sed "$expr" "$script" >"$tmp/$id.sh"
    if cmp -s "$script" "$tmp/$id.sh"; then fail "mutation $id did not apply"; return; fi
    if CONFIRM_GROUPS="$groups" CONFIRM_SCRIPT="$tmp/$id.sh" bash "$self" >/dev/null 2>&1; then fail "mutation: $desc stayed green"; else pass "mutation: $desc -> RED"; fi
  }
  mut m1 A "writing the real tsv" 's|^nconf=0$|nconf=0; printf "x\\t.\\n" >>"$real"|'
  mut m2 A "confirming despite an undeclared read" 's|^  case \$verdict in$|  verdict=ok; case $verdict in|'
  mut m3 R_misc "skipping path validation" 's|^validate$|:|'
  mut m4 N "accepting reads=0" 's#|| ((nreads == 0))#|| false#'
  mut m5 N "taking only the first verdict line" 's#^  if ((nv > 1)); then.*$#  vlines=$(printf "%s" "$vlines" | head -n 1)#'
  mut m6 R_sym "one-hop symlink resolution" "s#d = os.path.realpath(p, strict=True)#d = os.path.normpath(os.path.join(os.path.dirname(p), os.readlink(p))) if os.path.islink(p) else os.path.realpath(p)#"
  mut m7 N "the suite name as a regex" "s#^undecl() .*#undecl() { grep -E \"^(UNDECLARED|UNRESOLVED)[A-Z-]* \$1 \" \"\$S/trace\"; }#"
  mut m8 R_canon "accepting non-canonical paths" 's#^        \*/ | \./\* .*$#        NEVER-MATCHES-XYZ) : ;;#'
  mut m9 R_pre "strace check before validation" 's#^validate$#sb=${CONFIRM_STRACE_BIN:-strace}; command -v "$sb" >/dev/null 2>\&1 || die "strace missing"; validate#'
  mut m10 R_sym "prefix match instead of directory match on the root" 's#case \$d/ in "\$r"/\*#case $d in "$r"*#'
  mut m11 R_root "accepting the root itself" 's#^  \[ "\$d" = "\$r" \] && return 2$#  :#'
  mut m12 R_loop "non-strict resolution (loops and dangling links accepted)" 's#strict=True#strict=False#'
fi
echo "$ok ok, $bad failed"
[ "$bad" -eq 0 ]
