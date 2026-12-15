#!/usr/bin/env bash
# go-toolchain-install.sh -- install the Go toolchain from go.dev's release ARCHIVE, sha256-verified on EVERY run (p195).
#
# WHY. The selftest shards used to restore the unpacked toolchain tree from actions/cache and run setup-go over it: nothing verified
# that tree, so a poisoned cache entry would run arbitrary code in every shard (and setup-go's own download never verified either).
# Now only the ARCHIVE is cached (or downloaded); it is checked against the sha256 below, written in this repo, before it is unpacked,
# on a cache hit and a miss alike. Same rule as gitleaks / actionlint / pnpm / grype (tool-install-integrity-fitness).
#
# PIN. GO_VERSION and GO_SHA256 are the go1.X.Y.linux-amd64.tar.gz entry of https://go.dev/dl/?mode=json&include=all (registered in
# benchmarks/tool-pins.tsv as `go-archive`). Raising Go: bump prod-new/template/go.mod AND both values here in one commit; this script
# FAILS when go.mod names another release, so the two cannot drift.
#
#   go-toolchain-install.sh <go.mod> <archive-dir> <install-dir>      prints "go-version=<v>" on stdout; the go tree is <install-dir>/go
set -euo pipefail
GO_VERSION=1.26.12
GO_SHA256=625e6b3f7170876645a980a9c5813c1bba8b3182ba2d06f002b8dcbb599b9f1f

gomod=${1:?go.mod path}; adir=${2:?archive dir}; idir=${3:?install dir}
want=$(sed -n 's/^go \([0-9][0-9.]*\)$/\1/p' "$gomod")
if [[ "$want" != "$GO_VERSION" ]]; then
  echo "go-toolchain-install: $gomod wants go $want but the pin is $GO_VERSION: raise GO_VERSION + GO_SHA256 with go.mod" >&2; exit 1
fi
mkdir -p "$adir" "$idir"
ar="$adir/go$GO_VERSION.linux-amd64.tar.gz"
if ! echo "$GO_SHA256  $ar" | sha256sum -c - >/dev/null 2>&1; then
  rm -f "$ar"
  curl -fsSL --retry 5 --retry-all-errors -o "$ar" "https://go.dev/dl/go$GO_VERSION.linux-amd64.tar.gz"
  echo "$GO_SHA256  $ar" | sha256sum -c - >&2
fi
rm -rf "$idir/go"
tar -xzf "$ar" -C "$idir"
"$idir/go/bin/go" version >&2
echo "go-version=$GO_VERSION"
