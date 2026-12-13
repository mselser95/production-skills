#!/usr/bin/env bash
# verify-attestation.sh -- fail unless a build artifact carries a VERIFIABLE
# provenance attestation from THIS repository's workflows.
#
# WHY. SLSA v1.0 Build L2 asks that provenance be signed by the build platform;
# the claim is worth nothing until a consumer CHECKS it. `attest-build` in
# pr.yaml produces the attestation; this script is the consumer side, run in the
# release/deploy path (and right after the attest step, so a broken signing
# setup is caught before a release). See notes/fronts/security-slsa-mapping.md
# in the production-skills repo.
#
#   verify-attestation.sh <artifact> --repo OWNER/REPO [--signer-workflow PATH]
#
# The artifact is hashed by the verifier itself (gh attestation verify computes
# the sha256 and looks the subject up), so a swapped binary has no attestation.
# --repo is REQUIRED: without it any repository's attestation of the same bytes
# would pass.
#
# VERIFIER. $ATTEST_VERIFIER (default `gh attestation verify`) is run as
#   $ATTEST_VERIFIER <artifact> --repo OWNER/REPO [--signer-workflow ...]
# so a selftest drives the real script with a fake. Exit codes:
#   0 verified   1 not verified (bad, missing, or empty verdict)   2 usage/env
# FAIL-CLOSED: a verifier that exits 0 but prints nothing verified nothing and
# is refused; a verifier that cannot be found is exit 2, never a pass.
# HONEST SCOPE: proves a signed attestation for these bytes from this repo
# exists and chains to the Sigstore/GitHub trust root. It does not prove the
# build was hermetic (that is SLSA L3's isolation, a platform property).
set -euo pipefail

usage() { echo "usage: verify-attestation.sh <artifact> --repo OWNER/REPO [--signer-workflow PATH]" >&2; exit 2; }

artifact="" repo="" signer=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) [[ $# -ge 2 ]] || usage; repo=$2; shift 2 ;;
    --signer-workflow) [[ $# -ge 2 ]] || usage; signer=$2; shift 2 ;;
    -*) usage ;;
    *) [[ -z "$artifact" ]] || usage; artifact=$1; shift ;;
  esac
done
[[ -n "$artifact" && -n "$repo" ]] || usage
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "verify-attestation: --repo must be OWNER/REPO, got '$repo'" >&2; exit 2; }
[[ -f "$artifact" && -s "$artifact" ]] || { echo "verify-attestation: artifact '$artifact' missing or empty -- nothing to verify" >&2; exit 1; }

# shellcheck disable=SC2206 # the verifier is a command line on purpose
verifier=(${ATTEST_VERIFIER:-gh attestation verify})
command -v "${verifier[0]}" >/dev/null 2>&1 || [[ -x "${verifier[0]}" ]] || { echo "verify-attestation: verifier '${verifier[0]}' not found" >&2; exit 2; }

args=("$artifact" --repo "$repo")
[[ -z "$signer" ]] || args+=(--signer-workflow "$signer")

rc=0
out=$("${verifier[@]}" "${args[@]}" 2>&1) || rc=$?
if [[ "$rc" -ne 0 ]]; then
  if grep -qiE 'no attestations? found|no attestations' <<<"$out"; then
    echo "verify-attestation: NO attestation found for $artifact (repo $repo)" >&2
  else
    echo "verify-attestation: verification FAILED for $artifact (verifier rc=$rc)" >&2
  fi
  printf '%s\n' "$out" | tail -n 10 >&2
  exit 1
fi
if [[ -z "${out//[[:space:]]/}" ]]; then
  echo "verify-attestation: verifier exited 0 with no output for $artifact -- refusing an empty verdict" >&2
  exit 1
fi
echo "verify-attestation: OK $artifact attested by $repo"
