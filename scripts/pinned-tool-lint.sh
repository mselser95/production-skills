#!/usr/bin/env bash
# pinned-tool-lint.sh -- RED when a repo script, selftest or Makefile target calls a PINNED external tool (gitleaks, actionlint, shellcheck)
# by its bare name, i.e. runs whatever version is on PATH, instead of resolving it through scripts/pinned-tool.sh. A selftest gave
# different verdicts with brew gitleaks 8.30.1 and the CI-pinned 8.21.2: a suite on an unpinned tool is non-deterministic.
#   pinned-tool-lint.sh [--root DIR] [--allow FILE]
# Scans DIR/scripts (every *.sh, *.py, *.txt-free: shell and python sources, excluding scripts/tests/fixtures, the helper and this lint) and DIR/Makefile.
# NOT scanned: prod-new/** (the template ships to other repos, with its own pins and its own selftests).
# A hit is a command-position use (`gitleaks detect`, `command -v shellcheck`, `$(actionlint)`, `have actionlint`, `| shellcheck`), outside comments.
# benchmarks/pinned-tool-allow.tsv: file<TAB>tool<TAB>reason (reason required); a row that matches no hit is itself a FAIL (a stale excuse).
# Exit 0 clean | 1 unexplained hit or stale allow row | 2 usage / unreadable / empty reason.
# provenance: candidate (ttl 2027-06-30) -- pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); allow=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) root=$(cd "${2:?--root DIR}" && pwd) || exit 2; shift 2 ;;
    --allow) allow="${2:?--allow FILE}"; shift 2 ;;
    -h|--help) sed -n 2,11p "$0"; exit 0 ;;
    *) echo "pinned-tool-lint: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ -n "$allow" ]] || allow="$root/benchmarks/pinned-tool-allow.tsv"
[[ -r "$allow" ]] || { echo "pinned-tool-lint: allowlist $allow is unreadable" >&2; exit 2; }
TOOLS='gitleaks|actionlint|shellcheck'
KW='if|elif|while|until|then|do|else|exec|have|which|time|env'   # the lines handed to the grep are `N:text`, so a line start is `^[0-9]+:`
PRE="(^[0-9]+:|[;&|(\`{!@]|\\\$\\(|(^[0-9]+:|[[:space:]])(${KW})|command -v|type -[a-zA-Z]+|timeout [0-9]+)[[:space:]]*"
RX="${PRE}(${TOOLS})([[:space:]]|\\)|;|\"|\$)"
# allowlist
declare -A okrow; declare -A used
while IFS=$'\t' read -r f t r _; do
  [[ -z "${f// }" || "$f" == \#* ]] && continue
  [[ -n "${t:-}" && -n "${r// }" ]] || { echo "pinned-tool-lint: allowlist row for '$f' has no tool or no reason (a reason is required)" >&2; exit 2; }
  okrow["$f|$t"]=1; used["$f|$t"]=0
done < "$allow"
files=$(cd "$root" && { find scripts -type f \( -name '*.sh' -o -name '*.py' \) -not -path 'scripts/tests/fixtures/*' -not -name pinned-tool.sh -not -name pinned-tool-lint.sh -not -name pinned-tool-lint-selftest.sh 2>/dev/null; [[ -f Makefile ]] && echo Makefile; } | LC_ALL=C sort)
bad=0; scanned=0
while IFS= read -r f; do
  [[ -n "$f" ]] || continue; scanned=$((scanned+1))
  # drop comment lines and trailing ` # comment`, keep the line numbers
  while IFS=: read -r n line; do
    [[ -n "$n" ]] || continue
    # every tool named in command position on a hit line
    for t in $(printf '%s:%s\n' "$n" "$line" | grep -oE "$RX" | grep -oE "(${TOOLS})" | sort -u); do
      k="$f|$t"
      if [[ -n "${okrow[$k]:-}" ]]; then used["$k"]=1; continue; fi
      echo "pinned-tool-lint: RED: $f:$n calls $t by its bare name (version on PATH, not the CI pin): resolve it with scripts/pinned-tool.sh $t, or explain it in benchmarks/pinned-tool-allow.tsv" >&2; bad=$((bad+1))
    done
  done < <(awk '{ l=$0; if (l ~ /^[[:space:]]*#/) next; sub(/[[:space:]]#[[:space:]].*$/, "", l); if (l ~ /^[[:space:]]*(echo|printf)[[:space:]]/) next; print NR ":" l }' "$root/$f" | grep -E "$RX" || true)
done <<< "$files"
for k in "${!okrow[@]}"; do
  [[ "${used[$k]}" == 1 ]] || { echo "pinned-tool-lint: RED: stale allowlist row ${k/|/ } matches no bare call (drop it)" >&2; bad=$((bad+1)); }
done
[[ $scanned -gt 0 ]] || { echo "pinned-tool-lint: FAIL: no file scanned under $root (a check of nothing)" >&2; exit 2; }
if [[ $bad -gt 0 ]]; then echo "pinned-tool-lint: $bad unexplained over $scanned files" >&2; exit 1; fi
echo "ok pinned-tool-lint: $scanned files, 0 unexplained bare calls of $TOOLS"
