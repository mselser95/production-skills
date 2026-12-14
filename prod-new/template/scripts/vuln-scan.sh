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
# THE TOOLS ARE PINNED here, once: the release archive of each, by version AND sha256,
# verified before it is unpacked. The digest lives in this repo, so a compromised or
# re-published release changes the archive and the check fails; before, the installer
# trusted a checksums file fetched from the same release. Bump a version and its digest
# together (the linux_amd64 line of <tool>_<version>_checksums.txt on the release page).
#
# VULN_SCAN_NO_INSTALL=1 uses syft and grype from PATH (local runs).
# The vulnerability DB is fetched by grype at run time: no network, no verdict
# (the script fails; a scan that read nothing is not a clean scan).
set -euo pipefail

# The release archives are pinned by sha256 (the linux_amd64 line of each release's
# <tool>_<version>_checksums.txt) and verified before they are unpacked or run: no installer
# script is fetched and piped to a shell. Bump a version and its digest together.
SYFT_VERSION=1.54.1
SYFT_SHA256=c069905b391cc4c20a5ba65ad5c10be2a7ba074f8ea6ad203e24d14e303dad47
GRYPE_VERSION=0.122.1
GRYPE_SHA256=f1ba7e2917ee1395618de20a98da0aa7c0fb1788927797651047c50502a37538

out="${1:-vuln-scan-out}"
mkdir -p "$out"
here=$(cd "$(dirname "$0")" && pwd)
command -v jq >/dev/null || { echo "vuln-scan: jq is required" >&2; exit 2; }

if [[ "${VULN_SCAN_NO_INSTALL:-}" != 1 ]]; then
  bin=$(mktemp -d)
  trap 'rm -rf "$bin"' EXIT
  for spec in "syft $SYFT_VERSION $SYFT_SHA256" "grype $GRYPE_VERSION $GRYPE_SHA256"; do
    read -r tool ver sum <<<"$spec"
    curl -sSfL -o "$bin/$tool.tar.gz" "https://github.com/anchore/$tool/releases/download/v$ver/${tool}_${ver}_linux_amd64.tar.gz"
    echo "$sum  $bin/$tool.tar.gz" | sha256sum -c - >&2
    tar -xzf "$bin/$tool.tar.gz" -C "$bin" "$tool"
    rm -f "$bin/$tool.tar.gz"
  done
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
