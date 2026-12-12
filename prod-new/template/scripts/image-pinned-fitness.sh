#!/usr/bin/env bash
# image-pinned-fitness.sh -- FAIL on any Dockerfile `FROM` or compose `image:`
# that is not pinned to an image digest (`@sha256:<64 hex>`).
#
# WHY. A tag (`golang:1.26`, `:nonroot`) is a mutable pointer: the registry
# owner, or whoever compromises their push credentials, can move it, and the
# next build here silently takes new bytes (a different compiler, a different
# runtime base). A digest names one exact manifest and cannot be moved. Docker's
# build-best-practices guide and OpenSSF Scorecard's Pinned-Dependencies check
# both say to pin base images by digest. Keep the human tag next to it as a
# comment (`FROM golang:1.26@sha256:... # 1.26`); a bot can then bump both.
# See notes/fronts/security-image-pinning.md in the production-skills repo.
#
# ALLOWED: `ref@sha256:<64 lowercase hex>` (a tag before the @ is fine), the
# reserved `scratch`, a build-stage alias defined earlier in the same file
# (`FROM x AS builder` ... `FROM builder`), and a bare variable reference
# (`FROM ${NODE_IMAGE}`, `image: ${PG_IMAGE}`), whose value lives in a lock file
# the module's own gates hold to a digest. A variable WITH a default
# (`${X:-postgres:17}`) is checked on the whole text: the default must carry the
# digest. Everything else is a finding: a tag, no tag, `latest`, a truncated or
# upper-case digest, `sha256:` without `@`.
#
# SHELL DEFAULTS. A `*.sh` file is also scanned for an image default: a line
# `x="${E2E_PG_IMAGE:-postgres:17-alpine}"` (any variable whose name contains
# `_IMAGE`, with a `:-default`; the bare `IMAGE` is the unit's own locally BUILT
# name, never a pull, and is not judged) is judged like a compose `image:` and its default
# must carry the digest. A script with no such default is simply not counted;
# `*-selftest.sh` files are not scanned (they hold crafted unpinned strings).
#
# HONEST SCOPE: a line-oriented text pass, not a Dockerfile/YAML parse. It does
# not resolve a digest against a registry, does not follow `ARG X=img` defaults
# used through `FROM ${X}`, finds a shell image default only in the exact
# `${...IMAGE...:-default}` spelling, and does not look at k8s manifests, CI `services:` /
# `container:` keys or testcontainers strings. A scan that finds no Dockerfile
# and no compose file FAILS: a scan of nothing is not a clean scan.
#
#   image-pinned-fitness.sh             scan the current directory tree
#   image-pinned-fitness.sh path [...]  scan those files, or trees under dirs
set -euo pipefail

targets=("$@")
[[ ${#targets[@]} -gt 0 ]] || targets=(.)

files=()
for t in "${targets[@]}"; do
  if [[ -f "$t" ]]; then
    files+=("$t")
  elif [[ -d "$t" ]]; then
    while IFS= read -r f; do files+=("$f"); done < <(
      find "$t" \( -name .git -o -name .wt -o -name node_modules -o -name vendor \) -prune -o -type f \
        \( -name 'Dockerfile' -o -name 'Dockerfile.*' -o -name '*.Dockerfile' \
           -o -name 'compose.y*ml' -o -name 'compose.*.y*ml' -o -name 'docker-compose*.y*ml' \) -print | LC_ALL=C sort)
  fi
done
shfiles=()
for t in "${targets[@]}"; do
  if [[ -f "$t" && "$t" == *.sh ]]; then
    shfiles+=("$t")
  elif [[ -d "$t" ]]; then
    while IFS= read -r f; do shfiles+=("$f"); done < <(
      find "$t" \( -name .git -o -name .wt -o -name node_modules -o -name vendor \) -prune -o -type f -name '*.sh' ! -name '*-selftest.sh' -print | LC_ALL=C sort)
  fi
done
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'image-pinned-fitness: no Dockerfile or compose file under %s -- a scan of nothing is not a clean scan.\n' "${targets[*]}" >&2
  exit 1
fi

total=0; bad=0
for f in ${files[@]+"${files[@]}"}; do
  out=$(awk -v F="$f" '
    function pinned(v) { return v ~ /@sha256:[0-9a-f]{64}($|[^0-9a-zA-Z])/ }
    function judge(v, kind, stage,   ok) {
      ok = 0
      if (v == "scratch") ok = 1
      else if (kind == "FROM" && (v in alias)) ok = 1
      else if (v ~ /^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?$/) ok = 1
      else if (pinned(v)) ok = 1
      n++
      if (!ok) { printf "UNPINNED %s:%d  %s %s\n", F, FNR, kind, v; b++ }
    }
    /^[[:space:]]*#/ { next }
    {
      line = $0
      if (match(line, /^[[:space:]]*FROM[[:space:]]+/) || match(line, /^[[:space:]]*[Ff][Rr][Oo][Mm][[:space:]]+/)) {
        rest = substr(line, RLENGTH + 1)
        while (rest ~ /^--[A-Za-z-]+=[^[:space:]]*[[:space:]]+/) sub(/^--[A-Za-z-]+=[^[:space:]]*[[:space:]]+/, "", rest)
        split(rest, w, /[[:space:]]+/)
        judge(w[1], "FROM")
        if (toupper(w[2]) == "AS" && w[3] != "") alias[w[3]] = 1
      } else if (line ~ /^[[:space:]]*(-[[:space:]]*)?image:[[:space:]]*/) {
        v = line
        sub(/^[[:space:]]*(-[[:space:]]*)?image:[[:space:]]*/, "", v)
        sub(/[[:space:]]+#.*$/, "", v)
        sub(/[[:space:]]+$/, "", v)
        gsub(/^["\047]|["\047]$/, "", v)
        judge(v, "image:")
      }
    }
    END { printf "COUNT %d %d\n", n + 0, b + 0 }
  ' "$f")
  printf '%s\n' "$out" | grep -v '^COUNT ' >&2 || true
  c=$(printf '%s\n' "$out" | grep '^COUNT ' | cut -d' ' -f2)
  b=$(printf '%s\n' "$out" | grep '^COUNT ' | cut -d' ' -f3)
  total=$((total + ${c:-0})); bad=$((bad + ${b:-0}))
done

# Shell image defaults: ${NAME_WITH_IMAGE:-default} must carry the digest.
for f in ${shfiles[@]+"${shfiles[@]}"}; do
  while IFS= read -r hit; do
    [[ -n "$hit" ]] || continue
    ln=${hit%%:*}; txt=${hit#*:}
    def=$(printf '%s\n' "$txt" | sed -E 's/.*\$\{[A-Za-z0-9_]*_IMAGE[A-Za-z0-9_]*:-([^}]*)\}.*/\1/')
    total=$((total + 1))
    if ! printf '%s\n' "$def" | grep -Eq '@sha256:[0-9a-f]{64}$'; then
      printf 'UNPINNED %s:%s  shell image default %s\n' "$f" "$ln" "$def" >&2; bad=$((bad + 1))
    fi
  done < <(grep -nE '^[^#]*\$\{[A-Za-z0-9_]*_IMAGE[A-Za-z0-9_]*:-[^}]*\}' "$f" || true)
done

if [[ "$total" -eq 0 ]]; then
  printf 'image-pinned-fitness: no FROM or image: line in %d file(s) -- a scan of nothing is not a clean scan.\n' "${#files[@]}" >&2
  exit 1
fi
if [[ "$bad" -gt 0 ]]; then
  printf 'image-pinned-fitness: FAIL -- %d of %d image reference(s) not pinned by @sha256:<64 hex>.\n' "$bad" "$total" >&2
  exit 1
fi
printf 'image-pinned-fitness: clean -- %d image reference(s) in %d file(s), all pinned.\n' "$total" "${#files[@]}"
