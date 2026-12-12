#!/usr/bin/env bash
# actions-pinned-fitness.sh -- FAIL on any workflow `uses:` that is not pinned
# to an immutable reference.
#
# WHY. A tag or branch (`actions/checkout@v4`, `@main`) is a mutable pointer:
# whoever controls the upstream repo, or whoever compromises it, can move it
# and the new code runs in this repo's CI with its token and secrets. A full
# 40-hex commit SHA cannot be moved. GitHub's security-hardening guide names
# the SHA as the only immutable way to reference an action; OpenSSF Scorecard's
# Pinned-Dependencies check scores the same thing. See
# notes/fronts/security-actions-pinning.md in the production-skills repo.
#
# ALLOWED: `owner/repo[/path]@<40 lowercase hex>`, a local `./path` action, and
# `docker://image@sha256:<64 hex>`. Everything else is a finding: a tag, a
# branch, a 39- or 41-hex string, an upper-case SHA, a docker image by tag.
#
# HONEST SCOPE: a line-oriented text pass over `uses:` keys, not a YAML parse.
# It does not verify that a SHA exists or belongs to the tag in its comment.
# A scan that finds no workflow file, or no `uses:` at all, FAILS: a scan of
# nothing is not a clean scan.
#
#   actions-pinned-fitness.sh              scan .github/workflows/*.y*ml
#   actions-pinned-fitness.sh dir [...]    scan *.y*ml under those dirs
set -euo pipefail

dirs=("$@")
[[ ${#dirs[@]} -gt 0 ]] || dirs=(.github/workflows)

files=()
for d in "${dirs[@]}"; do
  [[ -d "$d" ]] || continue
  for f in "$d"/*.yaml "$d"/*.yml; do
    [[ -f "$f" ]] && files+=("$f")
  done
done
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'actions-pinned-fitness: no workflow files under %s -- a scan of nothing is not a clean scan.\n' "${dirs[*]}" >&2
  exit 1
fi

out=$(awk '
  /^[[:space:]]*#/ { next }
  /^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/ {
    n++
    v = $0
    sub(/^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/, "", v)
    sub(/[[:space:]]+#.*$/, "", v)
    sub(/[[:space:]]+$/, "", v)
    gsub(/^["\047]|["\047]$/, "", v)
    ok = 0
    if (v ~ /^\.\.?\//) ok = 1
    else if (v ~ /^docker:\/\/.+@sha256:[0-9a-f]+$/ && v ~ /@sha256:[0-9a-f]{64}$/) ok = 1
    else if (v ~ /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.\/-]+@[0-9a-f]{40}$/) ok = 1
    if (!ok) { printf "UNPINNED %s:%d  uses: %s\n", FILENAME, FNR, v; bad++ }
  }
  END { printf "COUNT %d %d\n", n + 0, bad + 0 }
' ${files[@]+"${files[@]}"})

count_line=$(printf '%s\n' "$out" | grep '^COUNT ' || true)
uses=$(printf '%s' "$count_line" | cut -d' ' -f2)
bad=$(printf '%s' "$count_line" | cut -d' ' -f3)
printf '%s\n' "$out" | grep -v '^COUNT ' >&2 || true

if [[ -z "$uses" || "$uses" -eq 0 ]]; then
  printf 'actions-pinned-fitness: no uses: line found in %d workflow file(s) -- a scan of nothing is not a clean scan.\n' "${#files[@]}" >&2
  exit 1
fi
if [[ "$bad" -gt 0 ]]; then
  printf 'actions-pinned-fitness: FAIL -- %d of %d uses: not pinned to a 40-hex commit SHA.\n' "$bad" "$uses" >&2
  exit 1
fi
printf 'actions-pinned-fitness: clean -- %d uses: in %d workflow file(s), all pinned.\n' "$uses" "${#files[@]}"
