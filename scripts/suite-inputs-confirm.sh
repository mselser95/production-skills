#!/usr/bin/env bash
# suite-inputs-confirm.sh -- turn PROPOSED input rows (from any source: a human, a CI trace) into CONFIRMED rows, by strace.
#
# Usage: suite-inputs-confirm.sh --proposals FILE [--root DIR] [--tsv REAL_TSV] [<suite>...]
#   FILE: tab separated, one line per suite: <suite> TAB <path;path;...> TAB <reason, free text>
#   no suite  every suite of the real tsv that still carries a `.` column (the unmeasured ones)
# Steps: (1) read the proposals file; (2) write a SCRATCH tsv with each proposal, carrying over the `tool:*` and `@*` columns
# (@git, @plain-strace, @warm-go, ...) of the current real row and the shared `@tools` row; a proposal that is `.` is REFUSED
# (nothing to confirm); (3) run `suite-inputs-check.sh --tsv <scratch> <suites>` (strace, Linux only); (4) print per suite
#   CONFIRMED <suite>  and then the ready-to-paste tsv line (tab separated), or
#   KEEP-DOT  <suite>  and the UNDECLARED lines (the proposal is too narrow: the row stays `.`), or
#   UNVERIFIED <suite> when the tracer gave no verdict (UNTRACED, TRACE-FAULT, SUITE-FAILED ...).
# It NEVER writes the real tsv: pasting a CONFIRMED line is a human step. One clean trace is weaker than proof for a suite
# that branches on env or data: a confirmed row is evidence for the run that was traced, not for every run.
# Env (selftest seams): CONFIRM_TRACER (executable), CONFIRM_STRACE_BIN (default strace).
# The proposals file is validated whole BEFORE any tracing; any violation exits 2 with a specific message: a control char or CR,
# an empty file, a row that is not <suite> TAB <paths> [TAB <reason>] (2 or 3 fields), a suite absent from the real tsv, a duplicate
# suite row, an empty element, `.` as an element of a list, an absolute path, a `..` component, or a path that resolves (symlinks
# included) outside --root, or that is the root itself, a symlink loop or a dangling link (refused), or that is not canonical (leading/trailing whitespace, a trailing `/`, `./x`, `a//b`, `/./`: refused, not normalised).
# A suite with more than one VERDICT line in the trace is UNVERIFIED (never the first one). The validation runs before the strace check. `@x` / `tool:x` elements are carried columns, not paths.
# CONFIRMED needs the tracer line `VERDICT=ok` AND `reads=N` with N > 0 AND no UNDECLARED/UNRESOLVED line for the suite. The tracer
# prints no read set; `ok` means every traced read is covered by the row (= the proposal plus carried columns), so subset-of-proposal
# is the tracer's own verdict. UNTRACED, TRACE-FAULT*, NO-TRACE, reads=0 or no reads= are UNVERIFIED, never CONFIRMED.
# Exit: 0 every suite CONFIRMED - 1 some suite was refused, KEEP-DOT or UNVERIFIED - 2 invalid proposals file - 64 usage / strace missing / tracer 64.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { echo "suite-inputs-confirm: $*" >&2; exit 64; }
root=$here; real=''; props=''; suites=()
while (($#)); do
  case $1 in
    --root) (($# > 1)) || die "--root needs a value"; root=$2; shift 2 ;;
    --tsv) (($# > 1)) || die "--tsv needs a value"; real=$2; shift 2 ;;
    --proposals) (($# > 1)) || die "--proposals needs a value"; props=$2; shift 2 ;;
    -*) die "unknown flag $1" ;;
    *) suites+=("$1"); shift ;;
  esac
done
root=$(cd "$root" 2>/dev/null && pwd -P) || die "no such root"
[ -n "$real" ] || real=$root/benchmarks/suite-inputs.tsv
[ -r "$real" ] || die "no declaration at $real"
tracer=${CONFIRM_TRACER:-$here/scripts/suite-inputs-check.sh}
[ -n "$props" ] || die "--proposals FILE is required"
[ -r "$props" ] || die "cannot read proposals $props"

if ((${#suites[@]} == 0)); then
  while IFS= read -r s; do suites+=("$s"); done < <(awk -F'\t' '/^#/ || NF < 2 || $1 == "@tools" {next} {for (i = 2; i <= NF; i++) if ($i == ".") {print $1; break}}' "$real")
fi
((${#suites[@]})) || die "no suite to confirm"

S=$(mktemp -d "${TMPDIR:-/tmp}/suite-confirm.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$S"' EXIT
cp "$props" "$S/prop"

bad() { echo "suite-inputs-confirm: invalid proposals: $*" >&2; exit 2; }
# resolve $root/$1: prints three lines, a flag (O ok, E a link that cannot be resolved: a loop or a dangling link), the
# realpath (symlinks followed, `..` normalised, non-strict so a dangling link still has a place) and the root's realpath.
# Strict resolution decides the flag: a loop or a dangling link raises, a merely missing file does not make a link dangling.
rp() {
  python3 -I -c '
import os, sys
r = os.path.realpath(sys.argv[1]); p = os.path.join(sys.argv[1], sys.argv[2]); f = "O"
try:
    d = os.path.realpath(p, strict=True)
except OSError:
    d = os.path.realpath(p); q = sys.argv[1]
    for c in sys.argv[2].split("/"):
        q = os.path.join(q, c)
        if os.path.islink(q) and not os.path.exists(q): f = "E"
print(f); print(d); print(r)' "$root" "$1"
}
# inside <rel>: 0 inside the root, 1 outside it, 2 the root itself, 3 a loop or dangling link (cannot resolve)
inside() {
  local fl d r
  { IFS= read -r fl; IFS= read -r d; IFS= read -r r; } < <(rp "$1") || return 1
  case $d/ in "$r"/*) ;; *) return 1 ;; esac
  [ "$d" = "$r" ] && return 2
  [ "$fl" = E ] && return 3
  return 0
}
validate() {
  local n=0 ln line f s ps reason e seen=$'\n' nf
  [ -s "$props" ] || bad "the file is empty"
  if LC_ALL=C tr -d '\t\n' <"$props" | LC_ALL=C grep -q '[[:cntrl:]]'; then bad "a control character (CR included) is in the file"; fi
  ln=0
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln + 1))
    case $line in '#'*) continue ;; esac
    n=$((n + 1))
    nf=$(printf '%s' "$line" | awk -F'\t' '{print NF}')
    { [ "$nf" = 2 ] || [ "$nf" = 3 ]; } || bad "line $ln has $nf tab-separated fields, want <suite> TAB <paths> [TAB <reason>]"
    s=$(printf '%s' "$line" | cut -f1); ps=$(printf '%s' "$line" | cut -f2)
    [ -n "$s" ] || bad "line $ln has an empty suite name"
    awk -F'\t' -v s="$s" '$1 == "@tools" {next} $1 == s {f = 1} END {exit !f}' "$real" || bad "line $ln: suite '$s' is not a row of $real"
    case $seen in *$'\n'"$s"$'\n'*) bad "line $ln: duplicate row for suite '$s'" ;; esac
    seen=$seen$s$'\n'
    [ -n "$ps" ] || bad "line $ln: empty path list for '$s'"
    while IFS= read -r e; do
      [ -n "$e" ] || bad "line $ln: an empty element in the path list of '$s'"
      case $e in
        @* | tool:*) continue ;;
        .) [ "$ps" = . ] && continue; bad "line $ln: '.' inside the path list of '$s'" ;;
        /*) bad "line $ln: absolute path '$e' for '$s'" ;;
      esac
      case $e in
        *[[:space:]] | [[:space:]]*) bad "line $ln: leading/trailing whitespace in '$e' for '$s'" ;;
        */ | ./* | *//* | */./* | */.) bad "line $ln: non-canonical path '$e' for '$s' (trailing '/', './', '//' or '/./' are refused, not normalised)" ;;
      esac
      case /$e/ in */../*) bad "line $ln: '..' component in '$e' for '$s'" ;; esac
      inside "$e"
      case $? in
        0) ;;
        2) bad "line $ln: '$e' for '$s' resolves to the root itself" ;;
        3) bad "line $ln: '$e' for '$s': cannot resolve (a symlink loop or a dangling link)" ;;
        *) bad "line $ln: '$e' for '$s' resolves outside the root" ;;
      esac
    done < <(printf '%s' "$ps" | tr ';' '\n'; printf '\n')
  done <"$props"
  ((n > 0)) || bad "the file holds no row"
}
validate
sb=${CONFIRM_STRACE_BIN:-strace}
command -v "$sb" >/dev/null 2>&1 || die "strace is not installed (Linux only): confirmation needs a real trace, run this on a Linux host or in CI; nothing was confirmed"

# scratch tsv: the shared @tools row of the real tsv, then one row per proposal (carry-over columns from the real row)
scratch=$S/scratch.tsv
awk -F'\t' '$1 == "@tools"' "$real" >"$scratch"
refused=()
traced=()
for s in "${suites[@]}"; do
  line=$(awk -F'\t' -v s="$s" '$1 == s {print; exit}' "$S/prop")
  [ -n "$line" ] || { refused+=("$s"); echo "REFUSED $s: the proposals file has no line for it"; continue; }
  prop=$(printf '%s' "$line" | cut -f2)
  if [ "$prop" = . ] || [ -z "$prop" ]; then
    refused+=("$s"); echo "REFUSED $s: the proposal is '.' ($(printf '%s' "$line" | cut -f3)); there is nothing to confirm"; continue
  fi
  carry=$(awk -F'\t' -v s="$s" '$1 == s {for (i = 2; i <= NF; i++) if ($i ~ /^tool:/ || $i ~ /^@/) printf "\t%s", $i; exit}' "$real")
  row=$(printf '%s' "$prop" | tr ';' '\n' | awk -v s="$s" -v carry="$carry" '
    {if (!seen[$0]++) {paths = paths "\t" $0}}
    END {n = split(carry, c, "\t"); extra = ""; for (i = 2; i <= n; i++) if (!seen[c[i]]++) extra = extra "\t" c[i]; print s paths extra}')
  printf '%s\n' "$row" >>"$scratch"
  traced+=("$s")
done

if ((${#traced[@]})); then
  "$tracer" --root "$root" --tsv "$scratch" "${traced[@]}" >"$S/trace" 2>&1
  trc=$?
  ((trc == 64)) && { tail -n 5 "$S/trace" >&2; die "the tracer could not run (exit 64)"; }
else
  : >"$S/trace"
fi

# the UNDECLARED/UNRESOLVED lines of one suite, the suite compared as a plain string (never as a regex)
undecl() { awk -v s="$1" '$1 ~ /^(UNDECLARED|UNRESOLVED)[A-Z-]*$/ && $2 == s' "$S/trace"; }
nconf=0
for s in "${traced[@]+"${traced[@]}"}"; do
  vlines=$(grep -F "suite-inputs: $s: VERDICT=" "$S/trace")
  nv=$(printf '%s' "$vlines" | grep -c .)
  if ((nv > 1)); then echo "UNVERIFIED $s (${nv} verdict lines): the tracer gave more than one verdict for this suite"; continue; fi
  vline=$vlines
  verdict=$(printf '%s' "$vline" | sed -n 's/.*VERDICT=\([A-Za-z-]*\).*/\1/p')
  case $verdict in
    ok)
      nreads=$(printf '%s' "$vline" | sed -n 's/.* reads=\([0-9][0-9]*\)\( .*\)*$/\1/p')
      if [ -z "$nreads" ] || ((nreads == 0)); then
        echo "UNVERIFIED $s (ok with reads=${nreads:-none}): a pass that read no repo file proves nothing"; continue
      fi
      if [ -n "$(undecl "$s")" ]; then
        echo "KEEP-DOT $s (reads outside the proposal): the proposal is too narrow, the row stays '.'"; continue
      fi
      nconf=$((nconf + 1))
      echo "CONFIRMED $s"
      awk -F'\t' -v s="$s" '$1 == s {print; exit}' "$scratch" | sed 's/^/  /' ;;
    UNDECLARED-READ | UNDECLARED-TOOL)
      echo "KEEP-DOT $s ($verdict): the proposal is too narrow, the row stays '.'"
      undecl "$s" | sed 's/^/  /' ;;
    UNTRACED | TRACE-FAULT | NO-TRACE | *)
      echo "UNVERIFIED $s (${verdict:-no verdict}): the tracer gave no pass or fail for this row" ;;
  esac
done
echo "suite-inputs-confirm: $nconf confirmed of ${#suites[@]} (${#refused[@]} refused); the real tsv was not written"
((nconf == ${#suites[@]}))
