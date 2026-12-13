#!/usr/bin/env bash
# dependabot-coverage-fitness.sh -- FAIL when a package ecosystem this repo uses
# has no matching `updates` entry in .github/dependabot.yml.
#
# WHY. Every GitHub Action here is pinned to a commit SHA and every image to a
# digest (actions-pinned-fitness, image-pinned-fitness). A pin is immutable, so
# nothing moves it: without an update bot the security fix in the next release
# never arrives and the pin rots. Dependabot version updates is that bot. It is
# only as good as its config: an ecosystem or directory missing from
# dependabot.yml is silently never updated. See
# notes/fronts/security-dependency-updates.md in the production-skills repo.
#
# DETECTED from files (testdata, node_modules, vendor, .git, .wt skipped):
#   go.mod               -> package-ecosystem: gomod            at its directory
#   package.json         -> package-ecosystem: npm              at its directory
#   Dockerfile, Dockerfile.*, *.Dockerfile
#                        -> package-ecosystem: docker           at its directory
#   .github/workflows/*.y*ml
#                        -> package-ecosystem: github-actions   at "/"
# COVERED when an `updates` entry names that ecosystem and its `directory:` (or
# a `directories:` item) equals the file's directory, or is a glob matching it
# (`/*`, `/**/*`). The root directory is "/".
#
# VALID too: the file is validated offline against the VENDORED SchemaStore
# dependabot-2.0 schema (scripts/dependabot-2.0.schema.json) by
# scripts/dependabot-schema-validate.py: an unknown key (`cooldwon`), a bad enum
# (`interval: fortnightly`) or a bad type FAILs, because GitHub rejects the whole
# file and Dependabot silently stops. Schema source: https://json.schemastore.org/dependabot-2.0.json
# retrieved 2026-12-12 (draft-07). Refresh by re-downloading it over the vendored
# copy; the validator refuses a schema keyword it does not know.
#
# HONEST SCOPE: a line-oriented read of dependabot.yml (block style, one
# `- package-ecosystem:` per entry; flow style `{...}` is not read and counts as
# not covered). Schema validity is the SchemaStore schema's, not GitHub's own
# server-side check, and it does not prove the labels exist. Compose files, k8s manifests
# and Terraform are not detected. A scan that detects no ecosystem at all FAILS:
# a scan of nothing is not a clean scan.
#
#   dependabot-coverage-fitness.sh [root]   scan root (default: the current directory)
set -euo pipefail

root=${1:-.}
cfg="$root/.github/dependabot.yml"
[[ -f "$cfg" ]] || cfg="$root/.github/dependabot.yaml"

# --- valid: the vendored schema (offline), before anything else ---------------
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ -f "$cfg" ]]; then
  if ! python3 -I -B "$here/dependabot-schema-validate.py" "$here/dependabot-2.0.schema.json" "$cfg" >&2; then
    printf 'dependabot-coverage-fitness: FAIL -- %s does not validate against the vendored dependabot-2.0 schema.
' "$cfg" >&2
    exit 1
  fi
fi

# --- detect: "<ecosystem> <dir>" lines, dir relative to root, "/" for root ----
detected=$(
  {
    find "$root" \( -name .git -o -name .wt -o -name node_modules -o -name vendor -o -name testdata \) -prune -o -type f \
      \( -name go.mod -o -name package.json -o -name Dockerfile -o -name 'Dockerfile.*' -o -name '*.Dockerfile' \) -print |
    while IFS= read -r f; do
      case "${f##*/}" in
        (go.mod) e=gomod ;;
        (package.json) e=npm ;;
        (*) e=docker ;;
      esac
      d=${f%/*}; d=${d#"$root"}; [[ -n "$d" ]] || d=/
      [[ "$d" == /* ]] || d=/$d
      printf '%s %s\n' "$e" "$d"
    done
    if [[ -d "$root/.github/workflows" ]] && [[ -n "$(find "$root/.github/workflows" -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) | head -n 1)" ]]; then
      printf 'github-actions /\n'
    fi
  } | LC_ALL=C sort -u
)
if [[ -z "$detected" ]]; then
  printf 'dependabot-coverage-fitness: no go.mod, package.json, Dockerfile or workflow under %s -- a scan of nothing is not a clean scan.\n' "$root" >&2
  exit 1
fi

# --- read the config: "<ecosystem> <dir-or-glob>" lines ------------------------
declared=""
if [[ -f "$cfg" ]]; then
  declared=$(awk '
    function clean(v) { sub(/[[:space:]]+#.*$/, "", v); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); gsub(/^["\047]|["\047]$/, "", v); return v }
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*-[[:space:]]*package-ecosystem:/ { flush(); v=$0; sub(/^[^:]*:/, "", v); eco=clean(v); indirs=0; next }
    /^[[:space:]]*package-ecosystem:/ { flush(); v=$0; sub(/^[^:]*:/, "", v); eco=clean(v); indirs=0; next }
    /^[[:space:]]*directory:/ { v=$0; sub(/^[^:]*:/, "", v); dirs[++n]=clean(v); indirs=0; next }
    /^[[:space:]]*directories:/ { indirs=1; next }
    indirs && /^[[:space:]]*-[[:space:]]*/ { v=$0; sub(/^[[:space:]]*-[[:space:]]*/, "", v); dirs[++n]=clean(v); next }
    indirs && /^[[:space:]]*[A-Za-z_-]+:/ { indirs=0 }
    function flush(  i) { for (i=1;i<=n;i++) if (eco != "") printf "%s %s\n", eco, dirs[i]; n=0; delete dirs }
    END { flush() }
  ' "$cfg")
fi

total=0; bad=0
while IFS=' ' read -r eco dir; do
  [[ -n "$eco" ]] || continue
  total=$((total + 1))
  ok=0
  while IFS=' ' read -r de dd; do
    [[ "$de" == "$eco" && -n "$dd" ]] || continue
    # shellcheck disable=SC2053
    if [[ "$dir" == "$dd" || "$dir" == $dd ]]; then ok=1; break; fi
  done <<< "$declared"
  if [[ "$ok" -eq 0 ]]; then
    printf 'UNCOVERED %s  ecosystem %s, directory %s has no entry in .github/dependabot.yml\n' "$cfg" "$eco" "$dir" >&2
    bad=$((bad + 1))
  fi
done <<< "$detected"

if [[ "$bad" -gt 0 ]]; then
  printf 'dependabot-coverage-fitness: FAIL -- %d of %d (ecosystem, directory) pair(s) have no dependabot updates entry.\n' "$bad" "$total" >&2
  exit 1
fi
printf 'dependabot-coverage-fitness: clean -- %d (ecosystem, directory) pair(s), all covered.\n' "$total"
