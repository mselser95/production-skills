#!/usr/bin/env bash
# verify-image.sh -- refuse a container image whose DIGEST has no valid build
# provenance attestation from THIS repository's build workflow.
#
#   verify-image.sh verify <registry/name@sha256:DIGEST> --repo OWNER/REPO [--signer-workflow OWNER/REPO/.github/workflows/build-attest.yaml]
#   verify-image.sh check-wiring [DIR]
#
# WHY. ci.yaml's docker-build job attests the image by digest
# (actions/attest-build-provenance); the grype scan is bound to that same digest.
# An attestation nobody verifies protects nothing: run this in front of every
# deploy / promote / pull-for-run, e.g. `make verify-image IMAGE=<ref>@sha256:<hex>`.
#
# `verify` runs `gh attestation verify oci://<ref>@<digest> --repo R
# --signer-workflow W --source-ref $VERIFY_SOURCE_REF (default refs/heads/main) --deny-self-hosted-runners --predicate-type https://slsa.dev/provenance/v1 --format json`
# ($ATTEST_VERIFIER replaces `gh attestation verify`, so the selftest drives the
# real script with a stub). Refused (exit 1): the verifier rejecting the image
# (wrong signer workflow, other repo, bad signature), no attestation at all, an
# empty verdict, or a verdict that does not name the REQUESTED digest. Exit 2 =
# usage / verifier missing, never a pass. The image must be given BY DIGEST: a
# tag is mutable and would verify one image and run another. --signer-workflow
# defaults to <repo>/.github/workflows/build-attest.yaml (the REUSABLE workflow that builds+attests;
# ci.yaml only calls it, so the signer identity is the isolated workflow, SLSA L3 shape).
# --source-ref / --deny-self-hosted-runners are documented in `gh attestation verify --help`.
# Docs: https://cli.github.com/manual/gh_attestation_verify and GitHub's
# "Using artifact attestations to establish provenance for builds".
# SBOM: the SPDX SBOM is embedded in the image by buildkit (`sbom: true`) and is
# covered by the same digest, so the provenance check binds it too.
#
# `check-wiring` is the fitness: any workflow under DIR/.github/workflows (or a
# Makefile `deploy` target) that deploys or promotes an image (kubectl apply,
# helm upgrade|install, docker push, crane copy|push, skopeo copy, oras push,
# a `deploy`/`release` job) must call verify-image.sh. No deploy path -> ok.
# A workflow that PUSHES an image must also have a verify job bound to the pushed digest that every
# later job needs (RELEASE PATH below).
set -euo pipefail

usage() { echo "usage: verify-image.sh verify <ref@sha256:hex> --repo OWNER/REPO [--signer-workflow PATH] | check-wiring [DIR]" >&2; exit 2; }
[[ $# -ge 1 ]] || usage
mode=$1; shift

if [[ "$mode" == check-wiring ]]; then
  root=${1:-.}
  bad=0
  marker='kubectl[[:space:]]+(apply|set[[:space:]]+image|rollout)|helm[[:space:]]+(upgrade|install)|docker[[:space:]]+push|crane[[:space:]]+(copy|cp|push)|skopeo[[:space:]]+copy|oras[[:space:]]+push|^[[:space:]]*(deploy|release|promote)[A-Za-z0-9_-]*:[[:space:]]*$'
  files=()
  while IFS= read -r f; do files+=("$f"); done < <(find "$root/.github/workflows" -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.yml' \) 2>/dev/null | sort)
  [[ -f "$root/Makefile" ]] && files+=("$root/Makefile")
  for f in ${files[@]+"${files[@]}"}; do
    # strip comment lines: a comment that mentions `kubectl apply` deploys nothing
    body=$(grep -vE '^[[:space:]]*#' "$f" || true)
    if [[ "$f" == */Makefile ]]; then
      body=$(awk '/^deploy[A-Za-z0-9_-]*:/{p=1;print;next} /^[^[:space:]#]/{p=0} p' <<<"$body")
      [[ -n "$body" ]] || continue
    fi
    if grep -qE "$marker" <<<"$body"; then
      if ! grep -qE 'verify-image(\.sh)?([[:space:]]|$)' <<<"$body"; then
        echo "verify-image: FAIL $f deploys/promotes an image but never calls verify-image.sh" >&2; bad=1
      fi
    fi
  done
  # RELEASE PATH. A workflow that PUSHES an image (a job calling a local reusable workflow with a literal
  # `push: true` or holding `packages: write`, a docker/build-push-action with `push: true`, or `docker push` / `crane push` ...) must
  # have a VERIFY job: it needs the pushing job, runs `verify-image.sh verify ... --signer-workflow ...`
  # and binds the image to `${{ needs.<pusher>.outputs.digest }}`. Every job that comes after the push
  # (it needs the pusher, is named deploy/release/publish/promote, or deploys/promotes) must `needs:` that
  # verify job AND the scan job, so an unverified or unscanned image never ships. A TAG-triggered release must also
  # have its pusher `needs:` a gate job proving the tagged commit is reachable from the default branch
  # (`git merge-base --is-ancestor "$GITHUB_SHA" origin/<branch>`): a tag on an unreviewed commit releases nothing. Line-oriented text pass over a 2-space workflow, like
  # the permissions fitness; a `push: ${{ inputs.x }}` expression is not literal and is not judged here.
  for f in ${files[@]+"${files[@]}"}; do
    [[ "$f" == */Makefile ]] && continue
    { grep -vE '^[[:space:]]*#' "$f" || true; } | awk -v file="$f" '
      function fin(   k) { if (j == "") return; n++; nm[n] = j; bd[n] = b; nd[n] = " " needs " "; j = "" }
      !inj && /^[[:space:]]+tags:/ { tagtrig = 1 }
      /^jobs:/ { inj = 1; next }
      inj && /^[^ #]/ { fin(); inj = 0 }
      inj && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { fin(); j = $0; gsub(/[ :]/, "", j); b = ""; needs = ""; inneeds = 0; next }
      inj && j != "" {
        b = b "\n" $0
        if ($0 ~ /^    needs:/) { v = $0; sub(/^    needs:[[:space:]]*/, "", v); needs = needs " " v; inneeds = 1; next }
        if (inneeds && $0 ~ /^      -[[:space:]]/) { v = $0; sub(/^      -[[:space:]]*/, "", v); needs = needs " " v; next }
        if ($0 ~ /^    [A-Za-z]/) inneeds = 0
      }
      END {
        fin(); bad = 0
        for (i = 1; i <= n; i++) { gsub(/[\[\],"\047]/, " ", nd[i]); nd[i] = " " nd[i] " " }
        for (p = 1; p <= n; p++) {
          pushes = (bd[p] ~ /push:[[:space:]]*["\047]?true["\047]?([[:space:]]|$)/ && (bd[p] ~ /uses:[[:space:]]*\.\/\.github\/workflows\// || bd[p] ~ /docker\/build-push-action/)) \
                || (bd[p] ~ /uses:[[:space:]]*\.\/\.github\/workflows\// && bd[p] ~ /packages:[[:space:]]*write/) \
                || bd[p] ~ /docker[[:space:]]+push|crane[[:space:]]+(copy|cp|push)|skopeo[[:space:]]+copy|oras[[:space:]]+push/
          if (!pushes) continue
          nv = 0; delete vn
          for (v = 1; v <= n; v++) {
            if (v == p) continue
            if (index(nd[v], " " nm[p] " ") == 0) continue
            if (bd[v] !~ /verify-image(\.sh)?[[:space:]]+verify/) continue
            if (bd[v] !~ /--signer-workflow/) continue
            if (index(bd[v], "needs." nm[p] ".outputs.digest") == 0) continue
            nv++; vn[nv] = nm[v]
          }
          # the SCAN job: needs the pusher, runs vuln-scan.sh with VULN_SCAN_IMAGE_DIGEST bound to the pushed digest
          ns = 0; delete sn
          for (v = 1; v <= n; v++) {
            if (v == p || index(nd[v], " " nm[p] " ") == 0) continue
            if (bd[v] !~ /vuln-scan\.sh/) continue
            if (bd[v] !~ ("VULN_SCAN_IMAGE_DIGEST:[^\n]*needs[.]" nm[p] "[.]outputs[.]digest")) continue
            ns++; sn[ns] = nm[v]
          }
          if (ns == 0) { printf "verify-image: FAIL %s: job %s pushes an image but no job that `needs: %s` runs vuln-scan.sh with VULN_SCAN_IMAGE_DIGEST bound to `${{ needs.%s.outputs.digest }}` (the pushed image is never scanned)\n", file, nm[p], nm[p], nm[p] > "/dev/stderr"; bad = 1 }
          # the REACHABILITY GATE: a tag-triggered release must first prove the tagged commit is on the default branch
          if (tagtrig) {
            gok = 0
            for (v = 1; v <= n; v++) {
              if (v == p || index(nd[p], " " nm[v] " ") == 0) continue
              if (bd[v] ~ /merge-base[[:space:]]+--is-ancestor/ && bd[v] ~ /origin\//) gok = 1
            }
            if (!gok) { printf "verify-image: FAIL %s: tag-triggered job %s pushes an image but needs no gate job that runs `git merge-base --is-ancestor \"$GITHUB_SHA\" origin/<default branch>` (a tag on an unreviewed commit would release)\n", file, nm[p] > "/dev/stderr"; bad = 1 }
          }
          if (nv == 0) { printf "verify-image: FAIL %s: job %s pushes an image but no job that `needs: %s` runs verify-image.sh verify --signer-workflow on `${{ needs.%s.outputs.digest }}`\n", file, nm[p], nm[p], nm[p] > "/dev/stderr"; bad = 1; continue }
          for (q = 1; q <= n; q++) {
            if (q == p) continue
            isv = 0; for (k = 1; k <= nv; k++) if (vn[k] == nm[q]) isv = 1
            for (k = 1; k <= ns; k++) if (sn[k] == nm[q]) isv = 1
            if (isv) continue
            after = index(nd[q], " " nm[p] " ") > 0 || nm[q] ~ /^(deploy|release|publish|promote)/ || bd[q] ~ /kubectl[[:space:]]+(apply|set[[:space:]]+image|rollout)|helm[[:space:]]+(upgrade|install)|docker[[:space:]]+push|crane[[:space:]]+(copy|cp|push)|skopeo[[:space:]]+copy|oras[[:space:]]+push/
            if (!after) continue
            ok = 0; for (k = 1; k <= nv; k++) if (index(nd[q], " " vn[k] " ") > 0) ok = 1
            if (!ok) { printf "verify-image: FAIL %s: job %s runs after the push of %s but does not `needs:` the verify job (%s)\n", file, nm[q], nm[p], vn[1] > "/dev/stderr"; bad = 1 }
            if (ns > 0) { ok = 0; for (k = 1; k <= ns; k++) if (index(nd[q], " " sn[k] " ") > 0) ok = 1
              if (!ok) { printf "verify-image: FAIL %s: job %s runs after the push of %s but does not `needs:` the scan job (%s)\n", file, nm[q], nm[p], sn[1] > "/dev/stderr"; bad = 1 } }
          }
        }
        exit bad
      }' || bad=1
  done
  [[ "$bad" -eq 0 ]] || exit 1
  echo "verify-image: check-wiring OK (every deploy path verifies the image attestation, or there is none)"
  exit 0
fi

[[ "$mode" == verify ]] || usage
image="" repo="" signer=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) [[ $# -ge 2 ]] || usage; repo=$2; shift 2 ;;
    --signer-workflow) [[ $# -ge 2 ]] || usage; signer=$2; shift 2 ;;
    -*) usage ;;
    *) [[ -z "$image" ]] || usage; image=$1; shift ;;
  esac
done
[[ -n "$image" && -n "$repo" ]] || usage
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "verify-image: --repo must be OWNER/REPO, got '$repo'" >&2; exit 2; }
[[ -n "$signer" ]] || signer="$repo/.github/workflows/build-attest.yaml"
# The release ref: an attestation from the same workflow on ANY other ref (a PR
# or feature branch anyone can push) is not a release and is refused.
ref=${VERIFY_SOURCE_REF:-refs/heads/main}
[[ "$ref" =~ ^refs/(heads|tags)/[^[:space:]]+$ ]] || { echo "verify-image: VERIFY_SOURCE_REF must be refs/heads/<x> or refs/tags/<x>, got '$ref'" >&2; exit 2; }
image=${image#oci://}
[[ "$image" =~ ^[^@[:space:]]+@(sha256:[0-9a-f]{64})$ ]] || { echo "verify-image: '$image' is not <ref>@sha256:<64 hex>; a tag is mutable and is refused" >&2; exit 2; }
digest=${BASH_REMATCH[1]}

# shellcheck disable=SC2206 # the verifier is a command line on purpose
verifier=(${ATTEST_VERIFIER:-gh attestation verify})
command -v "${verifier[0]}" >/dev/null 2>&1 || [[ -x "${verifier[0]}" ]] || { echo "verify-image: verifier '${verifier[0]}' not found" >&2; exit 2; }

rc=0
out=$("${verifier[@]}" "oci://$image" --repo "$repo" --signer-workflow "$signer" --source-ref "$ref" --deny-self-hosted-runners --predicate-type https://slsa.dev/provenance/v1 --format json 2>&1) || rc=$?
if [[ "$rc" -ne 0 ]]; then
  if grep -qiE 'no attestations? found|no attestations' <<<"$out"; then
    echo "verify-image: NO attestation found for $image (repo $repo)" >&2
  else
    echo "verify-image: verification FAILED for $image (verifier rc=$rc; signer must be $signer)" >&2
  fi
  printf '%s\n' "$out" | tail -n 10 >&2
  exit 1
fi
if [[ -z "${out//[[:space:]]/}" ]]; then
  echo "verify-image: verifier exited 0 with no output for $image -- refusing an empty verdict" >&2
  exit 1
fi
if ! grep -qF -- "${digest#sha256:}" <<<"$out"; then
  echo "verify-image: verdict does not name requested digest $digest -- refusing (digest mismatch)" >&2
  exit 1
fi
# The Fulcio cert's build trigger. gh's `--format json` verdict is an array of
# {attestation, verificationResult:{statement, signature:{certificate:{...}}}};
# the certificate summary (sigstore-go pkg/fulcio/certificate/extensions.go, the
# type gh serialises) carries "buildTrigger" (OID 1.3.6.1.4.1.57264.1.20) and the
# deprecated "githubWorkflowTrigger" (OID ...1.2). Only a push (or a manual
# dispatch of the release ref) may mint a release; pull_request[_target] never.
# FAIL CLOSED: a verdict that carries neither field is refused, unless the
# operator sets VERIFY_ALLOW_MISSING_TRIGGER=1 (the source-ref pin still holds).
trig=$(grep -oE '"(buildTrigger|githubWorkflowTrigger)"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$out" | sed -E 's/.*"([^"]*)"$/\1/' | sort -u || true)
if [[ -z "$trig" ]]; then
  if [[ "${VERIFY_ALLOW_MISSING_TRIGGER:-}" == 1 ]]; then
    echo "verify-image: WARNING verdict carries no buildTrigger/githubWorkflowTrigger; VERIFY_ALLOW_MISSING_TRIGGER=1 accepts it" >&2
  else
    echo "verify-image: verdict carries no buildTrigger/githubWorkflowTrigger -- cannot prove the build was a push; refusing (set VERIFY_ALLOW_MISSING_TRIGGER=1 to accept, relying on --source-ref alone)" >&2
    exit 1
  fi
elif [[ "$trig" != push && "$trig" != workflow_dispatch ]]; then
  echo "verify-image: attestation built by trigger '${trig//$'\n'/,}', not a push to $ref -- refusing" >&2
  exit 1
fi
echo "verify-image: OK $image attested by $repo via $signer at $ref"
