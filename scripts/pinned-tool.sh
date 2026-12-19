#!/usr/bin/env bash
# pinned-tool.sh -- resolve the PINNED binary of an external scanner or linter, or fail loudly. Never another version.
#   pinned-tool.sh <gitleaks|actionlint|shellcheck>     prints the absolute path of a binary at the CI pin
#   exit 0 found | 2 a binary exists but none at the pin (stderr: pin, what was found, how to get it) | 3 none at all | 64 usage
# Why: a selftest gave different verdicts with brew gitleaks 8.30.1 and the CI-pinned 8.21.2 (8.30.1 decodes base64 by default and has a
# broader generic-api-key rule): mutants survived locally and an author saw a false green. A suite that runs whatever version is on PATH is
# non-deterministic. Callers: PATH=... is NOT searched blindly -- every candidate's version is read and compared to the pin.
# Pin source: benchmarks/tool-pins.tsv (gitleaks, actionlint, shellcheck rows, kept in step with the code by tool-pins-check.py).
# Candidates in order: $GITLEAKS / $ACTIONLINT / $SHELLCHECK (an explicit override must itself be at the pin), then every directory of
# PATH, then $(go env GOPATH)/bin, then $PINNED_TOOLS_DIR. The first one AT the pin wins; a lower or higher version is never used.
# Enforced by scripts/pinned-tool-lint.sh (a bare-name call elsewhere is RED unless benchmarks/pinned-tool-allow.tsv explains it).
# provenance: candidate (ttl 2027-06-30) -- pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tool="${1:-}"
case "$tool" in gitleaks|actionlint|shellcheck) ;; *) echo "pinned-tool: usage: pinned-tool.sh <gitleaks|actionlint|shellcheck>" >&2; exit 64 ;; esac
want=$(awk -F'\t' -v t="$tool" '$0 !~ /^#/ && $1 == t { print $2; exit }' "$root/benchmarks/tool-pins.tsv")
[[ "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "pinned-tool: FAIL: no (or a malformed) $tool row in benchmarks/tool-pins.tsv (no pin to resolve against)" >&2; exit 2; }
semver() { sed -n 's/^v\{0,1\}\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p' | head -n1; }
version_of() { # version_of <bin> -> bare x.y.z or empty
  local v=""
  case "$tool" in
    gitleaks)   v=$("$1" version 2>/dev/null | head -n1 | semver) ;;
    actionlint) v=$("$1" -version 2>/dev/null | head -n1 | semver) ;;
    shellcheck) v=$("$1" --version 2>/dev/null | sed -n 's/^version: //p' | head -n1 | semver) ;;
  esac
  # a `go install` build carries no ldflags version (gitleaks prints "version is set by build process"): its module version is in the build info
  if [[ -z "$v" && "$tool" != shellcheck ]] && command -v go >/dev/null 2>&1; then
    v=$(go version -m "$1" 2>/dev/null | awk '$1 == "mod" && $2 ~ /(gitleaks|actionlint)/ { print $3; exit }' | semver)
  fi
  printf '%s\n' "$v"
}
hint() {
  case "$tool" in
    gitleaks)   echo "download the release archive gitleaks_${want}_<os>_<arch> from github.com/gitleaks/gitleaks/releases/tag/v$want (CI verifies its sha256), or: go install github.com/gitleaks/gitleaks/v8@v$want" ;;
    actionlint) echo "go install github.com/rhysd/actionlint/cmd/actionlint@v$want" ;;
    shellcheck) echo "download shellcheck-v$want from github.com/koalaman/shellcheck/releases/tag/v$want" ;;
  esac
}
upper=$(printf '%s' "$tool" | tr '[:lower:]' '[:upper:]')
override="${!upper:-}"
seen=""; found=""; none=1
consider() { # consider <path>: sets $found when at the pin; records what was seen otherwise
  local p="$1" got
  [[ "$p" == /* && -f "$p" && -x "$p" ]] || return 1   # absolute only: a relative PATH entry (`.`, empty) is cwd, never a pin
  none=0; got=$(version_of "$p")
  [[ "$seen" == *"$p reports"* ]] && return 1
  if [[ -n "$got" && -n "$want" && "$got" == "$want" ]]; then found="$p"; return 0; fi
  seen="$seen"$'\n'"  $p reports ${got:-no version}"; return 1
}
if [[ -n "$override" ]]; then
  consider "$override" || { echo "pinned-tool: FAIL: \$$upper=$override is not $tool $want (the CI pin).${seen}" >&2; echo "  get the pin: $(hint)" >&2; exit 2; }
else
  IFS=: read -r -a dirs <<< "$PATH"
  gp=$(go env GOPATH 2>/dev/null || true); [[ -n "$gp" ]] && dirs+=("$gp/bin")
  [[ -n "${PINNED_TOOLS_DIR:-}" ]] && dirs+=("$PINNED_TOOLS_DIR")
  for d in "${dirs[@]}"; do [[ -n "$d" ]] || continue; consider "$d/$tool" && break; done
fi
if [[ -n "$found" ]]; then printf '%s\n' "$found"; exit 0; fi
if [[ $none -eq 1 ]]; then echo "pinned-tool: $tool $want (the CI pin, benchmarks/tool-pins.tsv) was not found on PATH or in GOPATH/bin." >&2; echo "  get it: $(hint); or point \$$upper (or \$PINNED_TOOLS_DIR) at it" >&2; exit 3; fi
echo "pinned-tool: FAIL: no $tool at the CI pin $want; a different version is never used. Found:${seen}" >&2
echo "  get it: $(hint); then point \$$upper (or \$PINNED_TOOLS_DIR) at it" >&2
exit 2
