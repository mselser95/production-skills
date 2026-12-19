#!/usr/bin/env bash
# suite-inputs-confirm.sh -- turn the ADVISORY proposals of suite-input-closure.py into CONFIRMED rows, by strace.
#
# Usage: suite-inputs-confirm.sh [--root DIR] [--tsv REAL_TSV] [<suite>...]
#   no suite  every row of the real tsv that still carries a `.` column (the unmeasured ones)
# Steps: (1) run the proposer; (2) write a SCRATCH tsv with each proposal, carrying over the `tool:*` and `@*` columns
# (@git, @plain-strace, @warm-go, ...) of the current real row and the shared `@tools` row; a proposal that is `.` is REFUSED
# (nothing to confirm); (3) run `suite-inputs-check.sh --tsv <scratch> <suites>` (strace, Linux only); (4) print per suite
#   CONFIRMED <suite>  and then the ready-to-paste tsv line (tab separated), or
#   KEEP-DOT  <suite>  and the UNDECLARED lines (the proposal is too narrow: the row stays `.`), or
#   UNVERIFIED <suite> when the tracer gave no verdict (UNTRACED, TRACE-FAULT, SUITE-FAILED ...).
# It NEVER writes the real tsv: pasting a CONFIRMED line is a human step. One clean trace is weaker than proof for a suite
# that branches on env or data: a confirmed row is evidence for the run that was traced, not for every run.
# Env (selftest seams): CONFIRM_PROPOSER, CONFIRM_TRACER (executables), CONFIRM_STRACE_BIN (default strace).
# Exit: 0 every suite CONFIRMED - 1 some suite was refused, KEEP-DOT or UNVERIFIED - 64 usage / strace missing / tracer 64.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { echo "suite-inputs-confirm: $*" >&2; exit 64; }
root=$here; real=''; suites=()
while (($#)); do
  case $1 in
    --root) (($# > 1)) || die "--root needs a value"; root=$2; shift 2 ;;
    --tsv) (($# > 1)) || die "--tsv needs a value"; real=$2; shift 2 ;;
    -*) die "unknown flag $1" ;;
    *) suites+=("$1"); shift ;;
  esac
done
root=$(cd "$root" 2>/dev/null && pwd -P) || die "no such root"
[ -n "$real" ] || real=$root/benchmarks/suite-inputs.tsv
[ -r "$real" ] || die "no declaration at $real"
tracer=${CONFIRM_TRACER:-$here/scripts/suite-inputs-check.sh}
proposer=${CONFIRM_PROPOSER:-}
sb=${CONFIRM_STRACE_BIN:-strace}
command -v "$sb" >/dev/null 2>&1 || die "strace is not installed (Linux only): confirmation needs a real trace, run this on a Linux host or in CI; nothing was confirmed"

if ((${#suites[@]} == 0)); then
  while IFS= read -r s; do suites+=("$s"); done < <(awk -F'\t' '/^#/ || NF < 2 || $1 == "@tools" {next} {for (i = 2; i <= NF; i++) if ($i == ".") {print $1; break}}' "$real")
fi
((${#suites[@]})) || die "no suite to confirm"

S=$(mktemp -d "${TMPDIR:-/tmp}/suite-confirm.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$S"' EXIT
if [ -n "$proposer" ]; then
  "$proposer" --root "$root" --tsv "$real" "${suites[@]}" >"$S/prop" 2>"$S/prop.err"
else
  python3 -I -B "$here/scripts/suite-input-closure.py" --root "$root" --tsv "$real" "${suites[@]}" >"$S/prop" 2>"$S/prop.err"
fi
prc=$?
((prc == 0)) || { cat "$S/prop.err" >&2; die "the proposer failed (exit $prc)"; }

# scratch tsv: the shared @tools row of the real tsv, then one row per proposal (carry-over columns from the real row)
scratch=$S/scratch.tsv
awk -F'\t' '$1 == "@tools"' "$real" >"$scratch"
refused=()
traced=()
for s in "${suites[@]}"; do
  line=$(awk -F'\t' -v s="$s" '$1 == s {print; exit}' "$S/prop")
  [ -n "$line" ] || { refused+=("$s"); echo "REFUSED $s: the proposer printed no proposal"; continue; }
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

nconf=0
for s in "${traced[@]+"${traced[@]}"}"; do
  vline=$(grep -F "suite-inputs: $s: VERDICT=" "$S/trace" | head -n 1)
  verdict=$(printf '%s' "$vline" | sed -n 's/.*VERDICT=\([A-Za-z-]*\).*/\1/p')
  case $verdict in
    ok)
      nconf=$((nconf + 1))
      echo "CONFIRMED $s"
      awk -F'\t' -v s="$s" '$1 == s {print; exit}' "$scratch" | sed 's/^/  /' ;;
    UNDECLARED-READ | UNDECLARED-TOOL)
      echo "KEEP-DOT $s ($verdict): the proposal is too narrow, the row stays '.'"
      grep -E "^(UNDECLARED|UNRESOLVED)[A-Z-]* $s " "$S/trace" | sed 's/^/  /' ;;
    *)
      echo "UNVERIFIED $s (${verdict:-no verdict}): the tracer gave no pass or fail for this row" ;;
  esac
done
echo "suite-inputs-confirm: $nconf confirmed of ${#suites[@]} (${#refused[@]} refused); the real tsv was not written"
((nconf == ${#suites[@]}))
