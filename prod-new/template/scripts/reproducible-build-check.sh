#!/usr/bin/env bash
# reproducible-build-check.sh -- FAIL unless the service binary is byte-reproducible.
#
# WHY. A build is reproducible when the same source gives the same bytes
# (reproducible-builds.org). That is what lets anyone re-derive the artifact
# a provenance attestation names, and what makes a supply-chain tamper show up
# as a hash that does not match. Go is close to reproducible by default; what
# breaks it is the build INPUT leaking in: the checkout path (fixed by
# -trimpath), a wall-clock or hostname baked in by -ldflags -X, a cgo toolchain
# (CGO_ENABLED=0), a module set that drifts (-mod=readonly, go.sum). See
# notes/fronts/security-reproducible-builds.md in the production-skills repo.
#
# WHAT IT DOES. Copies the working tree (without .git) into two clean temp dirs
# with DIFFERENT paths and DIFFERENT file mtimes, builds the service main
# package in each with the flags the Dockerfile uses, and compares sha256.
# A different hash is FAIL. The Go build cache and module cache are shared (they
# are keyed by content and cannot change the output); -buildvcs=false because
# the copies carry no .git and the VCS stamp is a function of the commit anyway.
#
# ALSO: the Dockerfile's `go build` line, if there is a Dockerfile, must carry
# -trimpath and CGO_ENABLED=0 (the check builds with them; an image build that
# dropped them would no longer be what is checked).
#
# HONEST SCOPE: the service binary on THIS host's toolchain, not the container
# image (layer timestamps, base-image digest and buildx provenance are not
# judged), and not another GOOS/GOARCH. A tag set the service needs goes in
# REPRO_BUILD_EXTRA (extra `go build` flags, word-split).
#
#   reproducible-build-check.sh            check the unit (PROD_UNIT_ROOT or cwd)
# Env: REPRO_PKG  main package dir (default: the only cmd/*/ holding a main.go)
# Exit: 0 identical · 1 differ / Dockerfile lacks a flag · 2 refused to answer
set -uo pipefail
[[ -z "${PROD_UNIT_ROOT:-}" || ( "$PROD_UNIT_ROOT" == /* && -d "$PROD_UNIT_ROOT" && -f "$PROD_UNIT_ROOT/production.yaml" ) ]] || { echo "PROD_UNIT_ROOT is not a unit root (no production.yaml): $PROD_UNIT_ROOT" >&2; exit 2; }
cd "${PROD_UNIT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}" || exit 2
root=$PWD

command -v go >/dev/null 2>&1 || { echo "reproducible-build-check: go not on PATH" >&2; exit 2; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

pkg=${REPRO_PKG:-}
if [[ -z "$pkg" ]]; then
  found=()
  for m in cmd/*/main.go; do [[ -f "$m" ]] && found+=("$(dirname "$m")"); done
  [[ ${#found[@]} -eq 1 ]] || { echo "reproducible-build-check: want exactly one cmd/*/main.go, found ${#found[@]} (set REPRO_PKG): refusing" >&2; exit 2; }
  pkg=${found[0]}
fi
case "$pkg" in *'<'*|*'>'*) echo "reproducible-build-check: $pkg still holds a template slot: refusing" >&2; exit 2;; esac
[[ -f "$pkg/main.go" || -n "$(ls "$pkg"/*.go 2>/dev/null)" ]] || { echo "reproducible-build-check: no Go files in $pkg: refusing" >&2; exit 2; }

rc=0
# Dockerfile must build the way this check does.
for df in docker/Dockerfile Dockerfile; do
  [[ -f "$df" ]] || continue
  # join backslash continuations, then take the instruction holding `go build`
  instr=$(awk '{ if (sub(/\\[ \t]*$/, "")) { buf = buf $0 " "; next } print buf $0; buf = "" }' "$df" | grep -E '^[[:space:]]*RUN .*go build' | head -n1)
  [[ -n "$instr" ]] || { echo "FAIL  $df: no go build instruction" >&2; rc=1; continue; }
  for want in '-trimpath' 'CGO_ENABLED=0'; do
    [[ "$instr" == *"$want"* ]] || { echo "FAIL  $df: the go build instruction lacks $want" >&2; rc=1; }
  done
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/repro.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/a-short" "$tmp/bb-a-much-longer-checkout-path-name"
dirs=("$tmp/a-short" "$tmp/bb-a-much-longer-checkout-path-name")
stamps=(200001010000 201901020304)
hashes=()
for i in 0 1; do
  d=${dirs[i]}
  tar --exclude=.git -cf - . | tar -xf - -C "$d" || { echo "reproducible-build-check: copy failed" >&2; exit 2; }
  find "$d" -exec touch -t "${stamps[i]}" {} + 2>/dev/null
  # shellcheck disable=SC2086
  ( cd "$d" && TZ=$([[ $i -eq 0 ]] && echo UTC || echo Asia/Tokyo) CGO_ENABLED=0 \
      go build -trimpath -buildvcs=false -mod=readonly ${REPRO_BUILD_EXTRA:-} \
        -ldflags="-s -w" -o "$d/out-bin" "./$pkg" ) >"$tmp/build$i.log" 2>&1 \
    || { echo "reproducible-build-check: build $i failed:" >&2; tail -n 15 "$tmp/build$i.log" >&2; exit 2; }
  hashes+=("$(sha "$d/out-bin")")
done

if [[ "${hashes[0]}" != "${hashes[1]}" ]]; then
  echo "FAIL  two clean builds of ./$pkg differ:" >&2
  echo "      ${hashes[0]}  (${dirs[0]})" >&2
  echo "      ${hashes[1]}  (${dirs[1]})" >&2
  echo "      usual causes: a build without -trimpath, -ldflags -X with a time/host, cgo, a generated file with a timestamp" >&2
  rc=1
fi
[[ $rc -eq 0 ]] && echo "reproducible-build-check: ./$pkg builds to ${hashes[0]} in both"
exit $rc
