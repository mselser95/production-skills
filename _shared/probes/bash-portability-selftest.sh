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
#   BASH4   a script that REFUSES on bash < 4 and is not in BASH4_REFUSAL_DEBT (ratchet: dated, shrink-only, stale/expired entries FAIL);
#           or a bash-4+ runtime feature (declare -A, mapfile/readarray, ${v,,} ${v^^}, [[ -v, &>>, local -n, coproc,
#           wait -n (unless `|| sleep`-guarded), globstar, negative array index, ${v@Q}, declare -g, EPOCHSECONDS) in a script that neither carries a
#           `BASH_VERSINFO` guard (refuses cleanly with a "needs bash >= 4" message) nor is listed in CONTAINER_ONLY /
#           TEXT_ONLY below.
#   EMPTYARR in a file with `set -u` (or `set -o nounset`), an UNGUARDED `"${X[@]}"` where X is assigned `X=()` somewhere in that same
#           file. On bash < 4.4 (macOS 3.2) expanding an empty array that way is "unbound variable" and ABORTS: a gate or a selftest dies
#           before its verdict and the reader sees "no FAIL line" (2026-12: service-ruby-selftest, this selftest). Write `${X[@]+"${X[@]}"}`.
#           Allowlist: EMPTYARR_DEBT (owner-gated files only, dated, shrink-only like BASH4_REFUSAL_DEBT).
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

# BASH4 refusal debt: shipped scripts that REFUSE on bash < 4 (a BASH_VERSINFO test then exit/return non-zero, "needs bash >= 4").
# A Mac user on /bin/bash 3.2 gets "needs bash >= 4" and no gate; the fix is to port the script, not to guard it. The list may
# only SHRINK: an entry whose file no longer refuses is a FAIL (remove it), and so is an entry past its expiry. One entry per
# line, "path | reason | expiry YYYY-MM-DD", so a port deletes exactly one line. A script that only READS BASH_VERSINFO is fine.
BASH4_REFUSAL_DEBT=(
  "_shared/probes/verify-standard.sh | refuses on bash < 4 | 2027-03-31"
  "prod-new/template/scripts/verify-standard.sh | refuses on bash < 4 | 2027-03-31"
  "_shared/probes/probe-wiring.sh | refuses on bash < 4 | 2027-03-31"
  "_shared/probes/observability-provenance-selftest.sh | refuses on bash < 4 | 2027-03-31"
  "prod-new/template/scripts/tests/observability-provenance-selftest.sh | refuses on bash < 4 | 2027-03-31"
  "_shared/probes/probe-false-fail-selftest.sh | refuses on bash < 4 | 2027-03-31"
  "prod-new/template/scripts/tests/probe-false-fail-selftest.sh | refuses on bash < 4 | 2027-03-31"
)
DEBT=("${BASH4_REFUSAL_DEBT[@]}")
# EMPTYARR debt: files this repo's agents may not edit (owner-gated prod-new/template/**) that still hold an unguarded empty-able
# expansion. One entry per file, "path | reason | expiry YYYY-MM-DD"; shrink-only: an entry whose file has no hit any more is a FAIL.
EMPTYARR_DEBT=(
  "_shared/probes/verify-standard.sh | owner-gated mirror pair (install.sh refuses drift): guard both together | 2027-03-31"
  "_shared/probes/row-vacuity-sweep.sh | owner-gated mirror pair (install.sh refuses drift): guard both together | 2027-03-31"
  "prod-new/template/scripts/verify-standard.sh | owner-gated mirror pair (install.sh refuses drift): guard both together | 2027-03-31"
  "prod-new/template/scripts/row-vacuity-sweep.sh | owner-gated mirror pair (install.sh refuses drift): guard both together | 2027-03-31"
  "prod-new/template/scripts/check-template-drift.sh | owner-gated template file | 2027-03-31"
  "prod-new/template/scripts/gate-hygiene-fitness.sh | owner-gated template file | 2027-03-31"
  "prod-new/template/scripts/changed-line-coverage.sh | owner-gated template file | 2027-03-31"
  "prod-new/template/scripts/error-handling-fitness.sh | owner-gated template file | 2027-03-31"
  "prod-new/template/benchmarks/load/sweep.sh | owner-gated template file | 2027-03-31"
  "prod-new/modules/service-dotnet/template/gates/in-dotnet.sh | the selftest F10 mutation anchors this exact text; keep always holds PATH | 2027-03-31"
)
EMPTYARR_RULE="${EMPTYARR_RULE:-on}"   # `off` exists for the mutation check below: the RED fixture must stop being RED
# one awk over every file: prints "rel<TAB>line<TAB>NAME" for each unguarded "${NAME[@]}" of a NAME assigned NAME=() in a `set -u` file
EA_AWK='
function flush(   n, k, parts) {
  if (f != "" && nounset) for (k = 1; k <= nh; k++) { split(hit[k], parts, "\t"); if (parts[2] in empt) print f "\t" parts[1] "\t" parts[2] }
  nh = 0; delete hit; delete empt; nounset = 0
}
FNR == 1 { flush(); f = FILENAME }
/^[ \t]*#/ { next }
/^[ \t]*set[ \t]+(-[a-zA-Z]*u|-o[ \t]+nounset)/ { nounset = 1 }
{
  line = $0
  while (match(line, /[A-Za-z_][A-Za-z_0-9]*=\(\)/)) {
    pre = (RSTART > 1) ? substr(line, RSTART - 1, 1) : ""
    if (pre !~ /[A-Za-z_0-9$]/) empt[substr(line, RSTART, RLENGTH - 3)] = 1
    line = substr(line, RSTART + RLENGTH)
  }
  line = $0
  while (match(line, /"\$\{[A-Za-z_][A-Za-z_0-9]*\[@\]\}"/)) {
    pre = (RSTART > 1) ? substr(line, RSTART - 1, 1) : ""
    if (pre != "+") hit[++nh] = FNR "\t" substr(line, RSTART + 3, RLENGTH - 8)
    line = substr(line, RSTART + RLENGTH)
  }
}
END { flush() }'
TODAY="${BASH4_TODAY:-$(date +%F)}"

# refuses FILE -> 0 iff a non-comment BASH_VERSINFO < 4 test is followed (same line or next 4) by exit/return non-zero.
refuses() {
  awk '
    /^[[:space:]]*#/ { next }
    /BASH_VERSINFO/ && (/<[[:space:]]*4/ || /-lt[[:space:]]+4/) { left = 5 }
    left > 0 { if ($0 ~ /(exit|return)[[:space:]]+[1-9]/) { found = 1 } left-- }
    END { exit !found }' "$1"
}

B4_RE='declare[[:space:]]+-[a-zA-Z]*A|typeset[[:space:]]+-[a-zA-Z]*A|(^|[;&|({[:space:]])(mapfile|readarray)([[:space:]]|$)|\$\{[A-Za-z_][A-Za-z_0-9]*(,,|\^\^)[^}]*\}|\[\[[[:space:]]+-v[[:space:]]|&>>|local[[:space:]]+-[a-zA-Z]*n[[:space:]]|(^|[;&|({[:space:]])coproc[[:space:]]|wait[[:space:]]+-[a-z]*n([[:space:]]|;|$)|shopt[[:space:]]+-s[[:space:]]+globstar|\$\{[A-Za-z_][A-Za-z_0-9]*\[-[0-9]+\]\}|\$\{[A-Za-z_][A-Za-z_0-9]*@[QEPAa]\}|declare[[:space:]]+-g|EPOCHSECONDS'
SUBQ_RE='\$\{[A-Za-z_0-9]+/{1,2}("[^"]*"|[^}/"]+)/"'
HD_RE='\$\([[:space:]]*cat[[:space:]]+<<-?[[:space:]]*(\\|["'"'"'])'

in_list() { local x=$1 e; shift; for e in "$@"; do [[ $e == "$x" ]] && return 0; done; return 1; }

# scan_tree DIR -> prints one finding per line, returns the count in $FINDINGS (a global: no subshell)
FINDINGS=0; FILES=0; OUT=""
scan_tree() {
  local dir=$1 f rel hits e
  FINDINGS=0; FILES=0; OUT=""
  while IFS= read -r f; do
    rel=${f#"$dir"/}; FILES=$((FILES + 1))
    if ! in_list "$rel" ${NO_PARSE[@]+"${NO_PARSE[@]}"} && ! hits=$(/bin/bash -n "$f" 2>&1); then
      FINDINGS=$((FINDINGS + 1)); OUT+="PARSE   $rel: $(head -n1 <<<"$hits" | cut -c1-140)"$'\n'
    fi
    if ! in_list "$rel" ${HEREDOC_OK[@]+"${HEREDOC_OK[@]}"} ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && hits=$(grep -nE "$HD_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="HEREDOC $rel:${hits%%:*}: a quoted heredoc assigned through \$(cat <<...): bash 3.2 mis-parses it; use IFS= read -r -d '' VAR <<'X'"$'\n'
    fi
    if ! in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && hits=$(grep -nE "$SUBQ_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="SUBQ    $rel:${hits%%:*}: quoted replacement in a \${v/pat/\"rep\"}: bash 3.2 keeps the quotes; write \${v/\"\$a\"/\$b} and shopt -u patsub_replacement"$'\n'
    fi
    in_list "$rel" ${CONTAINER_ONLY[@]+"${CONTAINER_ONLY[@]}"} ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
    if refuses "$f"; then
      local e ok_debt=0
      for e in ${DEBT[@]+"${DEBT[@]}"}; do [[ ${e%% | *} == "$rel" ]] && ok_debt=1; done
      if [[ $ok_debt -eq 0 ]]; then
        FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $rel: refuses on bash < 4 (BASH_VERSINFO test then exit): port it to run on 3.2, or add a dated BASH4_REFUSAL_DEBT entry"$'\n'
      fi
      continue
    fi
    grep -q 'BASH_VERSINFO' "$f" && continue
    if hits=$(grep -nE "$B4_RE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#|wait[[:space:]]+-n[^|]*\|\|' | head -n1) && [[ -n $hits ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $rel:${hits%%:*}: bash-4+ feature with no BASH_VERSINFO guard: $(cut -d: -f2- <<<"$hits" | sed 's/^[[:space:]]*//' | cut -c1-90)"$'\n'
    fi
  done < <(cd "$dir" && find _shared prod-* -name '*.sh' -type f -not -path '*/node_modules/*' 2>/dev/null | sort | sed "s|^|$dir/|")
  if [[ $EMPTYARR_RULE == on ]]; then
    local ea_f ea_l ea_n ea_seen=" "
    while IFS=$'\t' read -r ea_f ea_l ea_n; do
      rel=${ea_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
      ea_seen+="$rel "
      for e in ${EMPTYARR_DEBT[@]+"${EMPTYARR_DEBT[@]}"}; do [[ ${e%% | *} == "$rel" ]] && continue 2; done
      FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR $rel:$ea_l: unguarded \"\${${ea_n}[@]}\" but $ea_n=() in a set -u file: bash 3.2 aborts on the empty array; write \${${ea_n}[@]+\"\${${ea_n}[@]}\"}"$'\n'
    done < <(cd "$dir" && find _shared prod-* -name '*.sh' -type f -not -path '*/node_modules/*' -print0 2>/dev/null | xargs -0 awk "$EA_AWK" 2>/dev/null | sed "s|^|$dir/|")
    for e in ${EMPTYARR_DEBT[@]+"${EMPTYARR_DEBT[@]}"}; do
      [[ -f $dir/${e%% | *} ]] || continue
      [[ $ea_seen == *" ${e%% | *} "* ]] || { FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR ${e%% | *}: STALE EMPTYARR_DEBT entry, the file has no unguarded empty-able expansion any more: remove the entry"$'\n'; }
      [[ ${e##* | } < $TODAY ]] && { FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR ${e%% | *}: EMPTYARR_DEBT entry expired ${e##* | }: guard the expansion"$'\n'; }
    done
  fi
  local e p x
  for e in ${DEBT[@]+"${DEBT[@]}"}; do
    p=${e%% | *}; x=${e##* | }
    if [[ $x < $TODAY ]]; then FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $p: BASH4_REFUSAL_DEBT entry expired $x: port the script"$'\n'; fi
    if [[ -f $dir/$p ]] && ! refuses "$dir/$p"; then FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $p: STALE BASH4_REFUSAL_DEBT entry, the file no longer refuses: remove the entry"$'\n'; fi
  done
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
REFUSER="$SH
if (( BASH_VERSINFO[0] < 4 )); then echo 'needs bash >= 4' >&2; exit 2; fi
declare -A M
mapfile -t a < f"
expect refuses-unlisted BASH4 "$REFUSER"
DEBT=("_shared/x.sh | fixture | 2027-03-31")
expect refuses-listed   clean "$REFUSER"
DEBT=("_shared/x.sh | fixture | 2020-01-01")
expect refuses-expired  "expired" "$REFUSER"
DEBT=("_shared/x.sh | fixture | 2027-03-31")
expect debt-stale       "STALE" "$SH
echo ok"
DEBT=()
expect reads-only       clean "$SH
echo \"bash \${BASH_VERSINFO[0]}\"
if (( BASH_VERSINFO[0] < 4 )); then echo 'old bash, using the slow path'; fi"
DEBT=("${BASH4_REFUSAL_DEBT[@]}")
expect comment-only   clean   "$SH
# declare -A and mapfile are bash 4: not used here
echo ok"
# EMPTYARR: an unguarded expansion of an array assigned `=()`, in a `set -u` file, is RED; the guarded spelling, a file without `set -u`,
# an array never assigned empty, and a comment stay green. (Fixture text is built with a variable so this file holds no live match itself.)
EA='${a[@]}'
expect emptyarr-unguarded  EMPTYARR "$SH
set -euo pipefail
a=()
for x in \"$EA\"; do echo \"\$x\"; done"
expect emptyarr-guarded    clean "$SH
set -u
a=()
for x in \${a[@]+\"$EA\"}; do echo \"\$x\"; done"
expect emptyarr-no-set-u   clean "$SH
a=()
for x in \"$EA\"; do echo \"\$x\"; done"
expect emptyarr-nonempty   clean "$SH
set -u
a=(one)
for x in \"$EA\"; do echo \"\$x\"; done"
expect emptyarr-comment    clean "$SH
set -u
a=()
# for x in \"$EA\"; do :; done
echo ok"
expect emptyarr-hits-later  EMPTYARR "$SH
set -u
f() { for x in \"$EA\"; do echo \"\$x\"; done; }
a=()
f"
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2027-03-31")
expect emptyarr-listed     clean "$SH
set -u
a=()
echo \"$EA\""
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2020-01-01")
expect emptyarr-expired    "EMPTYARR_DEBT entry expired" "$SH
set -u
a=()
echo \"$EA\""
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2027-03-31")
expect emptyarr-stale      "STALE EMPTYARR_DEBT" "$SH
set -u
echo ok"
EMPTYARR_DEBT=()
# mutation: with the rule switched off the RED fixture is NOT flagged, so the RED above is the rule's doing and not an accident of another rule
EMPTYARR_RULE=off
expect emptyarr-rule-off   clean "$SH
set -euo pipefail
a=()
for x in \"$EA\"; do echo \"\$x\"; done"
EMPTYARR_RULE=on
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
