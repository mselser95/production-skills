#!/usr/bin/env bash
# vuln-scan.sh -- scan what this service ships for known vulnerabilities and judge
# the result with vuln-gate.sh (High/Critical that are fixable or known-exploited
# FAIL unless allowlisted in .vuln-allowlist.tsv, with a reason and an expiry).
#
#   vuln-scan.sh [outdir]      outdir defaults to ./vuln-scan-out (report + SBOM kept there)
#
# WHAT IS SCANNED, both with grype (Anchore):
#   1. the source SBOM (syft `dir:.` -> CycloneDX): every Go module in go.mod,
#   2. the FINAL stage's base image of docker/Dockerfile, by its pinned digest
#      (distroless OS packages; the builder stage never ships and is not scanned).
# The two reports are merged and handed to vuln-gate.sh. govulncheck (separate CI
# job, `make verify`'s vuln-scan row) is the reachability-aware complement: it
# says whether this code CALLS the vulnerable function; this scan says what is
# PRESENT, including OS packages and modules a Go build never links.
#
# THE TOOLS ARE PINNED here, once, and installed from the release tag's COMMIT
# (never a branch): anchore's install.sh downloads the release archive and
# verifies its sha256 against the release's checksums file before installing.
# Honest limit: that checksums file is fetched from the same release, so it
# catches corruption and a swapped archive, not a compromised release. Bump the
# version and commit together:
#   gh api repos/anchore/<tool>/git/ref/tags/<version>   (dereference an annotated
#   tag with gh api repos/anchore/<tool>/git/tags/<sha> --jq .object.sha)
#
# VULN_SCAN_NO_INSTALL=1 uses syft and grype from PATH (local runs).
# The vulnerability DB is fetched by grype at run time: no network, no verdict
# (the script fails; a scan that read nothing is not a clean scan).
set -euo pipefail

SYFT_VERSION=v1.54.1
SYFT_INSTALLER_COMMIT=b254e6d92f28c3868a755f62fb3ca8f26e9fee76
GRYPE_VERSION=v0.122.1
GRYPE_INSTALLER_COMMIT=8f3ddeddc4a4ed6314248aaf0a7c510f98db8882

out="${1:-vuln-scan-out}"
mkdir -p "$out"
here=$(cd "$(dirname "$0")" && pwd)
command -v jq >/dev/null || { echo "vuln-scan: jq is required" >&2; exit 2; }

if [[ "${VULN_SCAN_NO_INSTALL:-}" != 1 ]]; then
  bin=$(mktemp -d)
  trap 'rm -rf "$bin"' EXIT
  curl -sSfL "https://raw.githubusercontent.com/anchore/syft/$SYFT_INSTALLER_COMMIT/install.sh" | sh -s -- -b "$bin" "$SYFT_VERSION"
  curl -sSfL "https://raw.githubusercontent.com/anchore/grype/$GRYPE_INSTALLER_COMMIT/install.sh" | sh -s -- -b "$bin" "$GRYPE_VERSION"
  export PATH="$bin:$PATH"
fi
command -v syft >/dev/null && command -v grype >/dev/null || { echo "vuln-scan: syft and grype are required" >&2; exit 2; }

syft dir:. -q -o "cyclonedx-json=$out/sbom.cdx.json"
grype "sbom:$out/sbom.cdx.json" -q -o json >"$out/grype-sbom.json"
reports=("$out/grype-sbom.json")

if [[ -f docker/Dockerfile ]]; then
  base=$(awk 'toupper($1)=="FROM" { for (i=2; i<=NF; i++) if ($i !~ /^--/) { ref=$i; break } } END { print ref }' docker/Dockerfile)
  if [[ "$base" =~ @sha256:[0-9a-f]{64}$ ]]; then
    grype "registry:$base" -q -o json >"$out/grype-base.json"
    reports+=("$out/grype-base.json")
  else
    # image-pinned-fitness refuses this in check-fast; fail here too rather than skip.
    echo "vuln-scan: final base image '$base' is not pinned by digest: cannot scan it reproducibly" >&2; exit 1
  fi
fi

jq -s '{ descriptor: { db: { status: { valid: (map(.descriptor.db.status.valid) | all) } } },
         matches: (map(.matches) | add) }' "${reports[@]}" >"$out/vuln-report.json"

bash "$here/vuln-gate.sh" "$out/vuln-report.json" "${VULN_ALLOWLIST:-.vuln-allowlist.tsv}"
