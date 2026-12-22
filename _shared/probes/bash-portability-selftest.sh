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
#   GNUFLAG a command flag that macOS (BSD) does not have, or that means something ELSE there. Shipped scripts run on a Mac, where the first
#           such case hid for months: `grep -Z` is NUL on GNU but DECOMPRESS on BSD/ugrep, so a gate "found nothing" (fixed in 342fa73f). The set
#           below was chosen by RUNNING each flag on macOS /usr/bin and in the Linux image (see GF_AWK); kept = fails or changes meaning on macOS.
#           `<bsd-core-tool> --version` (env, cat, ls, ...) is in the set too: BSD has no --version there (fixture env-version).
#           DROPPED because macOS has them (tested): `sed -r`, `xargs -r`, `sort -V`, `readlink -f` (macOS >= 12.3), `find -regextype`,
#           `xargs --null`, `base64 -d`/`--decode`, bare `realpath FILE`. Exempt, mechanically: a comment; a line, or one of the 8 lines before it, that
#           names a platform branch (`uname`, `$OSTYPE`, `command -v gsed|gdate|...`, a `g<tool>` call, a BSD fallback `date -j` / `date -r` / `stat -f`);
#           a line that hands the text to a container shell (`docker`, `dx `, `dc run|exec`, `bk_in`); a flag that follows a quote on the line
#           (it is text, not an option); files in CONTAINER_ONLY / TEXT_ONLY and GNUFLAG_TEXT_ONLY (fixture text / image-only scripts, stale-checked).
#           Allowlist: GNUFLAG_DEBT (dated, shrink-only like BASH4_REFUSAL_DEBT: a line the file still holds, a stale or expired entry FAILs).
#   STATORDER a BSD-first stat chain: `stat -f FMT ... || stat -c FMT ...`. On Linux `stat -f` is the FILESYSTEM report: it exits 0 and prints
#           counters, so the `||` GNU fallback never runs and a mode compare fails silently (2026-12-12 ecc9bdb7: benchmarks/eval/selftest.d/01-lib-lint.sh,
#           red on the Linux CI runner, green on a Mac; the same chain was live in broker-kafka/scripts/kafka-live.sh). GNUFLAG exempts any line near a
#           `stat -f` as a "platform branch", so it cannot see this; the order is the bug. Write GNU first: `stat -c %a P 2>/dev/null || stat -f %Lp P`.
#           Scope: _shared prod-* scripts benchmarks (no platform-branch exemption; STATORDER_RULE=off exists for the mutation fixture below).
#   SEDBSD  a sed script BSD sed (macOS) rejects but GNU sed takes (2026-12-12, found by running every selftest on a Mac): a `{ ... }` block whose last command
#           is not followed by `;` (`/re/{/x/d}`: BSD says "extra characters at the end of d command", so a mutation helper wrote nothing and every RED
#           case read VACUOUS; write `{/x/d;}`), the GNU-only `0,/re/` first-match address (BSD: "invalid command code ,"; use awk with a done flag), and
#           `\|` `\+` `\?` in a BASIC-regex sed (BSD treats them as literals, so `s/ a\(x\|$\)/.../` silently matches nothing; use `sed -E`).
#           Scope: _shared prod-* scripts benchmarks; SEDBSD_RULE=off exists for the mutation fixture below.
#   TMPSLASH a scratch path built as `${TMPDIR:-/tmp}/x` (macOS TMPDIR ends in `/`, so the path is `T//x`) and then COMPARED as a string: the variable
#           it was assigned to is later used in a `case ... "$v"/*)` prefix test, a `[[ ... == / != / =~ ... $v ]]` / `[ ... = $v ]` test, a `${s#"$v"}` / `${s%"$v"}`
#           strip or a `sed 's#$v/##'` strip. A path from `pwd -P`, `realpath` or a command's own output has no `//`, so the comparison silently never matches (and a
#           wrapper that refuses an empty path component, gate-run-cached / in-flutter, refuses the path outright). Strip the slash where the base is read:
#           `_td=${TMPDIR:-/tmp}; v=$(mktemp -d "${_td%/}/x.XXXXXX")`. A path only handed to mktemp/mkdir/cat/rm (tools that normalise `//`) is NOT flagged.
#           Scope: _shared prod-* scripts benchmarks; TMPSLASH_RULE=off exists for the mutation fixture below.
#   MAKE4   the same for the Makefiles this repo vends (`Makefile`, `*.mk` under `_shared/` and `prod-*/`): a GNU make 4-only construct (`.ONESHELL`, `.RECIPEPREFIX`,
#           `.SHELLFLAGS`, `undefine`, `$(file ...)`, `$(guile ...)`, `$(let ...)`, `$(intcmp ...)`, `$(.SHELLSTATUS)`, grouped targets `&:`, the `::=` / `:::=` / `!=`
#           ASSIGNMENTS, `--output-sync` / `-O`) does not work under macOS's GNU make 3.81, where a generated repo's `make` gate would die or silently
#           change meaning. A shell `!=` inside a recipe (a tab-indented line) is a test operator, not make syntax: not flagged.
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
  _shared/probes/bash4-scan-selftest.sh   # fixtures of the bash-4 scanner: the constructs are test text
  _shared/probes/tests/probe-self-gate-selftest.sh
  prod-new/template/scripts/tests/probe-self-gate-selftest.sh
  _shared/probes/probe-wiring-selftest.sh
  _shared/probes/destructive-guard-sections-selftest.sh   # a python regex string 're.fullmatch(r"\\d*>>|&>>")': the construct is test text
)

# BASH4 refusal debt: shipped scripts that REFUSE on bash < 4 (a BASH_VERSINFO test then exit/return non-zero, "needs bash >= 4").
# A Mac user on /bin/bash 3.2 gets "needs bash >= 4" and no gate; the fix is to port the script, not to guard it. The list may
# only SHRINK: an entry whose file no longer refuses is a FAIL (remove it), and so is an entry past its expiry. One entry per
# line, "path | reason | expiry YYYY-MM-DD", so a port deletes exactly one line. A script that only READS BASH_VERSINFO is fine.
BASH4_REFUSAL_DEBT=(
)
DEBT=(${BASH4_REFUSAL_DEBT[@]+"${BASH4_REFUSAL_DEBT[@]}"})
# EMPTYARR debt: files this repo's agents may not edit (owner-gated prod-new/template/**) that still hold an unguarded empty-able
# expansion. One entry per file, "path | reason | expiry YYYY-MM-DD"; shrink-only: an entry whose file has no hit any more is a FAIL.
EMPTYARR_DEBT=(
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
# GNUFLAG debt: shipped scripts that still hold a GNU-only flag outside a platform branch. One entry per file, "path | reason | expiry
# YYYY-MM-DD"; shrink-only: an entry whose file has no hit any more is a FAIL, and so is one past its expiry.
GNUFLAG_DEBT=(
)
# GNUFLAG_TEXT_ONLY: files whose GNU flags are TEXT (a mutation fixture, a Dockerfile line under test) or run only inside an image. Not debt: no
# expiry, but stale-checked ("path | reason"): an entry whose file has no hit any more is a FAIL.
GNUFLAG_TEXT_ONLY=(
  "_shared/probes/destructive-guard-selftest.sh | command lines fed to the guard under test (cp --target-dir, sed -i, xargs -d): text, never run"
  "_shared/probes/gate-hygiene-fitness-selftest.sh | the GNU grep -Z spelling is the mutation under test (text)"
  "prod-new/modules/service-ruby/scripts/tests/service-ruby-selftest.sh | Dockerfile fixture text: 'RUN true; sed -i ...' is the mutation under test"
  "prod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftest-core.sh | Dockerfile fixture text (mutation under test)"
  "prod-new/modules/service-java/scripts/tests/service-java-selftest-core.sh | Dockerfile fixture text (mutation under test)"
  "prod-new/modules/service-scala/scripts/tests/service-scala-selftest-core.sh | Dockerfile fixture text (mutation under test)"
  "prod-new/modules/service-dotnet/template/gates/canary.sh | runs INSIDE the pinned SDK image through gates/in-dotnet.sh: Linux only"
  "prod-new/modules/mobile-flutter/apps/mobile-flutter/image/precache-verify.sh | #!/bin/sh run by image/Dockerfile as the build user: Linux only"
)
STATORDER_RULE="${STATORDER_RULE:-on}"   # `off` exists for the mutation check below: the RED fixtures must stop being RED
# rel<TAB>line<TAB>msg for each non-comment line whose `stat -f` (BSD form) precedes a `|| stat -c|--format|--printf` fallback
SO_AWK='
/^[ \t]*#/ { next }
$0 ~ /(^|[^A-Za-z0-9_.-])stat[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*f[^|]*\|\|.*stat[[:space:]]+(-[A-Za-z]*c([^A-Za-z]|$)|--format|--printf)/ { print FILENAME "\t" FNR "\tBSD-first stat chain" }'
SEDBSD_RULE="${SEDBSD_RULE:-on}"   # `off` exists for the mutation check below: the RED fixtures must stop being RED
# rel<TAB>line<TAB>msg for each non-comment line holding a quoted sed script with an unterminated-by-`;` `{...}` block, or a `0,/re/` address
SB_AWK='
/^[ \t]*#/ { next }
{
  if (match($0, /[\047"][ \t]*(\/[^\/\047"]*\/|[0-9]+)(,(\/[^\/\047"]*\/|[0-9$]+))?!?[ \t]*\{[^{}\047"]*[^;{} \t\047"]\}[ \t]*[\047"]/)) {
    t = substr($0, RSTART, RLENGTH)
    if (t !~ /\{[A-Za-z_][A-Za-z_0-9]+\}/ && t !~ /print|exit|next|\$[0-9A-Z]/) print FILENAME "\t" FNR "\t`{...}` block without a `;` before the `}`"
  }
  if ($0 ~ /sed[^|]*[\047"]0,\//) print FILENAME "\t" FNR "\tGNU-only 0,/re/ address"
  if ($0 ~ /(^|[^A-Za-z0-9_.-])sed[ \t][^\047"]*[\047"][^\047"]*\\[|+?]/ && $0 !~ /(^|[^A-Za-z0-9_.-])sed[ \t]([^\047"]*[ \t])?-[A-Za-z]*[Er]/) print FILENAME "\t" FNR "\tGNU-only `\\|` / `\\+` / `\\?` in a basic-regex sed (use sed -E)"
}'
TMPSLASH_RULE="${TMPSLASH_RULE:-on}"   # `off` exists for the mutation check below: the RED fixtures must stop being RED
# rel<TAB>line<TAB>msg: a variable assigned from an unstripped `${TMPDIR:-/tmp}/...` and later used in a prefix / string comparison (single pass per file, assignment before use)
TS_AWK='
FNR == 1 { n = 0 }
/^[ \t]*#/ { next }
{
  if ($0 ~ /=("|\$\()*(mktemp( -d)? +)?"?\$\{TMPDIR:-\/tmp\}\// && match($0, /^[ \t]*(local |export |readonly )?[A-Za-z_][A-Za-z_0-9]*=/)) {
    a = substr($0, RSTART, RLENGTH); sub(/^[ \t]*(local |export |readonly )?/, "", a); sub(/=$/, "", a); v[++n] = a; next
  }
  for (i = 1; i <= n; i++) {
    x = v[i]; r = "\\$\\{?" x "([^A-Za-z_0-9]|$)"
    if ($0 !~ r) continue
    if ($0 ~ ("case [^;]*\\$\\{?" x "\\}?\"?/\\*[^;]*\\)") || $0 ~ ("\\[\\[[^]]*(==|!=|=~) +[^ ]*\\$\\{?" x "([^A-Za-z_0-9]|$)") || ($0 ~ ("\\$\\{?" x "\\}?\"? +(==|!=|=~) ") && $0 !~ /(==|!=|=~) +\/dev\/null/) || $0 ~ ("\\[ [^]]*[^-]= +[^ ]*\\$\\{?" x "([^A-Za-z_0-9]|$)") || $0 ~ ("\\$\\{[A-Za-z_0-9]+[#%]+\"?\\$\\{?" x) || $0 ~ ("[ \"\047]s[#|,@]\\$\\{?" x "([^A-Za-z_0-9]|$)")) {
      print FILENAME "\t" FNR "\t$" x " is built from ${TMPDIR:-/tmp}/ (macOS: T//x) and compared as a string"; break
    }
  }
}'
GNUFLAG_RULE="${GNUFLAG_RULE:-on}"   # `off` exists for the mutation check below: the RED fixtures must stop being RED
# one awk over every file: prints "rel<TAB>line<TAB>message" per hit. The table is the rule: each def(command, option-regex, message).
GF_AWK='
BEGIN {
  P = "(^|[^A-Za-z0-9_.-])"; A = "([^|;&\"\047]*[[:space:]])?"
  n = 0
  def("grep",     "-[A-Za-z]*[Zz][A-Za-z]*([[:space:]]|$)",                     "grep -Z/-z is DECOMPRESS on BSD/macOS grep, NUL on GNU (use --null / find -print0 / python3)")
  def("grep",     "-[A-Za-z]*P([^A-Za-z]|$)",                                   "grep -P is absent on macOS grep (use -E, or python3/perl)")
  def("sed",      "(-[A-Za-z]*i([[:space:]]|$)|--in-place)",                    "sed -i without an attached suffix: BSD takes the next word as the suffix (write sed -i.bak ... then rm the .bak)")
  def("sed",      "-[A-Za-z]*z([^A-Za-z]|$)",                                   "sed -z is absent on macOS sed (use perl -0pe or python3)")
  def("date",     "(-[A-Za-z]*d([^A-Za-z]|$)|--date|--iso-8601|--rfc-)",        "date -d/--date is absent on macOS date (python3, or date -j -f behind a uname branch)")
  def("touch",    "(-[A-Za-z]*d([^A-Za-z]|$)|--date)",                          "touch -d takes only YYYY-MM-DDThh:mm:SS on macOS (use touch -t)")
  def("stat",     "(-[A-Za-z]*c([^A-Za-z]|$)|--format|--printf)",               "stat -c/--format is absent on macOS stat (python3 os.stat, or wc -c for a size)")
  def("(cp|mv)",  "(--[a-z]|-t[[:space:]])",                                    "cp/mv long option or -t is absent on macOS cp/mv")
  def("find",     "-printf",                                                    "find -printf is absent on macOS find (use -exec or python3)")
  def("head",     "(-[cn][[:space:]]*-[0-9]|--(bytes|lines)=-)",                "head with a negative count is absent on macOS head (use sed or python3)")
  def("mktemp",   "--suffix",                                                   "mktemp --suffix is absent on macOS mktemp")
  def("base64",   "(-w|--wrap)",                                                "base64 -w is absent on macOS base64 (pipe through tr -d newline)")
  def("du",       "(-[A-Za-z]*b([^A-Za-z]|$)|--(bytes|apparent-size|max-depth))", "du -b/--apparent-size/--max-depth is absent on macOS du (use -d N, or wc -c)")
  def("realpath", "(--[a-z]|-[A-Za-pr-z])",                                     "realpath with an option other than -q is absent on macOS realpath (python3 os.path.relpath)")
  def("cut",      "--(complement|output-delimiter)",                            "cut --complement/--output-delimiter is absent on macOS cut")
  def("xargs",    "-[A-Za-z]*d([^A-Za-z]|$)",                                   "xargs -d is absent on macOS xargs (use -0 with a NUL stream)")
  def("tar",      "--(transform|sort|mtime)",                                   "tar --transform/--sort/--mtime: bsdtar rejects them (python3 tarfile)")
  def("df",       "--output",                                                   "df --output is absent on macOS df")
  def("readlink", "-m",                                                         "readlink -m is absent on macOS readlink")
  def("(env|cat|ls|cp|mv|rm|mkdir|head|tail|tr|cut|wc|touch|chmod|sleep|basename|dirname|paste|find|awk)", "--version", "<tool> --version is GNU-only: BSD/macOS env, cat, ls ... have no --version and exit non-zero (2026-12-13: a cache key probing `env --version` stopped make selftests on a Mac); test presence with command -v")
  GUARD = "uname|OSTYPE|command -v g(sed|date|stat|grep|base64|mktemp|du|cp|mv|find|head|touch|xargs|tar|cut|df|readlink|realpath)|[^A-Za-z](gsed|gdate|gstat|ggrep|gbase64|gmktemp|gdu|gfind|ghead|gtouch|gxargs|gtar|gcut|gdf|greadlink|grealpath)[[:space:]]|date[[:space:]][^;]*-[A-Za-z]*[jr][[:space:]]|stat -f|docker|dx |dc (run|exec)|bk_in"
}
function def(cmd, opt, msg) { n++; re[n] = P cmd "[[:space:]]" (opt == "--version" ? "" : A) opt; text[n] = msg } # --version is only ever the FIRST word after the tool (`head -n 1) x $(y --version` is not a head flag)
FNR == 1 { lastguard = -100 }
/^[ \t]*#/ { next }
{
  if ($0 ~ GUARD) lastguard = FNR
  if (FNR - lastguard <= 8) next
  for (k = 1; k <= n; k++) if ($0 ~ re[k]) print FILENAME "\t" FNR "\t" text[k]
}'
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

# shfind ROOT... -> the shell scripts under the roots, one per line, relative to the cwd. With SCAN_FILES set (the `--files` mode below) it is
# those files only (the ones that exist under a root), so every rule of scan_tree below runs unchanged on a push's changed files.
SCAN_FILES=()
shfind() {
  local f r
  if (( ${#SCAN_FILES[@]} == 0 )); then find "$@" -name '*.sh' -type f -not -path '*/node_modules/*' 2>/dev/null; return 0; fi
  for f in "${SCAN_FILES[@]}"; do
    [[ $f == *.sh && -f $f && $f != */node_modules/* ]] || continue
    for r in "$@"; do case "$f" in "$r"/*) printf '%s\n' "$f"; break ;; esac; done
  done
}

# scan_tree DIR -> prints one finding per line, returns the count in $FINDINGS (a global: no subshell)
FINDINGS=0; FILES=0; OUT=""
scan_tree() {
  local dir=$1 f rel hits e tmp h_hd h_sq h_b4 h_rf h_vi cm
  FINDINGS=0; FILES=0; OUT=""
  # BATCHED (2026-12, CI budget): the per-file greps / awk of this loop used to be ~14 forks per script (379 scripts = 26 cpu-s, the
  # bulk of the suite). Each pattern now runs ONCE over the whole file list and yields the FIRST non-comment hit of each file, in
  # file-list order, so the loop below merge-joins the streams (fds 3-7) instead of forking: same rules, same findings, same order.
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/bash-portability-scan.XXXXXX") || return 2
  (cd "$dir" && shfind _shared prod-* | sort | sed "s|^|$dir/|") > "$tmp/files"
  tr '\n' '\0' < "$tmp/files" > "$tmp/files0"
  cm='^[^:]+:[0-9]+:[[:space:]]*#'
  xargs -0 grep -nHE "$HD_RE" < "$tmp/files0" 2>/dev/null | grep -vE "$cm" | awk -F: '!s[$1]++' > "$tmp/hd"
  xargs -0 grep -nHE "$SUBQ_RE" < "$tmp/files0" 2>/dev/null | grep -vE "$cm" | awk -F: '!s[$1]++' > "$tmp/sq"
  xargs -0 grep -nHE "$B4_RE" < "$tmp/files0" 2>/dev/null | grep -vE "$cm|wait[[:space:]]+-n[^|]*\|\|" | awk -F: '!s[$1]++' > "$tmp/b4"
  xargs -0 grep -l 'BASH_VERSINFO' < "$tmp/files0" 2>/dev/null > "$tmp/vi"
  # refuses(), once per file over the whole list (the state resets at each file's first line)
  xargs -0 awk '
    /^[[:space:]]*#/ { if (FNR == 1 && NR > 1) { if (found) print prev; found = 0; left = 0 } prev = FILENAME; next }
    { if (FNR == 1 && NR > 1) { if (found) print prev; found = 0; left = 0 } prev = FILENAME }
    /BASH_VERSINFO/ && (/<[[:space:]]*4/ || /-lt[[:space:]]+4/) { left = 5 }
    left > 0 { if ($0 ~ /(exit|return)[[:space:]]+[1-9]/) { found = 1 } left-- }
    END { if (found) print prev }' < "$tmp/files0" > "$tmp/rf" 2>/dev/null
  exec 3<"$tmp/hd" 4<"$tmp/sq" 5<"$tmp/b4" 6<"$tmp/rf" 7<"$tmp/vi"
  IFS= read -r h_hd <&3 || h_hd=; IFS= read -r h_sq <&4 || h_sq=; IFS= read -r h_b4 <&5 || h_b4=; IFS= read -r h_rf <&6 || h_rf=; IFS= read -r h_vi <&7 || h_vi=
  while IFS= read -r f; do
    rel=${f#"$dir"/}; FILES=$((FILES + 1))
    local hd_hit='' sq_hit='' b4_hit='' is_ref=0 is_vi=0
    if [[ -n $h_hd && $h_hd == "$f:"* ]]; then hd_hit=${h_hd#"$f:"}; IFS= read -r h_hd <&3 || h_hd=; fi
    if [[ -n $h_sq && $h_sq == "$f:"* ]]; then sq_hit=${h_sq#"$f:"}; IFS= read -r h_sq <&4 || h_sq=; fi
    if [[ -n $h_b4 && $h_b4 == "$f:"* ]]; then b4_hit=${h_b4#"$f:"}; IFS= read -r h_b4 <&5 || h_b4=; fi
    if [[ -n $h_rf && $h_rf == "$f" ]]; then is_ref=1; IFS= read -r h_rf <&6 || h_rf=; fi
    if [[ -n $h_vi && $h_vi == "$f" ]]; then is_vi=1; IFS= read -r h_vi <&7 || h_vi=; fi
    if ! in_list "$rel" ${NO_PARSE[@]+"${NO_PARSE[@]}"} && ! hits=$(/bin/bash -n "$f" 2>&1); then
      FINDINGS=$((FINDINGS + 1)); OUT+="PARSE   $rel: $(head -n1 <<<"$hits" | cut -c1-140)"$'\n'
    fi
    if ! in_list "$rel" ${HEREDOC_OK[@]+"${HEREDOC_OK[@]}"} ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && [[ -n $hd_hit ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="HEREDOC $rel:${hd_hit%%:*}: a quoted heredoc assigned through \$(cat <<...): bash 3.2 mis-parses it; use IFS= read -r -d '' VAR <<'X'"$'\n'
    fi
    if ! in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && [[ -n $sq_hit ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="SUBQ    $rel:${sq_hit%%:*}: quoted replacement in a \${v/pat/\"rep\"}: bash 3.2 keeps the quotes; write \${v/\"\$a\"/\$b} and shopt -u patsub_replacement"$'\n'
    fi
    in_list "$rel" ${CONTAINER_ONLY[@]+"${CONTAINER_ONLY[@]}"} ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
    if [[ $is_ref == 1 ]]; then
      local e ok_debt=0
      for e in ${DEBT[@]+"${DEBT[@]}"}; do [[ ${e%% | *} == "$rel" ]] && ok_debt=1; done
      if [[ $ok_debt -eq 0 ]]; then
        FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $rel: refuses on bash < 4 (BASH_VERSINFO test then exit): port it to run on 3.2, or add a dated BASH4_REFUSAL_DEBT entry"$'\n'
      fi
      continue
    fi
    [[ $is_vi == 1 ]] && continue
    if [[ -n $b4_hit ]]; then
      FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $rel:${b4_hit%%:*}: bash-4+ feature with no BASH_VERSINFO guard: $(cut -d: -f2- <<<"$b4_hit" | sed 's/^[[:space:]]*//' | cut -c1-90)"$'\n'
    fi
  done < "$tmp/files"
  exec 3<&- 4<&- 5<&- 6<&- 7<&-
  rm -rf "$tmp"
  if [[ $EMPTYARR_RULE == on ]]; then
    local ea_f ea_l ea_n ea_seen=" "
    while IFS=$'\t' read -r ea_f ea_l ea_n; do
      rel=${ea_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
      ea_seen+="$rel "
      for e in ${EMPTYARR_DEBT[@]+"${EMPTYARR_DEBT[@]}"}; do [[ ${e%% | *} == "$rel" ]] && continue 2; done
      FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR $rel:$ea_l: unguarded \"\${${ea_n}[@]}\" but $ea_n=() in a set -u file: bash 3.2 aborts on the empty array; write \${${ea_n}[@]+\"\${${ea_n}[@]}\"}"$'\n'
    done < <(cd "$dir" && shfind _shared prod-* | tr '\n' '\0' | xargs -0 awk "$EA_AWK" 2>/dev/null | sed "s|^|$dir/|")
    for e in ${EMPTYARR_DEBT[@]+"${EMPTYARR_DEBT[@]}"}; do
      (( ${#SCAN_FILES[@]} )) && break
      [[ -f $dir/${e%% | *} ]] || continue
      [[ $ea_seen == *" ${e%% | *} "* ]] || { FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR ${e%% | *}: STALE EMPTYARR_DEBT entry, the file has no unguarded empty-able expansion any more: remove the entry"$'\n'; }
      [[ ${e##* | } < $TODAY ]] && { FINDINGS=$((FINDINGS + 1)); OUT+="EMPTYARR ${e%% | *}: EMPTYARR_DEBT entry expired ${e##* | }: guard the expansion"$'\n'; }
    done
  fi
  if [[ $GNUFLAG_RULE == on ]]; then
    local gf_f gf_l gf_m gf_seen=" "
    while IFS=$'\t' read -r gf_f gf_l gf_m; do
      rel=${gf_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} ${CONTAINER_ONLY[@]+"${CONTAINER_ONLY[@]}"} && continue
      gf_seen+="$rel "
      for e in ${GNUFLAG_DEBT[@]+"${GNUFLAG_DEBT[@]}"} ${GNUFLAG_TEXT_ONLY[@]+"${GNUFLAG_TEXT_ONLY[@]}"}; do [[ ${e%% | *} == "$rel" ]] && continue 2; done
      FINDINGS=$((FINDINGS + 1)); OUT+="GNUFLAG $rel:$gf_l: $gf_m; or guard it with a uname / command -v gsed branch, or add a dated GNUFLAG_DEBT entry"$'\n'
    done < <(cd "$dir" && shfind _shared prod-* | tr '\n' '\0' | xargs -0 awk "$GF_AWK" 2>/dev/null | sed "s|^|$dir/|")
    for e in ${GNUFLAG_DEBT[@]+"${GNUFLAG_DEBT[@]}"} ${GNUFLAG_TEXT_ONLY[@]+"${GNUFLAG_TEXT_ONLY[@]}"}; do
      (( ${#SCAN_FILES[@]} )) && break
      [[ -f $dir/${e%% | *} ]] || continue
      [[ $gf_seen == *" ${e%% | *} "* ]] || { FINDINGS=$((FINDINGS + 1)); OUT+="GNUFLAG ${e%% | *}: STALE GNUFLAG entry, the file has no unguarded GNU-only flag any more: remove the entry"$'\n'; }
    done
    for e in ${GNUFLAG_DEBT[@]+"${GNUFLAG_DEBT[@]}"}; do
      (( ${#SCAN_FILES[@]} )) && break
      [[ ${e##* | } < $TODAY ]] && { FINDINGS=$((FINDINGS + 1)); OUT+="GNUFLAG ${e%% | *}: GNUFLAG_DEBT entry expired ${e##* | }: port the flag"$'\n'; }
    done
  fi
  if [[ $STATORDER_RULE == on ]]; then
    local so_f so_l so_m
    while IFS=$'\t' read -r so_f so_l so_m; do
      rel=${so_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
      FINDINGS=$((FINDINGS + 1)); OUT+="STATORDER $rel:$so_l: $so_m: on Linux 'stat -f' is the filesystem report and exits 0, so the '|| stat -c' fallback never runs; put 'stat -c %a P 2>/dev/null' FIRST"$'\n'
    done < <(cd "$dir" && shfind _shared prod-* scripts benchmarks | tr '\n' '\0' | xargs -0 awk "$SO_AWK" 2>/dev/null | sed "s|^|$dir/|")
  fi
  if [[ $SEDBSD_RULE == on ]]; then
    local sb_f sb_l sb_m
    while IFS=$'\t' read -r sb_f sb_l sb_m; do
      rel=${sb_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
      FINDINGS=$((FINDINGS + 1)); OUT+="SEDBSD  $rel:$sb_l: $sb_m: BSD sed (macOS) rejects it; write '{cmd;}' / use awk for a first-match edit"$'\n'
    done < <(cd "$dir" && shfind _shared prod-* scripts benchmarks | tr '\n' '\0' | xargs -0 awk "$SB_AWK" 2>/dev/null | sed "s|^|$dir/|")
  fi
  if [[ $TMPSLASH_RULE == on ]]; then
    local ts_f ts_l ts_m
    while IFS=$'\t' read -r ts_f ts_l ts_m; do
      rel=${ts_f#"$dir"/}
      in_list "$rel" ${TEXT_ONLY[@]+"${TEXT_ONLY[@]}"} && continue
      FINDINGS=$((FINDINGS + 1)); OUT+="TMPSLASH $rel:$ts_l: $ts_m: strip the trailing slash first: _td=\${TMPDIR:-/tmp}; v=\$(mktemp -d \"\${_td%/}/x.XXXXXX\")"$'\n'
    done < <(cd "$dir" && shfind _shared prod-* scripts benchmarks | tr '\n' '\0' | xargs -0 awk "$TS_AWK" 2>/dev/null | sed "s|^|$dir/|")
  fi
  local e p x
  for e in ${DEBT[@]+"${DEBT[@]}"}; do
    (( ${#SCAN_FILES[@]} )) && break   # --files: the debt lists' staleness is a whole-tree fact (the full selftest, CI)
    p=${e%% | *}; x=${e##* | }
    if [[ $x < $TODAY ]]; then FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $p: BASH4_REFUSAL_DEBT entry expired $x: port the script"$'\n'; fi
    if [[ -f $dir/$p ]] && ! refuses "$dir/$p"; then FINDINGS=$((FINDINGS + 1)); OUT+="BASH4   $p: STALE BASH4_REFUSAL_DEBT entry, the file no longer refuses: remove the entry"$'\n'; fi
  done
}

# `--files F...`: run every rule above on JUST these files (the prepush guard's fast gate on the shell a push changes; root = BASH32_ROOT or the
# repo). Prints one finding per line, `RULE file:line: ...`, and exits 1 on any; no fixtures, no whole-tree facts (debt staleness, the sweep floor).
if [[ ${1:-} == --files ]]; then
  shift
  for f in "$@"; do SCAN_FILES+=("${f#./}"); done
  (( ${#SCAN_FILES[@]} )) || { echo "bash-portability-selftest: --files needs at least one file" >&2; exit 2; }
  scan_tree "$root"
  printf '%s' "$OUT"
  echo "bash-portability-selftest --files: $FINDINGS finding(s) in ${#SCAN_FILES[@]} named file(s)"
  (( FINDINGS == 0 ))
  exit $?
fi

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
DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect refuses-listed   clean "$REFUSER"
DEBT=("_shared/x.sh | fixture | 2020-01-01")
expect refuses-expired  "expired" "$REFUSER"
DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect debt-stale       "STALE" "$SH
echo ok"
DEBT=()
expect reads-only       clean "$SH
echo \"bash \${BASH_VERSINFO[0]}\"
if (( BASH_VERSINFO[0] < 4 )); then echo 'old bash, using the slow path'; fi"
DEBT=(${BASH4_REFUSAL_DEBT[@]+"${BASH4_REFUSAL_DEBT[@]}"})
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
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect emptyarr-listed     clean "$SH
set -u
a=()
echo \"$EA\""
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2020-01-01")
expect emptyarr-expired    "EMPTYARR_DEBT entry expired" "$SH
set -u
a=()
echo \"$EA\""
EMPTYARR_DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect emptyarr-stale      "STALE EMPTYARR_DEBT" "$SH
set -u
echo ok"
EMPTYARR_DEBT=()
# mutation: with the rule switched off the RED fixture is NOT flagged, so the RED above is the rule's doing and not an accident of another rule
EMPTYARR_RULE=off
_mb=$bad
expect emptyarr-rule-off   clean "$SH
set -euo pipefail
a=()
for x in \"$EA\"; do echo \"\$x\"; done"
(( bad == _mb )) && echo "MUTATION-RED: emptyarr-rule-off"
EMPTYARR_RULE=on
# GNUFLAG: every kept flag is RED on its own fixture (one line each, no platform branch around it). This file is TEXT_ONLY, so these spellings are inert.
gf_red() { expect "gnuflag-$1" GNUFLAG "$SH
$2"; }
gf_red grep-Z      'find . -name a -print0 | xargs -0 grep -lZ x'
gf_red grep-z      'grep -z needle file'
gf_red grep-P      'grep -oP "a\K b" file'
gf_red sed-i       'sed -i "s/a/b/" file'
gf_red sed-ni      'sed -n -i "s/a/b/p" file'
gf_red sed-in-place 'sed --in-place "s/a/b/" file'
gf_red sed-z       'sed -z "s/a/b/" file'
gf_red date-d      'x=$(date -u -d "@0" +%s)'
gf_red date-date   'date --date=@0'
gf_red touch-d     'touch -d 2020-01-01 file'
gf_red stat-c      'stat -c %a file'
gf_red stat-format 'stat --format=%s file'
gf_red cp-parents  'cp --parents a/b dest'
gf_red cp-t        'cp -t dest a b'
gf_red find-printf 'find . -type f -printf "%p\n"'
gf_red head-n-neg  'head -n -1 file'
gf_red head-c-neg  'head -c -1 file'
gf_red mktemp-suf  'mktemp --suffix=.x'
gf_red env-version   'env --version >/dev/null'
gf_red cat-version   'v=$(cat --version 2>&1)'
gf_red base64-w    'base64 -w0 file'
gf_red du-b        'du -sb dir'
gf_red du-maxdepth 'du --max-depth=1 dir'
gf_red realpath-rel 'realpath --relative-to=. f'
gf_red cut-compl   'cut --complement -f1 file'
gf_red xargs-d     'xargs -d "\n" echo'
gf_red tar-sort    'tar --sort=name -cf t.tar d'
gf_red df-output   'df --output=avail .'
gf_red readlink-m  'readlink -m path'
# not RED: the portable spellings, an exempt line, and text that merely contains a dash-letter
expect gnuflag-portable-sed-i clean "$SH
sed -i.bak \"s/a/b/\" file && rm -f file.bak"
expect gnuflag-dropped-flags  clean "$SH
sed -r 's/(a)/\\1/' f; xargs -r echo < f; sort -V f; readlink -f f; base64 -d < f; grep -E x f; head -n 5 f; tail -n +2 f; du -sk d; stat -f %m f"
expect gnuflag-quoted-text    clean "$SH
sed -n '/^if \\[\\[ -z \"\$x\" ]]/,/^fi\$/p' f; test -n \"\$(grep -c x f)\" -a -z \"\$(echo y)\""
expect gnuflag-comment        clean "$SH
# sed -i s/a/b/ f and date -d @0 and stat -c %a f are GNU-only
echo ok"
expect gnuflag-uname-same-line clean "$SH
if [ \"\$(uname)\" = Linux ]; then stat -c %a f; else stat -f %Lp f; fi"
expect gnuflag-uname-before    clean "$SH
case \$OSTYPE in
  linux*) m=\$(stat -c %a f) ;;
  *)      m=\$(stat -f %Lp f) ;;
esac"
expect gnuflag-gsed-branch     clean "$SH
if command -v gsed >/dev/null; then SED=gsed; else SED=sed; fi
\$SED -i \"s/a/b/\" f"
expect gnuflag-bsd-fallback    clean "$SH
d=\$(date -u -d \"@\$n\" +%F 2>/dev/null || date -u -j -f %s \"\$n\" +%F)"
expect gnuflag-container-line  clean "$SH
docker run --rm img sh -c 'stat -c %a /x'"
expect gnuflag-guard-too-far   GNUFLAG "$SH
# uname
:
:
:
:
:
:
:
:
:
stat -c %a f"
# the debt ratchet: listed = green, expired = RED, stale (no hit left) = RED
GFBODY="$SH
stat -c %a f"
GNUFLAG_DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect gnuflag-debt-listed   clean "$GFBODY"
GNUFLAG_DEBT=("_shared/x.sh | fixture | 2020-01-01")
expect gnuflag-debt-expired  "GNUFLAG_DEBT entry expired" "$GFBODY"
GNUFLAG_DEBT=("_shared/x.sh | fixture | 2099-12-31")
expect gnuflag-debt-stale    "STALE GNUFLAG entry" "$SH
echo ok"
GNUFLAG_DEBT=()
GNUFLAG_TEXT_ONLY=("_shared/x.sh | fixture text")
expect gnuflag-text-listed   clean "$GFBODY"
expect gnuflag-text-stale    "STALE GNUFLAG entry" "$SH
echo ok"
GNUFLAG_TEXT_ONLY=()
# mutation: with the rule off the RED fixtures are NOT flagged, so each RED above is the rule's doing
GNUFLAG_RULE=off
_mb=$bad
expect gnuflag-rule-off-stat clean "$GFBODY"
expect gnuflag-rule-off-sed  clean "$SH
sed -i \"s/a/b/\" file"
(( bad == _mb )) && echo "MUTATION-RED: gnuflag-rule-off"
GNUFLAG_RULE=on
# STATORDER: the BSD-first chain is RED even with a `stat -f` "platform branch" on the line (GNUFLAG's exemption); the GNU-first chain, a uname branch and a lone stat -f stay clean
expect statorder-bsd-first       STATORDER "$SH
m=\$(stat -f %Lp d 2>/dev/null || stat -c %a d)"
expect statorder-bsd-first-L     STATORDER "$SH
[[ \"\$(stat -L -f %Lp d || stat -c %a d)\" == 700 ]]"
expect statorder-gnu-first       clean "$SH
m=\$(stat -c %a d 2>/dev/null || stat -f %Lp d)"
expect statorder-uname-branch    clean "$SH
if [ \"\$(uname)\" = Linux ]; then stat -c %a f; else stat -f %Lp f; fi"
expect statorder-comment         clean "$SH
# m=\$(stat -f %Lp d || stat -c %a d) is the 2026-12-12 bug
echo ok"
STATORDER_RULE=off
_mb=$bad
expect statorder-rule-off        clean "$SH
m=\$(stat -f %Lp d 2>/dev/null || stat -c %a d)"
(( bad == _mb )) && echo "MUTATION-RED: statorder-rule-off"
STATORDER_RULE=on
# SEDBSD: a sed `{...}` block with no `;` before the `}` and the GNU `0,/re/` address are RED; the `;}` spelling, an awk first-match edit and a
# ${var} / {identifier} / awk `{print $2}` that only LOOKS like a block stay clean
expect sedbsd-brace-d       SEDBSD "$SH
sed -E '/a/,/b/{/for: 10m/d}' f"
expect sedbsd-brace-s       SEDBSD "$SH
x() { sub f '/alertname: X\$/{n;s/a/b/}'; }"
expect sedbsd-zero-addr     SEDBSD "$SH
sed '0,/limit: *[0-9]/s//limit: 61/' f"
expect sedbsd-bre-alt       SEDBSD "$SH
sed 's/ lock lock-check\\( \\|\$\\)/ x/' Makefile"
expect sedbsd-ere-alt       clean  "$SH
sed -E 's/ lock lock-check( |\$)/ x/' Makefile"
expect sedbsd-brace-semi    clean  "$SH
sed -E '/a/,/b/{/for: 10m/d;}' f"
expect sedbsd-awk-first     clean  "$SH
awk '!d && /limit: *[0-9]+/ { sub(/[0-9]+/, 61); d = 1 } { print }' f"
expect sedbsd-ident-braces  clean  "$SH
echo '/accounts/{accountId}'; echo \"\${x}\""
expect sedbsd-awk-print     clean  "$SH
v=\$(awk '/^short:/{print \$2}' f)"
expect sedbsd-comment       clean  "$SH
# sed -E '/a/{/b/d}' is the 2026-12-12 bug
echo ok"
SEDBSD_RULE=off
_mb=$bad
expect sedbsd-rule-off      clean  "$SH
sed -E '/a/,/b/{/for: 10m/d}' f"
(( bad == _mb )) && echo "MUTATION-RED: sedbsd-rule-off"
SEDBSD_RULE=on
# TMPSLASH: a `${TMPDIR:-/tmp}/` scratch path later compared as a string (case prefix, [[ == ]], ${x#"$v"}, sed s#$v/##) is RED; the same path only handed to
# mktemp/rm/cat, or built from a stripped base, stays clean
expect tmpslash-case        TMPSLASH "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
case \"\$f\" in \"\$w\"/*) echo in ;; esac"
expect tmpslash-dbl-eq      TMPSLASH "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
[[ \$p == \"\$w\"/* ]] || exit 1"
expect tmpslash-strip       TMPSLASH "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
rel=\"\${p#\"\$w\"/}\""
expect tmpslash-sed-strip   TMPSLASH "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
out=\$(ls -R \"\$w\" | sed \"s#\$w/##g\")"
expect tmpslash-stripped    clean  "$SH
_td=\${TMPDIR:-/tmp}; w=\$(mktemp -d \"\${_td%/}/x.XXXXXX\")
case \"\$f\" in \"\$w\"/*) echo in ;; esac"
expect tmpslash-passthrough clean  "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
echo hi >\"\$w/a\"; cat \"\$w/a\"; rm -rf \"\$w\""
expect tmpslash-comment     clean  "$SH
# w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x\"); [[ \$p == \$w ]]
echo ok"
TMPSLASH_RULE=off
_mb=$bad
expect tmpslash-rule-off    clean  "$SH
w=\$(mktemp -d \"\${TMPDIR:-/tmp}/x.XXXXXX\")
[[ \$p == \"\$w\"/* ]] || exit 1"
(( bad == _mb )) && echo "MUTATION-RED: tmpslash-rule-off"
TMPSLASH_RULE=on
# an unterminated quote is a syntax error in EVERY bash, so this case runs (and counts) on Linux 5.x and macOS 3.2 alike
expect parse-error  PARSE   "$SH
if true; then echo \"unterminated"

# 2b. MAKE4: constructs GNU make 3.81 (macOS) lacks, in the Makefiles this repo vends. Comment lines are skipped; recipe lines (tab-indented) are only checked for
#     the make-level expansions that also run inside a recipe ($(file ...), -O), not for `!=` / `&:` (shell text there).
make4_scan() { # DIR -> prints "path:line: text" per finding
  local f
  while IFS= read -r f; do
    awk -v F="${f#"$1"/}" '
      /^[ \t]*#/ { next }
      {
        line = $0
        if (line ~ /\$\((file|guile|let|intcmp)[ \t]|\$\(\.SHELLSTATUS\)/) bad = 1
        else if (line ~ /^\t/) { if (line ~ /\$\(MAKE\)[^\n]*[ \t](-O|--output-sync)([ \t=]|$)/) bad = 1 }
        else if (line ~ /^[ \t]*(\.ONESHELL|\.RECIPEPREFIX|\.SHELLFLAGS)[ \t]*[:=]|^\.ONESHELL[ \t]*:|^undefine[ \t]/) bad = 1
        else if (line ~ /^[^\t#]*[^ \t:]?[ \t]*:::?=|^[A-Za-z_.][A-Za-z0-9_.]*[ \t]*!=|^[^\t#=]*[ \t]&:([ \t]|$)/) bad = 1
        else if (line ~ /\$\(MAKE\)[^\n]*[ \t](-O|--output-sync)([ \t=]|$)/) bad = 1
        if (bad) { printf "%s:%d: %s\n", F, NR, line; bad = 0 }
      }' "$f"
  done < <(find "$1" \( -path '*/.git' -o -path '*/.wt' -o -path '*/node_modules' \) -prune -o -type f \( -name Makefile -o -name GNUmakefile -o -name '*.mk' \) -print 2>/dev/null | grep -E "^$1/(_shared|prod-[^/]+)/" | sort)
}
make4_out=$(make4_scan "$root")
make4_n=$(find "$root" \( -path '*/.git' -o -path '*/.wt' \) -prune -o -type f \( -name Makefile -o -name '*.mk' \) -print | grep -cE "^$root/(_shared|prod-[^/]+)/")
if [[ $make4_n -lt 20 ]]; then no "MAKE4 sweep saw only $make4_n vended makefile(s): the find is vacuous"; else ok "MAKE4 sweep covers $make4_n vended makefiles"; fi
if [[ -z $make4_out ]]; then ok "no vended makefile uses a GNU make 4-only construct (macOS ships make 3.81)"; else no "MAKE4: a vended makefile uses a construct make 3.81 lacks:"; printf '%s\n' "$make4_out" | sed 's/^/          /'; fi
m4expect() { # NAME WANT(clean|MAKE4) BODY(with real tabs)
  mkdir -p "$work/$1/prod-x"; printf '%b' "$3" > "$work/$1/prod-x/Makefile"
  local o; o=$(make4_scan "$work/$1")
  if [[ $2 == clean ]]; then [[ -z $o ]] && ok "$1: clean makefile stays green" || no "$1: clean makefile flagged: $o"
  else [[ -n $o ]] && ok "$1: RED on MAKE4" || no "$1: wanted MAKE4, got nothing"; fi
}
m4expect make4-clean      clean 'A := 1\nB = x\n# .ONESHELL:\ntest:\n\t@[ "$$a" != "b" ] || echo x\n'
m4expect make4-clean2     clean 'X = $(shell echo hi)\n.PHONY: a\na: b\n\t@echo $(X)\n'
m4expect make4-oneshell   MAKE4 '.ONESHELL:\ntest:\n\t@echo x\n'
m4expect make4-file       MAKE4 'test:\n\t$(file >out,hi)\n'
m4expect make4-grouped    MAKE4 'a b &: c\n\t@touch a b\n'
m4expect make4-undefine   MAKE4 'X = 1\nundefine X\n'
m4expect make4-posixassn  MAKE4 'X ::= 1\n'
m4expect make4-shellassn  MAKE4 'X != date\n'
m4expect make4-recipeprefix MAKE4 '.RECIPEPREFIX = >\n'
m4expect make4-outputsync MAKE4 'all:\n\t$(MAKE) -O -j4 sub\n'

# 3. RUN level: parsing is not running. 2026-12: the rabbitmq and cassandra selftests PARSED under macOS bash 3.2 and then looked hung, because 3.2's
#    `${t/"old"/new}` costs ~13 s on a 19 KB text under a UTF-8 locale (their mutation helpers do it per case, six at a time). A shipped selftest must
#    FINISH under /bin/bash 3.x, so each fixture runs under a hard alarm: the slow construct must NOT finish in 5 s (RED: the guard sees the hang), the
#    prefix/suffix cut the selftests now use must (GREEN). Where /bin/bash is 5.x the slow construct is fast and there is nothing to show: noted, not counted.
runfix() { # NAME BODY -> rc of `/bin/bash` on BODY under a 5 CPU-second limit: 142 = SIGXCPU (it burned 5 s of CPU, i.e. it is too slow), 124 = 120 s WALL hang guard
  # The verdict is CPU time, not wall time: a wall alarm is a speed claim that host load changes (the cut fixture takes 1.6-3.5 s idle and 2.5-6.2 s with 24 CPU hogs, so a 5 s
  # wall alarm flipped it, notes/papers/2026-12-12-flaky-under-load.md); CPU seconds do not grow with the queue. The wall alarm stays only as a hang guard, 30x the idle cost.
  local r
  printf '%s\n' "$2" > "$work/$1.sh"; (ulimit -t 5; LC_ALL=en_US.UTF-8 exec perl -e 'alarm 120; exec @ARGV' /bin/bash "$work/$1.sh" >/dev/null 2>&1) 2>/dev/null; r=$?
  case $r in 152) r=142 ;; 142) r=124 ;; esac
  echo "$r"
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
