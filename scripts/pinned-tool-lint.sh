#!/usr/bin/env bash
# pinned-tool-lint.sh -- RED when a repo script, selftest or Makefile target calls a PINNED external tool (gitleaks, actionlint, shellcheck)
# by its bare name, i.e. runs whatever version is on PATH, instead of resolving it through scripts/pinned-tool.sh. A selftest gave
# different verdicts with brew gitleaks 8.30.1 and the CI-pinned 8.21.2: a suite on an unpinned tool is non-deterministic.
#   pinned-tool-lint.sh [--root DIR] [--allow FILE]
# Scans DIR/scripts (*.sh, *.py, excluding scripts/tests/fixtures, the helper and this lint), DIR/Makefile and the yaml under DIR/.github and DIR/ci.
# NOT scanned: prod-new/** (the template ships to other repos, with its own pins and its own selftests).
# A hit is the tool name as a whole word anywhere on a non-comment line (token-level, see RX below), unless it is the argument of pinned-tool.sh.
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
# TOKEN-LEVEL (blunt over clever): the tool name as a whole word ANYWHERE on a non-comment line is a finding. A word is not glued to
# [A-Za-z0-9_-] before it, to [A-Za-z0-9_-] after it, nor part of a dotted file name (`.gitleaks.toml`, `gitleaks.toml`); an absolute path
# (`/opt/homebrew/bin/gitleaks`), a quote, `$(...)`, `command -v`, `xargs`, `find -exec`, `env -i`, `nice`, `sudo`, `bash -c '...'`, a variable
# assignment (`GL=gitleaks`) and a `for t in gitleaks ...` list all hit by that one rule. The only exemption: the occurrence is the argument of
# pinned-tool.sh (`pinned-tool.sh gitleaks`), which is stripped first. A false positive (echo text, a workflow install step) goes to the allowlist with a reason.
RX="(^|[^A-Za-z0-9_.-])(${TOOLS})([^A-Za-z0-9_-]|\$)"
# allowlist
declare -A okrow; declare -A used
while IFS=$'\t' read -r f t r _; do
  [[ -z "${f// }" || "$f" == \#* ]] && continue
  [[ -n "${t:-}" && -n "${r// }" ]] || { echo "pinned-tool-lint: allowlist row for '$f' has no tool or no reason (a reason is required)" >&2; exit 2; }
  okrow["$f|$t"]=1; used["$f|$t"]=0
done < "$allow"
files=$(cd "$root" && { find scripts -type f \( -name '*.sh' -o -name '*.py' \) -not -path 'scripts/tests/fixtures/*' -not -name pinned-tool.sh -not -name pinned-tool-lint.sh -not -name pinned-tool-lint-selftest.sh 2>/dev/null; find .github ci -type f \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null; [[ -f Makefile ]] && echo Makefile; } | LC_ALL=C sort)
bad=0; scanned=0
while IFS= read -r f; do
  [[ -n "$f" ]] || continue; scanned=$((scanned+1))
  # drop comment lines and trailing ` # comment` and the sanctioned `pinned-tool.sh <tool>` argument, keep the line numbers
  while IFS=: read -r n line; do
    [[ -n "$n" ]] || continue
    for t in $(printf '%s\n' "$line" | grep -oE "(^|[^A-Za-z0-9_.-])(${TOOLS})([^A-Za-z0-9_-]|\$)" | grep -oE "(${TOOLS})" | sort -u); do
      k="$f|$t"
      if [[ -n "${okrow[$k]:-}" ]]; then used["$k"]=1; continue; fi
      echo "pinned-tool-lint: RED: $f:$n names $t outside pinned-tool.sh (a bare call runs the version on PATH, not the CI pin): resolve it with scripts/pinned-tool.sh $t, or explain it in benchmarks/pinned-tool-allow.tsv" >&2; bad=$((bad+1))
    done
  done < <(awk '{ l=$0; if (l ~ /^[[:space:]]*#/) next; sub(/[[:space:]]#[[:space:]].*$/, "", l); gsub(/(gitleaks|actionlint|shellcheck)\.[A-Za-z]/, "FILE.", l); gsub(/pinned-tool\.sh["'"'"']?[[:space:]]+["'"'"']?(gitleaks|actionlint|shellcheck)/, "", l); print NR ":" l }' "$root/$f" | grep -E "$RX" || true)
done <<< "$files"
for k in "${!okrow[@]}"; do
  [[ "${used[$k]}" == 1 ]] || { echo "pinned-tool-lint: RED: stale allowlist row ${k/|/ } matches no occurrence (drop it)" >&2; bad=$((bad+1)); }
done
[[ $scanned -gt 0 ]] || { echo "pinned-tool-lint: FAIL: no file scanned under $root (a check of nothing)" >&2; exit 2; }
if [[ $bad -gt 0 ]]; then echo "pinned-tool-lint: $bad unexplained over $scanned files" >&2; exit 1; fi
echo "ok pinned-tool-lint: $scanned files, 0 unexplained occurrences of $TOOLS"
