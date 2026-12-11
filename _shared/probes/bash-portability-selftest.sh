#!/usr/bin/env bash
# bash-portability-selftest.sh -- the shell scripts this repo SHIPS must run under macOS's /bin/bash 3.2.
#
# WHY: the skills install these scripts on a user's machine, and macOS still ships bash 3.2. A script that does not
# even PARSE there (2026-12: write-mask-check.sh, a quoted heredoc inside `$( ... )` holding Python: "unexpected EOF
# while looking for matching") makes an agent on a Mac bail with a gate it cannot run. This selftest sweeps every
# `_shared/**/*.sh` and `prod-*/**/*.sh` and fails on:
#   PARSE   `/bin/bash -n` says no. AUTHORITATIVE only where /bin/bash is 3.x (macOS); on Linux /bin/bash is 5.x and
#           accepts what 3.2 rejects, so the same sweep also applies the two STATIC rules below, which need no old bash.
#   HEREDOC `$(cat <<'X'` -- the quoted heredoc assigned through a command substitution, the exact shape 3.2 mis-parses
#           (use `IFS= read -r -d '' VAR <<'X'`, or a sibling .py run with `python3 -I`). Heuristic, so other heredocs in
#           `$(` are NOT flagged: only a real 3.2 parse (above) can judge those.
#   SUBQ    `${v/"$a"/"$b"}`: a QUOTED replacement. 3.2 keeps the quotes as literal characters (the mutation helpers of a
#           selftest then plant `"` in the mutant and every "RED" is a syntax error, not the rule); 5.2 treats an unquoted
#           `&` in the replacement as the match. Write `${v/"$a"/$b}` with `shopt -u patsub_replacement` at the top for a short string; for a file-sized text use prefix/suffix cuts (`${t%%"$a"*}$b${t#*"$a"}`, guarded on `*"$a"*`): bash 3.2 takes ~13 s on 19 KB.
#   BASH4   a bash-4+ runtime feature (declare -A, mapfile/readarray, ${v,,} ${v^^}, [[ -v, &>>, local -n, coproc,
#           wait -n (unless `|| sleep`-guarded), globstar, negative array index, ${v@Q}, declare -g, EPOCHSECONDS) in a script that neither carries a
#           `BASH_VERSINFO` guard (refuses cleanly with a "needs bash >= 4" message) nor is listed in CONTAINER_ONLY /
#           TEXT_ONLY below.
# Then each rule is shown RED on a fixture (a mutation of a clean script), so the sweep cannot be vacuous.
#
# Summary line: `bash-portability-selftest: N ok, M failed` (exit 0 iff M is 0).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${BASH32_ROOT:-$(cd "$here/../.." && pwd)}"
SELF=_shared/probes/bash-portability-selftest.sh

# Scripts (or the `bash -c '...'` text inside them) that run INSIDE a container image (Linux, bash 5), never on a
# user's host: the bash-4 spelling is intended there. Each entry is a decision; add one only with that reason.
CONTAINER_ONLY=(
  prod-new/modules/db-oracle/oracle/bootstrap/migrate.sh        # coproc, in the oracle image
  prod-new/modules/db-mysql/mysql/bootstrap/migrate.sh          # coproc, in the mysql image
  prod-new/modules/db-clickhouse/clickhouse/bootstrap/migrate.sh
  prod-new/modules/db-sqlserver/sqlserver/bootstrap/sql.sh
  prod-new/modules/db-sqlserver/scripts/tests/sqlserver-neuter.sh   # refuses to run outside a container
  prod-new/modules/service-cpp/template/gates/gcc-leg.sh        # "Run INSIDE the GCC image"
  prod-new/modules/db-oracle/scripts/oracle-live.sh             # the bash-4 text is a `dx bash -c '...'` run in the container
)
# `coproc` is a SYNTAX error on 3.2, so these two cannot pass PARSE; they are container-only (above).
NO_PARSE=(
  prod-new/modules/db-oracle/oracle/bootstrap/migrate.sh
  prod-new/modules/db-mysql/mysql/bootstrap/migrate.sh
)
# Scripts with a `$(cat <<'X'` that bash 3.2 was SEEN to parse (the PARSE rule above passed on a Mac): the heuristic
# would otherwise flag them.
HEREDOC_OK=(
  _shared/probes/verify-standard.sh
  prod-new/template/scripts/verify-standard.sh
)
# Scripts whose bash-4 spellings are TEXT (fixtures for a detector), not code that runs.
TEXT_ONLY=(
  "$SELF"
  _shared/probes/tests/probe-self-gate-selftest.sh
  prod-new/template/scripts/tests/probe-self-gate-selftest.sh
  _shared/probes/probe-wiring-selftest.sh
)

B4_RE='declare[[:space:]]+-[a-zA-Z]*A|typeset[[:space:]]+-[a-zA-Z]*A|(^|[;&|({[:space:]])(mapfile|readarray)([[:space:]]|$)|\$\{[A-Za-z_][A-Za-z_0-9]*(,,|\^\^)[^}]*\}|\[\[[[:space:]]+-v[[:space:]]|&>>|local[[:space:]]+-[a-zA-Z]*n[[:space:]]|(^|[;&|({[:space:]])coproc[[:space:]]|wait[[:space:]]+-[a-z]*n([[:space:]]|;|$)|shopt[[:space:]]+-s[[:space:]]+globstar|\$\{[A-Za-z_][A-Za-z_0-9]*\[-[0-9]+\]\}|\$\{[A-Za-z_][A-Za-z_0-9]*@[QEPAa]\}|declare[[:space:]]+-g|EPOCHSECONDS'
SUBQ_RE='\$\{[A-Za-z_0-9]+/{1,2}("[^"]*"|[^}/"]+)/"'
HD_RE='\$\([[:space:]]*cat[[:space:]]+<<-?[[:space:]]*(\\|["'"'"'])'

in_list() { local x=$1 e; shift; for e in "$@"; do [[ $e == "$x" ]] && return 0; done; return 1; }

# scan_tree DIR -> prints one finding per line, returns the count in $FINDINGS (a global: no subshell)
FINDINGS=0; FILES=0; OUT=""
scan_tree() {
  local dir=$1 f rel hits
  FINDINGS=0; FILES=0; OUT=""
  while IFS= read -r f; do
    rel=${f#"$dir"/}; FILES=$((FILES + 1))
    if ! in_list "$rel" "${NO_PARSE[@]}" && ! hits=$(/bin/bash -n "$f" 2>&1); then
      FINDINGS=$((FINDINGS + 1)); OUT+="PARSE   $rel: $(head -n1 <<<"$hits" | cut -c1-140)"$'\n'
    fi
    if ! in_list "$rel" "${HEREDOC_OK[@]}" "${TEXT_ONLY[@]}" && hits=$(grep -nE "$HD_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="HEREDOC $rel:${hits%%:*}: a quoted heredoc assigned through \$(cat <<...): bash 3.2 mis-parses it; use IFS= read -r -d '' VAR <<'X'"$'\n'
    fi
    if ! in_list "$rel" "${TEXT_ONLY[@]}" && hits=$(grep -nE "$SUBQ_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="SUBQ    $rel:${hits%%:*}: quoted replacement in a \${v/pat/\"rep\"}: bash 3.2 keeps the quotes; write \${v/\"\$a\"/\$b} and shopt -u patsub_replacement"$'\n'
    fi
    in_list "$rel" "${CONTAINER_ONLY[@]}" "${TEXT_ONLY[@]}" && continue
    grep -q 'BASH_VERSINFO' "$f" && continue
    if hits=$(grep -nE "$B4_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#|wait[[:space:]]+-n[^|]*\|\|' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $rel:${hits%%:*}: bash-4+ feature with no BASH_VERSINFO guard: $(cut -d: -f2- <<<"$hits" | sed 's/^[[:space:]]*//' | cut -c1-90)"$'\n'
    fi
  done < <(cd "$dir" && find _shared prod-* -name '*.sh' -type f -not -path '*/node_modules/*' 2>/dev/null | sort | sed "s|^|$dir/|")
}

pass=0; bad=0
ok() { printf '  ok    %s\n' "$1"; pass=$((pass + 1)); }
no() { printf '  FAIL  %s\n' "$1"; bad=$((bad + 1)); }

major=$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')
echo "bash-portability-selftest: /bin/bash is $(/bin/bash -c 'echo $BASH_VERSION')$([[ $major -le 3 ]] && echo ' (authoritative PARSE check)' || echo ' (not 3.x: PARSE is NOT authoritative here; the static rules still run)')"

# 1. the real tree
scan_tree "$root"
if [[ $FILES -lt 50 ]]; then no "sweep saw only $FILES script(s): the find is vacuous"; else ok "sweep covers $FILES shipped scripts"; fi
if [[ $FINDINGS -eq 0 ]]; then ok "no shipped script fails PARSE / HEREDOC / BASH4"; else no "$FINDINGS finding(s) in the shipped scripts:"; printf '%s' "$OUT" | sed 's/^/          /'; fi

# 2. each rule goes RED on a fixture, and a clean / guarded fixture stays green
work=$(mktemp -d "${TMPDIR:-/tmp}/bash-portability.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT
fixture() { # NAME BODY -> a one-script tree under $work/NAME/_shared/x.sh ; the sweep needs >= 1 script, not 50
  mkdir -p "$work/$1/_shared"; printf '%s\n' "$2" > "$work/$1/_shared/x.sh"
}
expect() { # NAME WANT(clean|<RULE>) BODY
  local name=$1 want=$2
  fixture "$name" "$3"
  scan_tree "$work/$name"
  if [[ $want == clean ]]; then
    [[ $FINDINGS -eq 0 ]] && ok "$name: clean fixture stays green" || { no "$name: clean fixture flagged: $OUT"; }
  else
    [[ $OUT == *"$want"* ]] && ok "$name: RED on $want" || no "$name: wanted $want, got: ${OUT:-nothing}"
  fi
}
SH='#!/usr/bin/env bash'
expect clean-script   clean   "$SH
set -u
x=\$(date)
echo \"\$x\""
expect heredoc-subst  HEREDOC "$SH
PY=\$(cat <<'PYEOF'
print('a \"b\"')
PYEOF
)
python3 -c \"\$PY\""
expect heredoc-read   clean   "$SH
IFS= read -r -d '' PY <<'PYEOF'
print('a \"b\"')
PYEOF
python3 -c \"\$PY\""
expect subst-quoted   SUBQ    "$SH
a=x; b=y; c=axa; echo \"\${c/\"\$a\"/\"\$b\"}\""
expect subst-unquoted clean   "$SH
a=x; b=y; c=axa; echo \"\${c/\"\$a\"/\$b}\""
expect declare-A      BASH4   "$SH
declare -A M
M[a]=1"
expect mapfile        BASH4   "$SH
mapfile -t a < f"
expect lower-expand   BASH4   "$SH
v=Abc; echo \"\${v,,}\""
expect wait-n         BASH4   "$SH
wait -n"
expect coproc         BASH4   "$SH
coproc X { cat; }"
expect guarded-ok     clean   "$SH
if (( BASH_VERSINFO[0] < 4 )); then echo 'needs bash >= 4' >&2; exit 2; fi
declare -A M
mapfile -t a < f"
expect comment-only   clean   "$SH
# declare -A and mapfile are bash 4: not used here
echo ok"
# an unterminated quote is a syntax error in EVERY bash, so this case runs (and counts) on Linux 5.x and macOS 3.2 alike
expect parse-error  PARSE   "$SH
if true; then echo \"unterminated"

# 3. RUN level: parsing is not running. 2026-12: the rabbitmq and cassandra selftests PARSED under macOS bash 3.2 and then looked hung, because 3.2's
#    `${t/"old"/new}` costs ~13 s on a 19 KB text under a UTF-8 locale (their mutation helpers do it per case, six at a time). A shipped selftest must
#    FINISH under /bin/bash 3.x, so each fixture runs under a hard alarm: the slow construct must NOT finish in 5 s (RED: the guard sees the hang), the
#    prefix/suffix cut the selftests now use must (GREEN). Where /bin/bash is 5.x the slow construct is fast and there is nothing to show: noted, not counted.
runfix() { # NAME BODY -> rc of `/bin/bash` on BODY under a 5 s alarm (142 = SIGALRM, i.e. it did not finish)
  printf '%s\n' "$2" > "$work/$1.sh"; LC_ALL=en_US.UTF-8 perl -e 'alarm 5; exec @ARGV' /bin/bash "$work/$1.sh" >/dev/null 2>&1; echo $?
}
if [[ $(/bin/bash -c 'echo ${BASH_VERSINFO[0]}' 2>/dev/null) == 3 ]] && command -v perl >/dev/null; then
  BIG='c=$(perl -e '"'"'print "# \xc3\xa9 line of a shipped script, a comment with some text\n" x 330; print "inv() {\n}\n"'"'"'); o="inv() {"; nw="inv() {
  x"'
  rc=$(runfix slow-subst "$BIG
r=\${c/\"\$o\"/\$nw}")
  [[ $rc == 142 ]] && ok "run-slow-subst: \${t/\"old\"/new} on a 19 KB text does not finish in 5 s under /bin/bash 3.x (the guard sees it)" || no "run-slow-subst: expected a timeout (142), got rc=$rc"
  rc=$(runfix cut-subst "$BIG
case \$c in *\"\$o\"*) r=\${c%%\"\$o\"*}\$nw\${c#*\"\$o\"};; esac
[ \${#r} -gt \${#c} ]")
  [[ $rc == 0 ]] && ok "run-cut-subst: the prefix/suffix cut finishes in 5 s under /bin/bash 3.x" || no "run-cut-subst: rc=$rc (142 = still too slow)"
  # The cut form is NOT free either: `${t#*"$a"}` (and `${t%%"$a"*}`) on a FILE-sized text (2026-12: parity-check.sh, 67 KB, 13 s per call;
  # the selftest of db-postgres took ~25 min) scales with the text. A patch helper over a file must not hold the file in a shell variable:
  # run python3 (or perl) on the file itself.
  BIGF='c=$(perl -e '"'"'print "# \xc3\xa9 line of a shipped script, a comment with some text\n" x 2600; print "inv() {\n}\n"'"'"'); o="inv() {"'
  rc=$(runfix slow-cut "$BIGF
r=\${c#*\"\$o\"}")
  [[ $rc == 142 ]] && ok "run-slow-cut: \${t#*\"old\"} on a 143 KB text does not finish in 5 s under /bin/bash 3.x (the guard sees it)" || no "run-slow-cut: expected a timeout (142), got rc=$rc"
  if command -v python3 >/dev/null; then
    rc=$(runfix file-subst "$BIGF
printf '%s' \"\$c\" > \"$work/file-subst.txt\"
python3 -B -I -c 'import sys; b=open(sys.argv[1],\"rb\").read(); o=sys.argv[2].encode(); assert o in b; open(sys.argv[1],\"wb\").write(b.replace(o,o+b\"x\"))' \"$work/file-subst.txt\" \"\$o\"")
    [[ $rc == 0 ]] && ok "run-file-subst: the same patch done by python3 on the file finishes in 5 s under /bin/bash 3.x" || no "run-file-subst: rc=$rc (142 = still too slow)"
  fi
else
  echo "note  run-level fixtures skipped: /bin/bash is not 3.x here (the slow construct only bites there)"
fi

echo "bash-portability-selftest: $pass ok, $bad failed"
[[ $bad -eq 0 ]]
