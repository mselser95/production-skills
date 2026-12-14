#!/usr/bin/env bash
# plans.sh <runs.json> <outdir> -- step 1 of the pre-push recall measure (notes/papers/2026-12-12-prepush-selection-recall.md).
# For every master push head in the shared ci-status cache (runs.json = `scripts/ci-status.sh` cache, newest 100 pr.yaml runs), in the
# order the runs were created: base = merge-base(head, previous head) (what the guard computes at push time: the master tip it was
# pushed over), then `prepush-guard.sh --plan` of that diff against TODAY's mapping tables. Writes <outdir>/heads.tsv
# (sha, run id, conclusion, run created_at, plan seconds) and <outdir>/plan-<sha>.txt. Runs nothing else; no network.
set -uo pipefail
runs=${1:?runs.json}; out=${2:?outdir}
root=$(git rev-parse --show-toplevel) || exit 2
mkdir -p "$out" || exit 2
: >"$out/heads.tsv"
prev=""
jq -r '.workflow_runs | sort_by(.created_at)[] | [.head_sha, .id, (.conclusion // "-"), .created_at] | @tsv' "$runs" |
while IFS=$'\t' read -r sha id concl at; do
  git cat-file -e "$sha^{commit}" 2>/dev/null || { echo "plans: $sha not in this clone" >&2; continue; }
  if [[ -n "$prev" ]]; then base=$(git merge-base "$sha" "$prev" 2>/dev/null) || base="$sha~1"; else base="$sha~1"; fi
  t0=$(date +%s)
  bash "$root/scripts/prepush-guard.sh" --plan --base "$base" --head "$sha" >"$out/plan-$sha.txt" 2>"$out/plan-$sha.err"
  t1=$(date +%s)
  est=$(awk -F'\t' '$1=="estimate"{print $2}' "$out/plan-$sha.txt")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$sha" "$id" "$concl" "$at" "${est:-NA}" "$((t1 - t0))" "$base" >>"$out/heads.tsv"
  prev=$sha
done
