# Security front: attest the shipped image, not only the PR binary

Closes gap 1 of `notes/fronts/security-slsa-mapping.md` (the attested artifact
was the PR-built binary; the docker image of `ci.yaml` had no digest and no
attestation).

## What is attested now

`prod-new/template/.github/workflows/ci.yaml`, job `docker-build`:

- `docker/setup-buildx-action` + `docker/build-push-action` (`id: build`,
  `sbom: true`, `outputs: type=oci,dest=/tmp/svc-image.oci.tar`). buildkit
  records the image digest as the action's `digest` output and embeds an SPDX
  SBOM of the IMAGE as an attestation manifest (the `sbom` job still covers the
  source tree).
- a fail-closed step requires `steps.build.outputs.digest` to match
  `^sha256:[0-9a-f]{64}$`.
- `actions/attest-build-provenance` (SHA-pinned) with `subject-name: svc-image`
  and `subject-digest: ${{ steps.build.outputs.digest }}`.
- `id-token: write` and `attestations: write` sit on that job only; the top level
  stays `contents: read` (`workflow-permissions-fitness` rules 2 and 3).

## The check

`scripts/workflow-permissions-fitness.sh` rule 6 FAILS when a
`docker/build-push-action` step has no `id:`, or when no
`actions/attest-build-provenance` / `actions/attest` step in the same job takes
`subject-digest: ... steps.<id>.outputs.digest`. Selftest cases (both
directions, wrong id, `subject-path` instead of digest, attest in another job)
are in `scripts/tests/workflow-permissions-fitness-selftest.sh`. Mutations on
the real `ci.yaml`: attest step removed, digest replaced by a literal, `id:`
removed: each RED.

## Honest limits

- No registry is configured in the template, so nothing is pushed
  (`push-to-registry` is off) and the attested name is the tag-less label
  `svc-image`. The attestation is bound to the digest; a registry-less consumer
  verifies by digest, not by `oci://` reference. A service that has a registry
  sets `push: true`, `subject-name` to the registry reference without a tag and
  `push-to-registry: true`, then verifies with
  `gh attestation verify oci://<ref>@<digest> --repo <owner/repo>`.
- Not run on a real runner here: the `digest` output of an `type=oci` export
  and the SBOM manifest are documented buildx behaviour, first proven by the
  next main-push CI run. The digest-shape step fails closed if the output is
  empty.
- The check is a line-oriented text pass (see the script's honest scope); it
  does not follow reusable workflows.
- The attested provenance is still same-job (SLSA gaps 3 and 4 remain: no
  release workflow, no reusable signer).
