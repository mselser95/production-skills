#!/usr/bin/env bash
# pinned-tool-lint.sh -- RED when a repo script, selftest, hook or Makefile calls a PINNED external tool (gitleaks, actionlint, shellcheck)
# by its bare name, i.e. runs whatever version is on PATH, instead of resolving it through scripts/pinned-tool.sh. A selftest gave
# different verdicts with brew gitleaks 8.30.1 and the CI-pinned 8.21.2: a suite on an unpinned tool is non-deterministic.
#   pinned-tool-lint.sh [--root DIR] [--allow FILE] [--counts]
# Scans every tracked file (git ls-files; a plain find when DIR is not a git root) that is: *.sh, *.bash, *.py, *.mk, a Makefile, anything under
# .githooks/, yaml under .github or ci, or whose first line is a shell/python shebang. Excluded: scripts/tests/fixtures, the helper, this lint
# and its selftest, and prod-new/** (the template ships to other repos, with its own pins and its own selftests).
# The file list is NUL-delimited (git ls-files -z); a name with a newline or a tab is refused (rc 2); a listed path deleted from the worktree is skipped and counted;
# an existing file that is unreadable, an awk/xargs failure, or fewer files read than expected is rc 2 (never a silent skip). No comment/continuation modelling: each physical line AND the backslash-joined line is scanned, a hit in either is a finding.
# A hit is the tool name as a whole word, case-insensitively, anywhere on ANY line, a comment included (no comment stripping) (token-level, see RX below), unless it is the argument
# of pinned-tool.sh. Before matching, backslash-newline is joined and quote-splitting is undone (g""itleaks, g'i'tleaks). A `uses:` line whose
# owner/repo has a tool name as a `-`//-separated component (koalaman/shellcheck-precommit, reviewdog/action-actionlint) is a hit too.
# LIMIT: literal bare names only; indirection is out of scope (a variable, `g${x}itleaks`, `$a$b`, a glob `gitlea[k]s`, string concatenation in
# python); the runtime guarantee is `pinned-tool.sh`'s, not the lint's. The selftest lists those spellings as EXPECTED-MISS so a future fix flips them.
# benchmarks/pinned-tool-allow.tsv: file<TAB>tool<TAB>reason[<TAB>count[<TAB>codecap]] (codecap = the most hits on NON-comment physical lines (^\s*#), a comment mention cannot pay for a real call; reason required; count = the most hits the row excuses, the lint fails when
# the file has MORE, so a new real call in a listed file is not hidden); a row that matches no hit is itself a FAIL (a stale excuse).
# 6th column = CODE HASH, required when the code cap is > 0 (empty when 0): the first 12 hex of sha256 over the sorted sha256s of every code (K) hit's
# trimmed line text (a hit inside a backslash-continuation group: the whole JOINED command, so an argument edit on a continuation line is caught), so a code call swapped for another at the SAME count is RED ("code lines changed; re-pin with --counts after review"); a pure move of a line keeps it.
# --counts prints "file<TAB>tool<TAB>hits<TAB>code-line-hits<TAB>code-hash" for every allowlisted pair (how the count, code-cap and hash columns are filled).
# `<tool>.sh` as the FIRST WORD of a simple command (also `./gitleaks.sh`, `dir/gitleaks.sh`) is a call, not a file name; `gitleaks.tar.gz` there, or a `#` heredoc data line, is EXPECTED-MISS.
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
# TOKEN-LEVEL (blunt over clever): the tool name as a whole word ANYWHERE on ANY line, a comment included is a finding. A word is not glued to
# [A-Za-z0-9_-] before it, to [A-Za-z0-9_-] after it, nor part of a dotted file name (`.gitleaks.toml`, `gitleaks.toml`); an absolute path
# (`/opt/homebrew/bin/gitleaks`), a quote, `$(...)`, `command -v`, `xargs`, `find -exec`, `env -i`, `nice`, `sudo`, `bash -c '...'`, a variable
# assignment (`GL=gitleaks`) and a `for t in gitleaks ...` list all hit by that one rule. The only exemption: the occurrence is the argument of
# pinned-tool.sh (`pinned-tool.sh gitleaks`), which is stripped first. A false positive (echo text, a workflow install step) goes to the allowlist with a reason.
# The matching itself is the awk program below (RE built from TOOLS).
# bash 3.2 has no associative arrays: one ordered key list KEYS (the allowlist rows, file order) and parallel indexed arrays, one slot per row;
# idx KEY sets IDX to the row slot (rc 1 when KEY is no row). A repeated row reuses its slot, as a re-assigned map key did.
KEYS=(); okrow=(); cnt=(); kcap=(); khash=(); used=(); occ=(); kocc=(); chashv=(); IDX=
idx() { local i=0; IDX=; while [[ $i -lt ${#KEYS[@]} ]]; do if [[ "${KEYS[$i]}" == "$1" ]]; then IDX=$i; return 0; fi; i=$((i+1)); done; return 1; }
while IFS=$'\t' read -r f t r c cc hh _; do
  [[ -z "${f// }" || "$f" == \#* ]] && continue
  [[ -n "${t:-}" && -n "${r// }" ]] || { echo "pinned-tool-lint: allowlist row for '$f' has no tool or no reason (a reason is required)" >&2; exit 2; }
  if [[ -n "${c// }" ]]; then [[ "$c" =~ ^[0-9]+$ ]] || { echo "pinned-tool-lint: allowlist row '$f $t' has a count '$c' that is not an integer" >&2; exit 2; }; idx "$f|$t" || { IDX=${#KEYS[@]}; KEYS[$IDX]="$f|$t"; }; cnt[$IDX]=$c; fi
  if [[ -n "${cc// }" ]]; then [[ "$cc" =~ ^[0-9]+$ ]] || { echo "pinned-tool-lint: allowlist row '$f $t' has a code cap '$cc' that is not an integer" >&2; exit 2; }; { idx "$f|$t" && [[ -n "${cnt[$IDX]:-}" ]]; } || { echo "pinned-tool-lint: allowlist row '$f $t' has a code cap but no total count" >&2; exit 2; }; kcap[$IDX]=$cc; fi
  if [[ -n "${hh// }" ]]; then [[ "$hh" =~ ^[0-9a-f]{12}$ ]] || { echo "pinned-tool-lint: allowlist row '$f $t' has a code hash '$hh' that is not 12 hex chars" >&2; exit 2; }; idx "$f|$t" || { IDX=${#KEYS[@]}; KEYS[$IDX]="$f|$t"; }; khash[$IDX]=$hh; fi
  idx "$f|$t" || { IDX=${#KEYS[@]}; KEYS[$IDX]="$f|$t"; }; okrow[$IDX]=1; used[$IDX]=0; occ[$IDX]=0; kocc[$IDX]=0
done < "$allow"
# the files: tracked ones when ROOT is a git root, else every file (a planted tree); then by name, by directory, or by a shell/python shebang.
# The list is NUL-delimited end to end (git ls-files -z / find -print0: git quotes a non-ASCII or odd name otherwise and the file would be skipped);
# a name holding a newline or a tab cannot be told apart in the output rows and is refused (rc 2).
cd "$root" || exit 2
W=$(mktemp -d "${TMPDIR:-/tmp}/ptlint.XXXXXX") || exit 2; trap 'rm -rf "$W"' EXIT
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$(pwd -P)" ]]; then git ls-files -z > "$W/all.z" || { echo "pinned-tool-lint: git ls-files failed" >&2; exit 2; }
else find . -type f -not -path './.git/*' -print0 > "$W/all.z" || { echo "pinned-tool-lint: find failed" >&2; exit 2; }; fi
EXCL='^(scripts/tests/fixtures/|prod-new/)|^scripts/(pinned-tool|pinned-tool-lint|tests/pinned-tool-lint-selftest)\.sh$'
NAMED='(\.(sh|bash|py|mk)$)|(^|/)(Makefile|GNUmakefile)$|^\.githooks/|^(.*/)?(\.github|ci)/.*\.ya?ml$'
: > "$W/named.z"; : > "$W/rest.z"; nnamed=0; nrest=0; skipped=0; empty=0
while IFS= read -r -d '' p; do
  p="${p#./}"; [[ -n "$p" ]] || continue
  if [[ "$p" =~ $EXCL ]]; then continue; fi
  if [[ "$p" == *$'\n'* || "$p" == *$'\t'* ]]; then echo "pinned-tool-lint: a tracked file name holds a newline or a tab (refused: the result rows could not name it): $(printf '%q' "$p")" >&2; exit 2; fi
  if [[ ! -e "./$p" || -d "./$p" ]]; then skipped=$((skipped+1)); continue; fi   # deleted in the worktree (or a submodule dir): skipped on purpose, counted
  if [[ ! -f "./$p" || ! -r "./$p" ]]; then echo "pinned-tool-lint: $p is not a readable regular file (refusing to skip it silently)" >&2; exit 2; fi  #M:read
  if [[ ! -s "./$p" ]]; then empty=$((empty+1)); continue; fi   # nothing to scan in an empty file
  if [[ "$p" =~ $NAMED ]]; then printf '%s\0' "./$p" >> "$W/named.z"; nnamed=$((nnamed+1)); else printf '%s\0' "./$p" >> "$W/rest.z"; nrest=$((nrest+1)); fi
done < "$W/all.z"
# shebang pass over the rest: ONE awk, its status and the number of files it actually opened are checked (a silent skip is a hole)
: > "$W/shebang.z"; nshebang=0
if [[ $nrest -gt 0 ]]; then
  xargs -0 awk 'FNR==1 { f=substr(FILENAME,3); print "R\t" f; if ($0 ~ /^#!.*(sh|python)/) print "S\t" f; nextfile }' < "$W/rest.z" > "$W/sb.out" 2> "$W/sb.err" \
    || { echo "pinned-tool-lint: the shebang pass failed (xargs/awk non-zero): $(head -c 300 "$W/sb.err")" >&2; exit 2; }  #M:sbrc
  nread=$(grep -c '^R'$'\t' "$W/sb.out" || true)
  [[ "$nread" == "$nrest" ]] || { echo "pinned-tool-lint: the shebang pass read $nread of $nrest files (a file was skipped silently)" >&2; exit 2; }  #M:sbcnt
  while IFS=$'\t' read -r k f; do [[ "$k" == S ]] && { printf '%s\0' "./$f" >> "$W/shebang.z"; nshebang=$((nshebang+1)); }; done < "$W/sb.out"
fi
cat "$W/named.z" "$W/shebang.z" > "$W/files.z"; nfiles=$((nnamed+nshebang))
# awk: scan every physical line AND the backslash-joined logical line, print one row per tool found (original text, the quote-split-undone text,
# or a `uses:` owner/repo component). The #M:<rule> tags mark the single line the selftest mutates to prove each rule load-bearing.
PROG='
function filesuf(s,   o, e, c, pre) {   # `<tool>.<real file suffix>` is a file name; `gitleaks.detect`, `gitleaks.shx` are not
  o = ""
  while (match(s, "(" tools ")\\.(sh|py|toml|yaml|yml|json|md|txt|exe|tsv|tar)")) {
    e = RSTART + RLENGTH; c = substr(s, e, 1)
    if (c ~ /[A-Za-z0-9_]/) { o = o substr(s, 1, e - 1); s = substr(s, e); continue }
    pre = o substr(s, 1, RSTART - 1)
    if (substr(s, RSTART + RLENGTH - 3, 3) == ".sh" && pre ~ /(^|[;&|({`]|(^|[ \t])(then|do|else|if|while|until|!)[ \t])[ \t]*([^ \t;&|(){`]*\/)?$/) { o = pre substr(s, RSTART, RLENGTH); s = substr(s, e); continue }   # <tool>.sh as the first word of a command is a call
    o = pre "FILE."; s = substr(s, e)
  }
  return o s
}
function strip(s) {
  s = filesuf(s)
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
function found(l,   q, i, t, hit, out, re) {
  l = tolower(l)  #M:case
  q = strip(unq(l))  #M:qstrip
  l = strip(l)
  out = ""
  if (l !~ any && q !~ any) return out
  for (i = 1; i <= nt; i++) {
    t = T[i]; re = "(^|[^A-Za-z0-9_.-])" t "([^A-Za-z0-9_-]|$)"  #M:re
    hit = (l ~ re) || (q ~ re)
    if (usesrule(l, t)) hit = 1  #M:uses
    if (hit) out = out " " t
  }
  return out
}
# BLUNT AND FAIL-CLOSED: no model of shell comment/continuation rules. Every PHYSICAL line is scanned on its own AND the backslash-joined logical
# line is scanned too (raw on both: NO comment stripping anywhere, a quoted ` # ` cannot hide a call); a tool found in EITHER form is a finding, and a comment decision on one form
# never suppresses a hit in the other. A hit is reported once per tool per logical line: at the physical line where the name appears, else
# (a name split by backslash-newline, seen only joined) at the logical line first physical line.
function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
function phys(n, l,   k, m, A) {
  m = split(found(l), A, " ")
  for (k = 1; k <= m; k++) { P[A[k]] = 1; R[++nr] = fname "\t" n "\t" A[k] "\t" (l ~ /^[[:space:]]*#/ ? "C" : "K") }   # C = the PHYSICAL line is a comment line, K = code
}
# a group of physical lines (a backslash continuation) is ONE logical command: its hits carry the JOINED text (every physical line trimmed, one space between) as hash input, so an edit
# of an argument on a continuation line changes the code hash; a lone line carries its own trimmed text. The hash input is the LAST field (it may hold a tab).
function flush(   k, g) {
  g = trim(RAW[1])
  for (k = 2; k <= nl; k++) g = g " " trim(RAW[k])  #M:group
  for (k = 1; k <= nr; k++) print R[k] "\t" g
  nr = 0
}
function joined(   j, k, m, A, suf) {
  if (nl < 2) return
  suf = ""
  for (j = nl; j >= 1; j--) {   # the suffix starting at every physical line of the group, NO comment stripping, NO leading-# early return
    suf = L[j] suf
    m = split(found(suf), A, " ")  #M:joinedscan
    for (k = 1; k <= m; k++) if (!(A[k] in P) && !(A[k] in J)) { J[A[k]] = 1; R[++nr] = fname "\t" (start + j - 1) "\t" A[k] "\t" (L[j] ~ /^[[:space:]]*#/ ? "C" : "K") }   # the LAST physical line the name starts on, once per tool per group
  }
}
BEGIN { nt = split(tools, T, "|"); any = tools }
FNR == 1 { if (cont) { joined(); flush() } cont = 0; nl = 0; fname = substr(FILENAME, 3); print fname "\tREAD\t" }
{
  l = $0
  if (!cont) { start = FNR; nl = 0; nr = 0; delete P; delete J; delete L; delete RAW }
  nl++; RAW[nl] = l
  phys(FNR, l)  #M:phys
  if (l ~ /\\$/) { L[nl] = substr(l, 1, length(l) - 1); cont = 1; next }
  L[nl] = l; cont = 0
  joined()  #M:joined
  flush()
}
END { if (cont) { joined(); flush() } }
'
bad=0; scanned=0
# code hash of a row: sha256 of every code hit's hash input (the trimmed line, or the whole joined logical command inside a continuation group), sorted, hashed again, first 12 hex; a pure move
# keeps it, any edit of a code line (or of an argument on its continuation lines) changes it. ALL rows are hashed in ONE python3 process (a shasum fork per hit was the slow part): kin.tsv holds "row<TAB>input".
chash() { printf '%s' "${chashv[$1]:-}"; }   # $1 = the row slot
# ONE awk over every scanned file (a per-file spawn is the slow part); a continuation never crosses a file (FNR == 1 flushes it)
if [[ $nfiles -gt 0 ]]; then
  xargs -0 awk -v tools="$TOOLS" "$PROG" < "$W/files.z" > "$W/hits.out" 2> "$W/hits.err" || { echo "pinned-tool-lint: the scan failed (xargs/awk non-zero): $(head -c 300 "$W/hits.err")" >&2; exit 2; }  #M:rc
fi
while IFS=$'\t' read -r f n t kd txt; do
  [[ -n "$n" ]] || continue
  if [[ "$n" == READ ]]; then scanned=$((scanned+1)); continue; fi
  k="$f|$t"
  if idx "$k" && [[ -n "${okrow[$IDX]:-}" ]]; then used[$IDX]=1; occ[$IDX]=$(( ${occ[$IDX]} + 1 )); if [[ "$kd" == K ]]; then kocc[$IDX]=$(( ${kocc[$IDX]} + 1 )); [[ -n "${kcap[$IDX]:-}" && "${kcap[$IDX]}" -gt 0 ]] && printf '%s\t%s\n' "$k" "$txt" >> "$W/kin.tsv"; fi; continue; fi
  echo "pinned-tool-lint: RED: $f:$n names $t outside pinned-tool.sh (a bare call runs the version on PATH, not the CI pin): resolve it with scripts/pinned-tool.sh $t, or explain it in benchmarks/pinned-tool-allow.tsv" >&2; bad=$((bad+1))
done < <([[ -s "$W/hits.out" ]] && cat "$W/hits.out")
[[ $scanned -eq $nfiles ]] || { echo "pinned-tool-lint: the scan read $scanned of $nfiles files (a file was skipped silently)" >&2; exit 2; }  #M:cnt
if [[ -s "$W/kin.tsv" ]]; then
  # the hasher writes a file (a process substitution's status never reaches an `||` guard): check its rc and one line per distinct row, then read it
  python3 -I -B -c '
import sys, hashlib
d = {}
for ln in sys.stdin.buffer.read().split(b"\n"):
    if not ln: continue
    k, _, t = ln.partition(b"\t")
    d.setdefault(k, []).append(hashlib.sha256(t).hexdigest())
for k, v in d.items():
    print(k.decode("utf-8", "surrogateescape") + "\t" + hashlib.sha256("".join(x + "\n" for x in sorted(v)).encode()).hexdigest()[:12])
' < "$W/kin.tsv" > "$W/chash.out" || { echo "pinned-tool-lint: the hashing pass failed" >&2; exit 2; }  #M:hashrc
  want=$(cut -f1 "$W/kin.tsv" | sort -u | wc -l | tr -d ' '); got=$(wc -l < "$W/chash.out" | tr -d ' ')
  [[ "$got" == "$want" ]] || { echo "pinned-tool-lint: the hashing pass failed (produced $got of $want row hashes)" >&2; exit 2; }  #M:hashcnt
  while IFS=$'\t' read -r k h; do if idx "$k"; then chashv[$IDX]="$h"; fi; done < "$W/chash.out"
fi
[[ $skipped -eq 0 ]] || echo "pinned-tool-lint: note: $skipped listed path(s) are not in the worktree (deleted/submodule), skipped" >&2
for ((k = 0; k < ${#KEYS[@]}; k++)); do
  kn="${KEYS[$k]}"
  [[ "${used[$k]}" == 1 ]] || { echo "pinned-tool-lint: RED: stale allowlist row ${kn/|/ } matches no occurrence (drop it)" >&2; bad=$((bad+1)); continue; }
  if [[ -n "${cnt[$k]:-}" ]] && [[ ${occ[$k]} -gt ${cnt[$k]} ]]; then  #M:count
    echo "pinned-tool-lint: RED: ${kn/|/ } has ${occ[$k]} occurrences, its allowlist row excuses ${cnt[$k]} (a new call in a listed file is not covered: resolve it with scripts/pinned-tool.sh, or raise the count with a reason)" >&2; bad=$((bad+1))
  fi
  if [[ -n "${kcap[$k]:-}" ]] && [[ ${kocc[$k]} -gt ${kcap[$k]} ]]; then  #M:codecap
    echo "pinned-tool-lint: RED: ${kn/|/ } has ${kocc[$k]} CODE-line hits, row excuses ${kcap[$k]} (a hit on a non-comment line is a real call, a comment mention cannot pay for it: resolve it with scripts/pinned-tool.sh, or raise the code cap with a reason)" >&2; bad=$((bad+1))
  fi
  if [[ -n "${kcap[$k]:-}" && ${kcap[$k]} -gt 0 && "$(chash "$k")" != "${khash[$k]:-}" ]]; then  #M:hash
    echo "pinned-tool-lint: RED: ${kn/|/ } code lines changed; re-pin with --counts after review (hash $(chash "$k"), row pins ${khash[$k]:-none})" >&2; bad=$((bad+1))
  fi
done
if [[ $showcounts == 1 ]]; then for ((k = 0; k < ${#KEYS[@]}; k++)); do kn="${KEYS[$k]}"; printf '%s\t%s\t%s\t%s\t%s\n' "${kn%%|*}" "${kn##*|}" "${occ[$k]}" "${kocc[$k]}" "$([[ ${kocc[$k]} -gt 0 ]] && chash "$k")"; done | LC_ALL=C sort; fi
[[ $scanned -gt 0 ]] || { echo "pinned-tool-lint: FAIL: no file scanned under $root (a check of nothing)" >&2; exit 2; }
if [[ $bad -gt 0 ]]; then echo "pinned-tool-lint: $bad unexplained over $scanned files" >&2; exit 1; fi
echo "ok pinned-tool-lint: $scanned files, 0 unexplained occurrences of $TOOLS"
