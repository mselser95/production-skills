#!/usr/bin/env bash
# pinned-tool-lint.sh -- RED when a repo script, selftest, hook or Makefile calls a PINNED external tool (gitleaks, actionlint, shellcheck)
# by its bare name, i.e. runs whatever version is on PATH, instead of resolving it through scripts/pinned-tool.sh. A selftest gave
# different verdicts with brew gitleaks 8.30.1 and the CI-pinned 8.21.2: a suite on an unpinned tool is non-deterministic.
#   pinned-tool-lint.sh [--root DIR] [--allow FILE] [--counts]
# Scans every tracked file (git ls-files; a plain find when DIR is not a git root) that is: *.sh, *.bash, *.py, *.mk, a Makefile, anything under
# .githooks/, yaml under .github or ci, or whose first line is a shell/python shebang. Excluded: scripts/tests/fixtures, the helper, this lint
# and its selftest, and prod-new/** (the template ships to other repos, with its own pins and its own selftests).
# A hit is the tool name as a whole word, case-insensitively, anywhere on a non-comment line (token-level, see RX below), unless it is the argument
# of pinned-tool.sh. Before matching, backslash-newline is joined and quote-splitting is undone (g""itleaks, g'i'tleaks). A `uses:` line whose
# owner/repo has a tool name as a `-`//-separated component (koalaman/shellcheck-precommit, reviewdog/action-actionlint) is a hit too.
# LIMIT: literal bare names only; indirection is out of scope (a variable, `g${x}itleaks`, `$a$b`, a glob `gitlea[k]s`, string concatenation in
# python); the runtime guarantee is `pinned-tool.sh`'s, not the lint's. The selftest lists those spellings as EXPECTED-MISS so a future fix flips them.
# benchmarks/pinned-tool-allow.tsv: file<TAB>tool<TAB>reason[<TAB>count] (reason required; count = the most hits the row excuses, the lint fails when
# the file has MORE, so a new real call in a listed file is not hidden); a row that matches no hit is itself a FAIL (a stale excuse).
# --counts prints "file<TAB>tool<TAB>hits" for every allowlisted pair (how the count column is filled).
# Exit 0 clean | 1 unexplained hit, stale allow row or count exceeded | 2 usage / unreadable / empty reason / bad count.
# provenance: candidate (ttl 2027-06-30) -- pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); allow=""; showcounts=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) root=$(cd "${2:?--root DIR}" && pwd) || exit 2; shift 2 ;;
    --allow) allow="${2:?--allow FILE}"; shift 2 ;;
    --counts) showcounts=1; shift ;;
    -h|--help) sed -n 2,19p "$0"; exit 0 ;;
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
# The matching itself is the awk program below (RE built from TOOLS).
declare -A okrow; declare -A used; declare -A cnt; declare -A occ
while IFS=$'\t' read -r f t r c _; do
  [[ -z "${f// }" || "$f" == \#* ]] && continue
  [[ -n "${t:-}" && -n "${r// }" ]] || { echo "pinned-tool-lint: allowlist row for '$f' has no tool or no reason (a reason is required)" >&2; exit 2; }
  if [[ -n "${c// }" ]]; then [[ "$c" =~ ^[0-9]+$ ]] || { echo "pinned-tool-lint: allowlist row '$f $t' has a count '$c' that is not an integer" >&2; exit 2; }; cnt["$f|$t"]=$c; fi
  okrow["$f|$t"]=1; used["$f|$t"]=0; occ["$f|$t"]=0
done < "$allow"
# the files: tracked ones when ROOT is a git root, else every file (a planted tree); then by name, by directory, or by a shell/python shebang
cd "$root" || exit 2
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$(pwd -P)" ]]; then all=$(git ls-files); else all=$(find . -type f -not -path './.git/*' | sed 's|^\./||'); fi
cand=$(printf '%s\n' "$all" | grep -vE '^(scripts/tests/fixtures/|prod-new/)|^scripts/(pinned-tool|pinned-tool-lint|tests/pinned-tool-lint-selftest)\.sh$' | LC_ALL=C sort)
named=$(printf '%s\n' "$cand" | grep -E '(\.(sh|bash|py|mk)$)|(^|/)(Makefile|GNUmakefile)$|^\.githooks/|^(.*/)?(\.github|ci)/.*\.ya?ml$' || true)
rest=$(comm -13 <(printf '%s\n' "$named" | LC_ALL=C sort) <(printf '%s\n' "$cand") | grep -v '^$' || true)
shebang=""
[[ -z "$rest" ]] || shebang=$(printf '%s\n' "$rest" | tr '\n' '\0' | xargs -0 awk 'FNR==1 { if ($0 ~ /^#!.*(sh|python)/) print FILENAME; nextfile }' 2>/dev/null || true)
files=$(printf '%s\n%s\n' "$named" "$shebang" | grep -v '^$' | LC_ALL=C sort -u)
# awk: join backslash-newline, drop comments, then per line print "N:tool" once per tool found (original text, the quote-split-undone text,
# or a `uses:` owner/repo component). The #M:<rule> tags mark the single line the selftest mutates to prove each rule load-bearing.
PROG='
function strip(s) {
  gsub("(" tools ")\\.[A-Za-z]", "FILE.", s)
  gsub("pinned-tool\\.sh[\"\047]?[[:space:]]+[\"\047]?(" tools ")", "", s)
  return s
}
function unq(s) {
  gsub(/""/, "", s); gsub(/\047\047/, "", s)
  while (match(s, /[A-Za-z0-9]["\047]+[A-Za-z0-9]/)) s = substr(s, 1, RSTART) substr(s, RSTART + RLENGTH - 1)
  return s
}
function usesrule(s, t,   v, k, m, P) {
  if (s !~ /^[[:space:]]*-?[[:space:]]*uses:/) return 0
  v = s; sub(/^[^:]*uses:[[:space:]]*/, "", v); gsub(/["\047]/, "", v); sub(/@.*$/, "", v); sub(/[[:space:]].*$/, "", v)
  m = split(v, P, /[\/-]/)
  for (k = 1; k <= m; k++) if (P[k] == t) return 1
  return 0
}
function emit(n, l,   q, i, t, hit) {
  l = tolower(l)  #M:case
  sub(/[[:space:]]#[[:space:]].*$/, "", l)
  q = strip(unq(l))  #M:qstrip
  l = strip(l)
  if (l !~ any && q !~ any) return
  for (i = 1; i <= nt; i++) {
    t = T[i]; re = "(^|[^A-Za-z0-9_.-])" t "([^A-Za-z0-9_-]|$)"  #M:re
    hit = (l ~ re) || (q ~ re)
    if (usesrule(l, t)) hit = 1  #M:uses
    if (hit) print fname "\t" n "\t" t
  }
}
BEGIN { nt = split(tools, T, "|"); any = tools }
FNR == 1 { if (cont) emit(start, buf); cont = 0; buf = ""; fname = FILENAME }
{
  l = $0
  if (!cont) { if (l ~ /^[[:space:]]*#/) next; start = FNR; buf = "" }
  if (l ~ /\\$/) { buf = buf substr(l, 1, length(l) - 1); cont = 1; next }
  buf = buf l; cont = 0; emit(start, buf); buf = ""
}
END { if (cont) emit(start, buf) }
'
bad=0; scanned=$(printf '%s\n' "$files" | grep -c .)
# ONE awk over every scanned file (a per-file spawn is the slow part); a continuation never crosses a file (FNR == 1 flushes it)
while IFS=$'\t' read -r f n t; do
  [[ -n "$n" ]] || continue
  k="$f|$t"
  if [[ -n "${okrow[$k]:-}" ]]; then used["$k"]=1; occ["$k"]=$(( ${occ[$k]} + 1 )); continue; fi
  echo "pinned-tool-lint: RED: $f:$n names $t outside pinned-tool.sh (a bare call runs the version on PATH, not the CI pin): resolve it with scripts/pinned-tool.sh $t, or explain it in benchmarks/pinned-tool-allow.tsv" >&2; bad=$((bad+1))
done < <(if [[ -n "$files" ]]; then printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 awk -v tools="$TOOLS" "$PROG"; fi)
for k in "${!okrow[@]}"; do
  [[ "${used[$k]}" == 1 ]] || { echo "pinned-tool-lint: RED: stale allowlist row ${k/|/ } matches no occurrence (drop it)" >&2; bad=$((bad+1)); continue; }
  if [[ -n "${cnt[$k]:-}" ]] && [[ ${occ[$k]} -gt ${cnt[$k]} ]]; then  #M:count
    echo "pinned-tool-lint: RED: ${k/|/ } has ${occ[$k]} occurrences, its allowlist row excuses ${cnt[$k]} (a new call in a listed file is not covered: resolve it with scripts/pinned-tool.sh, or raise the count with a reason)" >&2; bad=$((bad+1))
  fi
done
if [[ $showcounts == 1 ]]; then for k in "${!okrow[@]}"; do printf '%s\t%s\t%s\n' "${k%%|*}" "${k##*|}" "${occ[$k]}"; done | LC_ALL=C sort; fi
[[ $scanned -gt 0 ]] || { echo "pinned-tool-lint: FAIL: no file scanned under $root (a check of nothing)" >&2; exit 2; }
if [[ $bad -gt 0 ]]; then echo "pinned-tool-lint: $bad unexplained over $scanned files" >&2; exit 1; fi
echo "ok pinned-tool-lint: $scanned files, 0 unexplained occurrences of $TOOLS"
