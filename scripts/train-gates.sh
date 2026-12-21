#!/usr/bin/env bash
# train-gates.sh BASE HEAD [--only g1,g2] -- the cheap per-merge gate set for a local landing train.
#
# Why: two trial merges missed shellcheck warnings (a branch added 56 `-S warning` findings that CI `make lint` rejects).
# A train merges many branches; each merge needs a gate that is seconds, not the full lint. Gates, in order:
#   counts      python3 -I -B scripts/counts.py --check
#   registries  _shared/probes/check-registries.sh
#   weights     python3 -I -B scripts/time-budget-check.py --weights
#   baseline    benchmarks/mutation-baseline.md at BASE vs HEAD, keyed by the suite name as written: FAIL on a removed row, a
#               DECREASED count, a suite in two rows, or a table with 0 parseable rows at either end; increases/additions are info
#   lint        the CI-PINNED shellcheck (version read from .github/workflows/pr.yaml `ver=vX.Y.Z`), `-x -S warning`
#               (what scripts/lint-parallel.sh runs), ONE FILE PER CALL, over the .sh files changed in BASE..HEAD
#
#   preflight   NOT in the default set (train.sh runs it ONCE, at the END, via --only preflight): `scripts/land-lock.sh
#               --refresh-only` of the tree, i.e. the very stale-suite list and run-suite refresh `land-lock.sh --refresh` runs
#               before a push, with no lock, no merge and no push. Per merge the cheap gates above are enough; this one runs every
#               suite the guard would demand at the final tip (bash4-scan, shell-diff, pinned-tool-lint ... the train's gates never ran).
#               A tree without scripts/land-lock.sh prints that and is ok (nothing to run); one that has it WITHOUT --refresh-only FAILs.
#
# The pinned binary is looked up in $TRAIN_SHELLCHECK, then `shellcheck` on PATH, then
# $HOME/.cache/production-skills/shellcheck-<ver>/shellcheck; the first whose `--version` is the pin wins. NONE falls back to
# another version: a 0.11 that is clean says nothing about 0.10, so the gate FAILS loudly and prints how to get the pin.
#
# `--shellcheck-unpinned PATH` is the ONLY opt-in to another version (CI pins just linux x86_64, so a macOS arm64 host cannot get
# the pin): it runs PATH at the same `-x -S warning`, the gate line then reads `ok|FAIL ... (UNPINNED shellcheck X.Y.Z, CI uses
# vP)` and the summary ends with a WARN that the result is not CI-equivalent. No env var or implicit fallback exists.
#
# Before any gate: (1) scripts/host-deps-check.sh, if the tree has it, runs NON-strict and its MISSING / WRONG-VERSION rows print as a
# "host:" preamble (absent: one line says so); it never changes the exit code. (2) The gates read the WORKING TREE, so the checkout
# must be HEAD: `git rev-parse HEAD` must equal `git rev-parse HEAD_ARG^{commit}` and the .sh files BASE..HEAD changed must be clean
# in `git status --porcelain`, else FAIL at once with "run train-gates in a checkout of <HEAD>" (exit 1).
#
# Output: one line per gate, `ok|FAIL <gate> <N>s`; failing gates print their last lines. Exit 1 if any gate failed, 2 on usage.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
[[ $# -ge 2 ]] || { echo "usage: train-gates.sh BASE HEAD [--only counts,registries,weights,baseline,shellcheck] [--shellcheck-unpinned PATH]" >&2; exit 2; }
BASE="$1"; HEAD_REF="$2"; shift 2
only="counts,registries,weights,baseline,shellcheck"
UNPIN=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --only) only="${2:-}"; shift 2 ;;
    --shellcheck-unpinned) UNPIN="${2:-}"; [[ -n "$UNPIN" ]] || { echo "train-gates: --shellcheck-unpinned needs a PATH" >&2; exit 2; }; shift 2 ;;
    *) echo "train-gates: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
git rev-parse --verify -q "$BASE^{commit}" >/dev/null && git rev-parse --verify -q "$HEAD_REF^{commit}" >/dev/null \
  || { echo "train-gates: BASE or HEAD is not a commit" >&2; exit 2; }

host_preamble() {
  local hd="scripts/host-deps-check.sh" out
  if [[ ! -f "$hd" ]]; then echo "host: $hd is absent in this tree: host dependencies not checked"; return 0; fi
  out="$(bash "$hd" 2>&1 || true)"
  echo "host: $hd (non-strict)"
  printf '%s\n' "$out" | grep -E '^(MISSING|WRONG-VERSION)' | sed 's/^/host: /' || true
  return 0
}
host_preamble

check_checkout() {
  local want have dirty files
  want="$(git rev-parse "$HEAD_REF^{commit}")"; have="$(git rev-parse HEAD)"
  if [[ "$want" != "$have" ]]; then
    echo "FAIL checkout: run train-gates in a checkout of $HEAD_REF (this checkout is at ${have:0:12}, $HEAD_REF is ${want:0:12})"; return 1
  fi
  files="$(git diff --name-only --diff-filter=d "$BASE" "$HEAD_REF" -- '*.sh')"
  [[ -n "$files" ]] || return 0
  dirty="$(printf '%s\n' "$files" | xargs git status --porcelain -- 2>/dev/null)"
  if [[ -n "$dirty" ]]; then
    echo "FAIL checkout: run train-gates in a checkout of $HEAD_REF (the working tree differs from it for files the gate lints:)"
    printf '%s\n' "$dirty" | head -n 10 | sed 's/^/     /'; return 1
  fi
}
check_checkout || exit 1

pin_version() { sed -n 's/^[[:space:]]*ver=v\{0,1\}\([0-9][0-9.]*\)[[:space:]]*$/\1/p' .github/workflows/pr.yaml 2>/dev/null | head -1; }

unpinned_version() { "$UNPIN" --version 2>/dev/null | sed -n 's/^version: //p'; }
unpinned_tag() { [[ -z "$UNPIN" ]] || printf ' (UNPINNED shellcheck %s, CI uses v%s)' "$(unpinned_version)" "$(pin_version)"; }

gate_counts() { python3 -I -B scripts/counts.py --check; }
gate_registries() { bash _shared/probes/check-registries.sh; }
gate_weights() { python3 -I -B scripts/time-budget-check.py --weights; }
gate_baseline() {
  # Blunt and self-contained: BASE's table against HEAD's, keyed by the suite name exactly as the table writes it.
  # FAIL: a BASE row gone, a count that fell, a suite in two rows, or a table that yields 0 rows at BASE or HEAD.
  local d rc=0 f="benchmarks/mutation-baseline.md"
  d="$(mktemp -d "${TMPDIR:-/tmp}/train-gates.XXXXXX")"
  git show "$BASE:$f" 2>/dev/null | baseline_rows > "$d/base"
  git show "$HEAD_REF:$f" 2>/dev/null | baseline_rows > "$d/head"
  local nb nh
  nb="$(wc -l < "$d/base" | tr -d ' ')"; nh="$(wc -l < "$d/head" | tr -d ' ')"
  if [[ "$nb" -eq 0 ]]; then echo "$f at $BASE yields 0 parseable rows: nothing to judge"; rc=1; fi
  if [[ "$nh" -eq 0 ]]; then echo "$f at $HEAD_REF yields 0 parseable rows: nothing to judge"; rc=1; fi
  if [[ $rc -eq 0 ]]; then
    local dups
    dups="$(cut -f1 "$d/head" | sort | uniq -d)"
    if [[ -n "$dups" ]]; then echo "duplicate rows in $f:"; echo "$dups"; rc=1; fi
    awk -F'\t' -v B="$BASE" '
      NR==FNR { if (!($1 in bc)) bc[$1]=$2; next }
      { if (!($1 in hc)) hc[$1]=$2; order[++n]=$1 }
      END {
        bad=0
        for (k in bc) {
          if (!(k in hc)) { printf "FAIL row removed: %s (was %s)\n", k, bc[k]; bad=1 }
          else if (hc[k]+0 < bc[k]+0) { printf "FAIL count decreased: %s %s -> %s\n", k, bc[k], hc[k]; bad=1 }
          else if (hc[k]+0 > bc[k]+0) { printf "info increased: %s %s -> %s\n", k, bc[k], hc[k] }
        }
        for (i=1;i<=n;i++) if (!(order[i] in bc)) { printf "info added: %s = %s\n", order[i], hc[order[i]]; delete order[i] }
        exit bad
      }' "$d/base" "$d/head" || rc=1
  fi
  rm -rf "$d"
  return $rc
}
baseline_rows() { awk -F'|' '/^\| `[^`]+` \| [0-9]+ \|[ ]*$/ { s=$2; c=$3; gsub(/^ +`|` +$/,"",s); gsub(/ /,"",c); print s "\t" c }'; }
gate_preflight() {
  local ll="scripts/land-lock.sh" out rc
  if [[ ! -f "$ll" ]]; then echo "$ll is absent in this tree: the landing preflight was NOT run"; return 0; fi
  grep -q -- '--refresh-only' "$ll" || { echo "$ll has no --refresh-only: the landing preflight cannot run"; return 1; }
  out="$(mktemp "${TMPDIR:-/tmp}/train-gates-pf.XXXXXX")"
  bash "$ll" --refresh-only > "$out" 2>&1; rc=$?   # MUT:preflightcall
  if [[ $rc -ne 0 ]]; then
    grep -E 'land-lock: (REFUSED|preflight refresh)' "$out" | tail -n 3
    grep -E 'FAIL' "$out" | tail -n 30
  else grep -E 'land-lock: preflight' "$out" | tail -n 1; fi
  rm -f "$out"
  return $rc
}
gate_shellcheck() {
  local ver bin="" c v
  ver="$(pin_version)"
  [[ -n "$ver" ]] || { echo "cannot read the shellcheck pin (ver=...) from .github/workflows/pr.yaml"; return 1; }
  if [[ -n "$UNPIN" ]]; then
    [[ -x "$UNPIN" ]] || { echo "--shellcheck-unpinned: '$UNPIN' is not an executable"; return 1; }
    bin="$UNPIN"; ver="$(unpinned_version)"
  else
  for c in "${TRAIN_SHELLCHECK:-}" "$(command -v shellcheck || true)" "$HOME/.cache/production-skills/shellcheck-v$ver/shellcheck"; do
    [[ -n "$c" && -x "$c" ]] || continue
    v="$("$c" --version 2>/dev/null | sed -n 's/^version: //p')"
    [[ "$v" == "$ver" ]] && { bin="$c"; break; }
  done
  fi
  if [[ -z "$bin" ]]; then
    echo "shellcheck $ver (the CI pin, .github/workflows/pr.yaml) not found; found: $(command -v shellcheck >/dev/null && shellcheck --version | sed -n 's/^version: //p' || echo none). NOT falling back to another version."
    echo "get it: curl -fsSL https://github.com/koalaman/shellcheck/releases/download/v$ver/shellcheck-v$ver.<darwin|linux>.<aarch64|x86_64>.tar.xz | tar -xJ -C /tmp/sc"
    echo "        then install -D /tmp/sc/shellcheck-v$ver/shellcheck \$HOME/.cache/production-skills/shellcheck-v$ver/shellcheck (or export TRAIN_SHELLCHECK=<path>)"
    return 1
  fi
  local f n=0 rc=0
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    n=$((n + 1))
    "$bin" -x -S warning "$f" || rc=1
  done < <(git diff --name-only --diff-filter=d "$BASE" "$HEAD_REF" -- '*.sh')
  echo "shellcheck $ver: $n changed .sh file(s)"
  return $rc
}

fails=0
IFS=, read -r -a gates <<< "$only"
for g in "${gates[@]}"; do
  case "$g" in counts|registries|weights|baseline|shellcheck|preflight) ;; *) echo "train-gates: unknown gate '$g'" >&2; exit 2 ;; esac
  log="$(mktemp "${TMPDIR:-/tmp}/train-gates-log.XXXXXX")"; start=$SECONDS
  "gate_$g" > "$log" 2>&1; rc=$?
  el=$((SECONDS - start))
  tag=""; [[ $g != shellcheck ]] || tag="$(unpinned_tag)"
  if [[ $rc -eq 0 ]]; then printf 'ok   %-10s %ss%s\n' "$g" "$el" "$tag"; [[ $g != shellcheck && $g != baseline ]] || sed 's/^/     /' "$log"
  else printf 'FAIL %-10s %ss%s\n' "$g" "$el" "$tag"; tail -n 40 "$log" | sed 's/^/     /'; fails=$((fails + 1)); fi
  rm -f "$log"
done
warn() { [[ -z "$UNPIN" ]] || echo "WARN: shellcheck ran UNPINNED ($(unpinned_version), CI uses v$(pin_version)): this result is NOT CI-equivalent"; }
[[ $fails -eq 0 ]] || { echo "train-gates: $fails gate(s) FAILED"; warn; exit 1; }
echo "train-gates: all ok"
warn
