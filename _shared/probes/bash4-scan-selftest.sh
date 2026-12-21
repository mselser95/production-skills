#!/usr/bin/env bash
# bash4-scan-selftest.sh -- the verifier of bash4-scan.py (every tracked bash script is free of bash-4+ only constructs,
# or ratcheted, or marked `# bash4-required: <reason>`).
#
# provenance: derived -- from the 2026-12 incident recorded in bash4-scan.py's header (a branch used `mapfile`; its selftest
# died 126/127 under macOS /bin/bash 3.2 and no gate caught it, because bash-portability-selftest.sh sweeps only _shared and
# prod-*). Runs under macOS bash 3.2 itself: no mapfile, no associative arrays, no ${x,,}.
#
# Summary line: `bash4-scan-selftest: N ok, M failed` (exit 0 iff M is 0).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${BASH4_SCAN_ROOT:-$(cd "$here/../.." && pwd)}"
SCAN="$here/bash4-scan.py"
RATCHET="$here/bash4-scan-ratchet.tsv"
[[ -r $SCAN && -r $RATCHET ]] || { echo "bash4-scan-selftest: cannot read the scanner or its ratchet" >&2; exit 2; }
_td=${TMPDIR:-/tmp}
work=$(mktemp -d "${_td%/}/bash4-scan-selftest.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT

ok=0; failed=0
pass() { printf '  ok    %s\n' "$1"; ok=$((ok + 1)); }
fail() { printf '  FAIL  %s\n' "$1"; failed=$((failed + 1)); }

# scan_fixture NAME BODY -> runs the scanner (SCANNER, default the real one) on a one-file tree; sets RC and OUT
SCANNER=$SCAN
scan_fixture() {
  local d="$work/$1"
  rm -rf "$d"; mkdir -p "$d"
  printf '%s\n' "$2" > "$d/x.sh"
  OUT=$(cd "$d" && python3 -I "$SCANNER" --root "$d" ${RATCH:+--ratchet "$RATCH"} x.sh 2>&1); RC=$?
}
expect_red() { # NAME RULE BODY
  scan_fixture "$1" "$3"
  if [[ $RC -eq 1 && $OUT == *"x.sh:"*": $2:"* ]]; then pass "$1: RED on $2"; else fail "$1: wanted RED on $2, rc=$RC: $OUT"; fi
}
expect_clean() { # NAME BODY
  scan_fixture "$1" "$2"
  if [[ $RC -eq 0 ]]; then pass "$1: clean"; else fail "$1: wanted clean, rc=$RC: $OUT"; fi
}

SH='#!/usr/bin/env bash'
echo "bash4-scan selftest"

# 1. the real tree: every tracked bash script is clean or ratcheted, and the sweep is not vacuous
out=$(python3 -I "$SCAN" --root "$root" --ratchet "$RATCHET" 2>&1); rc=$?
if [[ $rc -eq 0 ]]; then pass "tracked tree: no new hit, no stale ratchet row"; else fail "tracked tree: rc=$rc"; printf '%s\n' "$out" | head -12 | sed 's/^/          /'; fi
n=$(printf '%s\n' "$out" | sed -n 's/^bash4-scan: \([0-9][0-9]*\) bash script.*/\1/p')
if [[ ${n:-0} -ge 300 ]]; then pass "sweep covers $n bash scripts"; else fail "sweep saw only ${n:-0} bash script(s): the file list is vacuous"; fi

# 2. each rule is RED on its construct
RATCH=""
expect_red mapfile    mapfile   "$SH
mapfile -t a < f"
expect_red readarray  mapfile   "$SH
x=1; readarray -t a < f"
expect_red assoc      assoc     "$SH
declare -A M"
expect_red assoc-loc  assoc     "$SH
f() { local -A M=(); }"
expect_red assoc-typ  assoc     "$SH
typeset -gA M"
expect_red nameref    nameref   "$SH
declare -n r=x"
expect_red casemod    casemod   "$SH
v=Ab; echo \"\${v,,}\""
expect_red casemod-up casemod   "$SH
v=Ab; w=\${v^}"
expect_red append     append    "$SH
echo x &>> f"
expect_red pipeerr    pipeerr   "$SH
cmd |& tee f"
expect_red coproc     coproc    "$SH
coproc X { cat; }"
expect_red transform  transform "$SH
v=a; echo \"\${v@Q}\""
expect_red wait-n     wait-n    "$SH
wait -n"
expect_red epoch      epoch     "$SH
t=\$EPOCHSECONDS"
expect_red epoch-real epoch     "$SH
t=\"\${EPOCHREALTIME}\""
expect_red negindex   negindex  "$SH
a=(1 2); echo \"\${a[-1]}\""
expect_red bin-bash   mapfile   '#!/bin/bash
mapfile -t a < f'
expect_red in-cmdsub  mapfile   "$SH
x=\"\$(mapfile -t a < f)\""

# 2b. the scope is every tracked bash script, not only scripts/: a `#!/bin/bash` file under _shared/probes/ and prod-new/ is RED too
for sub in _shared/probes prod-new/modules/m/scripts; do
  d="$work/scope"; rm -rf "$d"; mkdir -p "$d/$sub"
  printf '#!/bin/bash\nmapfile -t a < f\n' > "$d/$sub/y.sh"
  out=$(cd "$d" && python3 -I "$SCAN" --root "$d" "$sub/y.sh" 2>&1); rc=$?
  if [[ $rc -eq 1 && $out == *"$sub/y.sh:2: mapfile:"* ]]; then pass "scope: #!/bin/bash file under $sub is RED"; else fail "scope $sub: rc=$rc: $out"; fi
done

# 3. the same words as TEXT are clean: comments, quoted strings, here-document bodies, escapes, non-command words
expect_clean comment      "$SH
# mapfile, declare -A, \${x,,}, wait -n, coproc
echo ok # a; mapfile -t a < f"
expect_clean dq-string    "$SH
echo \"mapfile -t a; declare -A M; wait -n; coproc X\""
expect_clean sq-string    "$SH
echo 'mapfile \${x,,} declare -A M |& &>> \$EPOCHSECONDS a[-1]'"
expect_clean dq-multiline "$SH
msg=\"line one
mapfile -t a < f
declare -A M\"
echo \"\$msg\""
expect_clean heredoc-q    "$SH
cat <<'EOF'
mapfile -t a < f
declare -A M
EOF"
expect_clean heredoc-dash "$SH
cat <<-EOT
	wait -n
	EOT
echo done"
expect_clean escaped      "$SH
echo \\\$EPOCHSECONDS \\# mapfile"
expect_clean arg-word     "$SH
expect mapfile \"\$x\"
ls mapfile.txt; echo \$#; n=\${#a[@]}; echo \"\${a[0]}\" \"\${x:-\$1}\""
expect_clean not-bash     '#!/bin/sh
mapfile -t a < f'
expect_clean no-shebang   'mapfile -t a < f'

# 4. an expansion INSIDE a double-quoted string is code, text around it is not
expect_red dq-expansion casemod "$SH
echo \"value: \${v^^} mapfile\""

# 5. the marker exempts, narrowly
expect_clean marker       "$SH
# bash4-required: runs only in the bash-5 image
mapfile -t a < f"
expect_red marker-late    mapfile "$SH
$(printf '#\n%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15)
# bash4-required: too far down
mapfile -t a < f"
expect_red marker-bare    mapfile "$SH
# bash4-required:
mapfile -t a < f"
expect_red marker-prose   mapfile "$SH
# this file does not need bash4-required: anything
mapfile -t a < f"

# 6. the ratchet holds: existing hit passes, a new one fails, a stale row fails, an edited line is new AND stale
d="$work/ratchet"; mkdir -p "$d"
printf '%s\n%s\n' "$SH" 'mapfile -t a < f' > "$d/x.sh"
RATCH="$d/ratchet.tsv"
(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" --write-ratchet x.sh >/dev/null 2>&1)
rows=$(grep -vc '^#' "$RATCH")
if [[ $rows -eq 1 ]]; then pass "ratchet: --write-ratchet recorded 1 row"; else fail "ratchet: wrote $rows row(s), wanted 1"; fi
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" x.sh 2>&1); rc=$?
if [[ $rc -eq 0 ]]; then pass "ratchet: the recorded hit passes"; else fail "ratchet: recorded hit rc=$rc: $out"; fi
printf '%s\n%s\n%s\n' "$SH" 'mapfile -t a < f' 'readarray -t b < g' > "$d/x.sh"
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" x.sh 2>&1); rc=$?
if [[ $rc -eq 1 && $out == *"NEW "*"x.sh:3: mapfile"* && $out != *STALE* ]]; then pass "ratchet: a NEW hit fails"; else fail "ratchet: new hit rc=$rc: $out"; fi
printf '%s\n%s\n' "$SH" 'mapfile -t a < f   # trailing comment is part of the line' > "$d/x.sh"
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" x.sh 2>&1); rc=$?
if [[ $rc -eq 1 && $out == *NEW* && $out == *STALE* ]]; then pass "ratchet: an edited line is NEW and its old row STALE"; else fail "ratchet: edited line rc=$rc: $out"; fi
printf '%s\n%s\n' "$SH" 'echo ported' > "$d/x.sh"
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" x.sh 2>&1); rc=$?
if [[ $rc -eq 1 && $out == *"STALE   ratchet row x.sh mapfile"* ]]; then pass "ratchet: a STALE row fails (the line was ported)"; else fail "ratchet: stale row rc=$rc: $out"; fi
printf '%s\n%s\n%s\n' "$SH" 'mapfile -t a < f' 'mapfile -t a < f' > "$d/x.sh"
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" --ratchet "$RATCH" x.sh 2>&1); rc=$?
if [[ $rc -eq 1 && $out == *"NEW "* ]]; then pass "ratchet: a duplicate of a ratcheted line is a NEW hit (multiset)"; else fail "ratchet: duplicate rc=$rc: $out"; fi

# 7. MUTATION: without the quote-stripping the clean fixtures turn RED (the scanner is not trivially green)
mut="$work/mutant-scan.py"
python3 -I - "$SCAN" "$mut" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    masked = mask(text)"
assert s.count(a) == 1, "mutation target not found"
open(sys.argv[2], "w").write(s.replace(a, "    masked = text", 1))
PY
RATCH=""
SCANNER=$mut
scan_fixture mut-dq "$SH
echo \"mapfile -t a; declare -A M\""
r1=$RC
scan_fixture mut-comment "$SH
true # ; mapfile -t a < f"
r2=$RC
SCANNER=$SCAN
if [[ $r1 -eq 1 && $r2 -eq 1 ]]; then pass "mutation (quote-stripping skipped): the quoted and commented fixtures turn RED"; else fail "mutation not caught: rc dq=$r1 comment=$r2"; fi
scan_fixture mut-base "$SH
echo \"mapfile -t a; declare -A M\"
# mapfile -t a < f"
if [[ $RC -eq 0 ]]; then pass "mutation baseline: the real scanner is clean on the same fixtures"; else fail "mutation baseline: rc=$RC: $OUT"; fi

# 8. a tree with no .git (an archive copy): the sweep walks *.sh instead of failing rc 2, and still catches a hit
d="$work/nogit"; rm -rf "$d"; mkdir -p "$d/sub"
printf '%s\n%s\n' "$SH" 'echo clean' > "$d/ok.sh"
printf '%s\n%s\n' "$SH" 'mapfile -t a < f' > "$d/sub/bad.sh"
out=$(cd "$d" && python3 -I "$SCAN" --root "$d" 2>&1); rc=$?
if [[ $rc -eq 1 && $out == *"sub/bad.sh:"*"mapfile"* && $out == *"2 bash script"* ]]; then pass "git-less tree: swept by walking, the nested hit is RED"; else fail "git-less tree: rc=$rc: $out"; fi
python3 -I - "$SCAN" "$mut" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = 'not os.path.exists(os.path.join(root, ".git"))'
assert s.count(a) == 1, "mutation target not found"
open(sys.argv[2], "w").write(s.replace(a, "False", 1))
PY
out=$(cd "$d" && python3 -I "$mut" --root "$d" 2>&1); rc=$?
if [[ $rc -eq 2 ]]; then pass "mutation (no git-less fallback): the git-less sweep fails rc 2"; else fail "git-less mutation not caught: rc=$rc: $out"; fi

echo "bash4-scan-selftest: $ok ok, $failed failed"
[[ $failed -eq 0 ]]
