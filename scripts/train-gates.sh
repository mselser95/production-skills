#!/usr/bin/env bash
# train-gates.sh BASE HEAD [--only g1,g2] -- the cheap per-merge gate set for a local landing train.
#
# Why: two trial merges missed shellcheck warnings (a branch added 56 `-S warning` findings that CI `make lint` rejects).
# A train merges many branches; each merge needs a gate that is seconds, not the full lint. Gates, in order:
#   counts      python3 -I -B scripts/counts.py --check
#   registries  _shared/probes/check-registries.sh
#   weights     python3 -I -B scripts/time-budget-check.py --weights
#   baseline    scripts/mutation-baseline.sh --touched over the recorded rows (runs no suite) + a duplicate-row check on
#               benchmarks/mutation-baseline.md (mutation-baseline.sh has no duplicate mode of its own)
#   lint        the CI-PINNED shellcheck (version read from .github/workflows/pr.yaml `ver=vX.Y.Z`), `-x -S warning`
#               (what scripts/lint-parallel.sh runs), ONE FILE PER CALL, over the .sh files changed in BASE..HEAD
#
# The pinned binary is looked up in $TRAIN_SHELLCHECK, then `shellcheck` on PATH, then
# $HOME/.cache/production-skills/shellcheck-<ver>/shellcheck; the first whose `--version` is the pin wins. NONE falls back to
# another version: a 0.11 that is clean says nothing about 0.10, so the gate FAILS loudly and prints how to get the pin.
#
# `--shellcheck-unpinned PATH` is the ONLY opt-in to another version (CI pins just linux x86_64, so a macOS arm64 host cannot get
# the pin): it runs PATH at the same `-x -S warning`, the gate line then reads `ok|FAIL ... (UNPINNED shellcheck X.Y.Z, CI uses
# vP)` and the summary ends with a WARN that the result is not CI-equivalent. No env var or implicit fallback exists.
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

pin_version() { sed -n 's/^[[:space:]]*ver=v\{0,1\}\([0-9][0-9.]*\)[[:space:]]*$/\1/p' .github/workflows/pr.yaml 2>/dev/null | head -1; }

unpinned_version() { "$UNPIN" --version 2>/dev/null | sed -n 's/^version: //p'; }
unpinned_tag() { [[ -z "$UNPIN" ]] || printf ' (UNPINNED shellcheck %s, CI uses v%s)' "$(unpinned_version)" "$(pin_version)"; }

gate_counts() { python3 -I -B scripts/counts.py --check; }
gate_registries() { bash _shared/probes/check-registries.sh; }
gate_weights() { python3 -I -B scripts/time-budget-check.py --weights; }
gate_baseline() {
  local t rc=0
  t="$(mktemp)"
  awk -F'|' '/^\| `.*-selftest\.sh` \|/ { s=$2; c=$3; gsub(/[ `]/,"",s); gsub(/ /,"",c); print s "\t" c }' benchmarks/mutation-baseline.md > "$t"
  local dups
  dups="$(cut -f1 "$t" | sort | uniq -d)"
  if [[ -n "$dups" ]]; then echo "duplicate rows in benchmarks/mutation-baseline.md:"; echo "$dups"; rc=1; fi
  bash scripts/mutation-baseline.sh --touched "$t" || rc=1
  rm -f "$t"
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
  case "$g" in counts|registries|weights|baseline|shellcheck) ;; *) echo "train-gates: unknown gate '$g'" >&2; exit 2 ;; esac
  log="$(mktemp)"; start=$SECONDS
  "gate_$g" > "$log" 2>&1; rc=$?
  el=$((SECONDS - start))
  tag=""; [[ $g != shellcheck ]] || tag="$(unpinned_tag)"
  if [[ $rc -eq 0 ]]; then printf 'ok   %-10s %ss%s\n' "$g" "$el" "$tag"; [[ $g != shellcheck ]] || sed 's/^/     /' "$log"
  else printf 'FAIL %-10s %ss%s\n' "$g" "$el" "$tag"; tail -n 40 "$log" | sed 's/^/     /'; fails=$((fails + 1)); fi
  rm -f "$log"
done
warn() { [[ -z "$UNPIN" ]] || echo "WARN: shellcheck ran UNPINNED ($(unpinned_version), CI uses v$(pin_version)): this result is NOT CI-equivalent"; }
[[ $fails -eq 0 ]] || { echo "train-gates: $fails gate(s) FAILED"; warn; exit 1; }
echo "train-gates: all ok"
warn
