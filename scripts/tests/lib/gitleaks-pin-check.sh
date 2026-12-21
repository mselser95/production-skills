#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# gitleaks-pin-check.sh -- sourced (never run) by scripts/tests/lib/artifact-secret-scan-base.sh, so EVERY artifact-secret-scan*-selftest.sh runs it before anything else.
# The scanner suites are calibrated against the repo's pinned gitleaks (benchmarks/tool-pins.tsv, first gitleaks row); another version on PATH changes finding counts and
# makes a mutation "not bite", so a wrong or unknown version is exit 2 here, never a quiet run. Needs ROOT and GL (the resolved gitleaks) set by the caller.
_glpin_pin="$(awk -F'\t' '$1=="gitleaks" {print $2; exit}' "$ROOT/benchmarks/tool-pins.tsv" 2>/dev/null)"
[[ -n "$_glpin_pin" ]] || { echo "gitleaks pin not found in $ROOT/benchmarks/tool-pins.tsv (see fetch-pinned)" >&2; exit 2; }
# the module version when Go can read it from the binary, else what the tool says of itself
_glpin_ver="$(go version -m "$GL" 2>/dev/null | awk '$1=="mod" && $2 ~ /gitleaks/ {sub(/^v/,"",$3); print $3; exit}')"
[[ -n "$_glpin_ver" ]] || _glpin_ver="$("$GL" version 2>/dev/null | head -n 1 | tr -d '[:space:]' | sed 's/^v//')"
if [[ -z "$_glpin_ver" ]]; then
  echo "cannot determine the gitleaks version at $GL; this suite needs $_glpin_pin (see fetch-pinned)" >&2; exit 2
fi
if [[ "$_glpin_ver" != "$_glpin_pin" ]]; then
  echo "wrong gitleaks $_glpin_ver at $GL; this suite needs $_glpin_pin (see fetch-pinned)" >&2; exit 2
fi
unset _glpin_pin _glpin_ver
