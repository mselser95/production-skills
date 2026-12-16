# Security front: SLSA mapping of a `prod-new` generated repo

Provenance of these notes: first drafted from memory, then checked against the
live sources on 2026-12-12 (retrieval date for every citation below): SLSA v1.2
"Build: Requirements" (slsa.dev/spec/v1.2/build-requirements) and "Build: Track
Basics" (slsa.dev/spec/v1.2/build-track-basics), the `gh attestation verify`
manual (cli.github.com/manual/gh_attestation_verify), the
`actions/attest-build-provenance` README and GitHub's "Artifact attestations"
concepts and reusable-workflow pages. The "Claims checked" table at the end
records what each source confirmed or corrected. The SLSA Build track text is
unchanged between v1.0 and v1.2 for the points used here.

- SLSA specification (Build track, Source track): https://slsa.dev/spec/v1.2/
  (Build levels: https://slsa.dev/spec/v1.2/build-track-basics, Requirements:
  https://slsa.dev/spec/v1.2/build-requirements, Provenance format:
  https://slsa.dev/spec/v1.2/build-provenance)
- in-toto attestation framework (Statement, predicate, subject):
  https://github.com/in-toto/attestation/blob/main/spec/README.md
- GitHub, artifact attestations (concepts, states the level):
  https://docs.github.com/en/actions/concepts/security/artifact-attestations
  and the action https://github.com/actions/attest-build-provenance
- GitHub, reaching Build L3 with reusable workflows:
  https://docs.github.com/en/actions/security-for-github-actions/using-artifact-attestations/using-artifact-attestations-and-reusable-workflows-to-achieve-slsa-v1-build-level-3

## What the formats are (own words)

An in-toto **Statement** is a small JSON envelope: a list of *subjects* (artifact
name plus its digest, e.g. sha256) and a *predicate type* naming what is claimed
about them. SLSA's predicate says: this builder, running this build definition
(workflow, repo, commit, inputs), produced these subjects. The statement is
wrapped in a DSSE envelope and signed. With GitHub, the signature is a
short-lived Sigstore certificate issued against the workflow's OIDC identity,
logged in a transparency log, so the certificate itself names the repo and the
workflow file that ran. Verification therefore has three parts: the digest of the
bytes you hold matches a subject, the signature chains to the trust root, and the
identity inside the certificate is the repo/workflow you expected. The third part
is the one people skip, and it is the whole point: any repo can attest any bytes.

## SLSA v1 requirements (short)

Build track, about the producer and the platform:
(Spec anchors: Track Basics, "Build L1/L2/L3"; Requirements, "Provenance
generation" and "Isolation strength".)
- L1: provenance exists and says how the artifact was built. The spec calls it
  trivial to bypass or forge, and it may be incomplete or unsigned.
- L2: the producer builds on a hosted platform; the platform itself generates
  and signs the provenance; the CONSUMER validates its authenticity (the
  consumer duty is part of L2, so an L2 claim with no verifier is not earned).
  Focus: tampering after the build.
- L3: a hardened platform: runs cannot influence one another even inside one
  project (isolation, ephemeral environment, no cache poisoning), and the
  signing secret cannot be reached by the user-defined build steps; those steps
  also cannot inject or alter provenance fields (requirement "Provenance is
  Unforgeable", called non-falsifiable in the v0.1 draft). Focus: tampering
  during the build. The spec states L3 does not forbid a risky build or a
  self-hosted runner outside the platform's trust boundary.

Source track (reintroduced in v1.2; four levels, Source L1 version controlled,
L2 preserved history plus source provenance, L3 enforced organisational
controls, L4 required code review; spec: Source Track "Source L1..L4"): it is about the revision, not the build. Status: young,
platform support is partial (branch protection / rulesets give the raw material;
there is no common source-provenance attestation to verify yet).

Honest note on the track name: Build L3 is a property of the PLATFORM plus how
you call it. GitHub's concepts page ("SLSA levels for artifact attestations")
says artifact attestations by themselves give Build L2, and that a reusable
workflow, which isolates the build from the calling workflow, is the route to
Build L3; its reusable-workflow page adds that the verifier then needs
`--signer-workflow` or `--signer-repo` naming the reusable workflow.

## Mapping: what a generated repo achieves today

Evidence paths are relative to `prod-new/template/`.

| # | Requirement (SLSA v1) | Status | Evidence |
|---|---|---|---|
| B-L1.1 | Producer follows a consistent build process (spec, Build L1 producer duty) | MET | one scripted build: `.github/workflows/pr.yaml:321` (`go build -trimpath`), image via `docker/Dockerfile` |
| B-L1.2 | Provenance exists | MET (PR events only) | `.github/workflows/pr.yaml:310-325` `attest-build` job, `actions/attest-build-provenance` |
| B-L2.1 | Hosted build platform (spec requirement "Hosted", L2+) | MET | `runs-on: ubuntu-latest` (GitHub-hosted) everywhere, e.g. `pr.yaml:19` |
| B-L2.2 | Provenance generated and signed by the platform (L2 build-platform duty) | MET | OIDC keyless signing: `pr.yaml:312-315` (`id-token: write`, `attestations: write`), no stored key |
| B-L2.3 | Consumer validates the provenance (L2 consumer duty; requirement "Provenance is Authentic") | MET now (was absent) | nothing verified it until `scripts/verify-attestation.sh`, called at `pr.yaml:329` with repo and signer-workflow pins; selftest `scripts/tests/verify-attestation-selftest.sh` |
| B-L2.4 | (hardening, not a SLSA requirement) least privilege on the build token | MET | top-level `permissions: contents: read` (`ci.yaml:8`, `pr.yaml:8`, `nightly.yaml:12`), elevated scopes only on the attest job; enforced by `scripts/workflow-permissions-fitness.sh` |
| B-L2.5 | (hardening, not a SLSA requirement) build deps pinned | MET | every action at a 40-hex SHA (`ci.yaml:18`, `pr.yaml:323`), enforced by `scripts/actions-pinned-fitness.sh`; base images by digest (`docker/Dockerfile:4,30`, `scripts/image-pinned-fitness.sh`) |
| B-L3.1 | Requirement "Isolated": runs isolated, ephemeral, no cache poisoning | PLATFORM-MET for GitHub-hosted runners (a platform property; GitHub's page says attestation alone is L2, so I do not credit L3 here); no self-hosted runners in the template. Watch item: the attest job uses `setup-go` `cache: true`, and the spec's no-cache-poisoning clause is the platform's to guarantee, not the template's |
| B-L3.2 | Signing secrets unreachable from user build steps | MET for the IMAGE (2026-12-15); NOT MET for the PR binary | the image is built and attested by the reusable `.github/workflows/build-attest.yaml` (called from `ci.yaml` `docker-build`): the caller supplies inputs only, the build is `docker/build-push-action` (buildkit, which never sees the runner's OIDC token) and no `run:` build step shares the attesting job (workflow-permissions-fitness rule 9, fixture-proven RED). The PR binary's `attest-build` job is split from its build (`build-binary`) so no build step runs beside the OIDC token, but its signer workflow is `pr.yaml` itself |
| B-L3.3 | Requirement "Provenance is Unforgeable" (user steps cannot alter provenance fields) | MET for the image when verified with `--signer-workflow <owner>/<repo>/.github/workflows/build-attest.yaml` (`verify-image.sh` default); NOT MET for the binary | a PR can still edit `build-attest.yaml` in the same repo (a local reusable workflow is only as trusted as the repo's review of that file), so the L3 claim holds only with branch protection / CODEOWNERS on `.github/workflows/` and `--source-ref refs/heads/main`; the binary's verifier still pins `pr.yaml`, which the PR controls |
| S-L1..L4 | Source track | NOT ASSESSED by the template | branch protection is a repo setting, not template content; no source attestation is produced or verified |

**Level achieved (2026-12-15): Build L3 shape for the container image, Build L2
for the PR-built binary.** The image path (build and attest in the reusable
`build-attest.yaml`, verified with `--signer-workflow` on that path, release ref
pinned, self-hosted runners denied) has the structure L3 needs. Still NOT earned
as a complete L3 claim: (a) the reusable workflow lives in the same repo, so its
integrity rests on review/branch protection of `.github/workflows/`, which the
template cannot enforce (no ruleset as code); (b) the image now has a registry digest
only on a version tag (2026-12-16: `release.yaml` calls `build-attest.yaml` with `push: true`;
`ci.yaml` still passes `push: false`), and the template ships no deploy, so what a tag
release verifies is the pushed digest, not a running workload (gap 2 is closed for the tag
path only); (c) the
isolation of runs and no cache poisoning are GitHub-hosted-runner properties we
rely on, not prove: a repo that moves the job to a self-hosted runner loses the
claim (`--deny-self-hosted-runners` refuses it at verify time); (d) the
PR binary stays L2 (signer `pr.yaml`); (e) the grype scan and the
attestation verifier run repo scripts, so they sit in separate read-only jobs
(`scan`, `verify-attest`) and never share a job with the attest step (rule 9);
the scan runs AFTER the attest job, so the attestation exists for an image the
scan may later reject: any push/deploy step must `needs: [scan]`. Do not claim more: the levels are
minimums across all requirements.

## Gaps to L3 and beyond (ranked by value per cost)

1. **No verification existed** (closed by this change, see below).
2. **The attested artifact is not the shipped artifact.** `pr.yaml:321` attests a
   plain binary built in a PR; the docker image is built in `ci.yaml:122-141`
   with `push: false`, so the image has no registry digest and no attestation.
   A deploy cannot verify what it runs. Fix: build-and-push by digest on the main
   push and attest the image digest (`subject-name` + `subject-digest`,
   `push-to-registry`), verify with `gh attestation verify oci://IMAGE@sha256:...`.
3. **No release workflow.** CLOSED for the image (2026-12-16, template only, NOT yet run on
   GitHub: no generated repo has pushed a tag): `prod-new/template/.github/workflows/release.yaml`
   on `v*.*.*` tags calls the reusable `release-build.yaml` (the push-and-attest twin of `build-attest.yaml`, GHCR; `packages: write`
   sits in that one signing job, so `ci.yaml`/`pr.yaml`, which call only `build-attest.yaml`, never hold it; fitness rule 10 refuses it in any workflow not tag/release-triggered, RED fixture: ci.yaml granting it), outputs the registry digest,
   and a separate read-only `verify` job runs `verify-image.sh verify ghcr.io/<repo>@<digest>
   --signer-workflow <repo>/.github/workflows/release-build.yaml` with `VERIFY_SOURCE_REF=github.ref`
   (the certificate records the TAG ref the build ran at; pinning refs/heads/main would refuse every
   release), a read-only `scan` job runs grype over the OCI tarball exported by the SAME build as the push, bound to
   the pushed digest, and a first read-only `gate` job fails unless the tagged commit is an ancestor of
   origin/main (review finding 2026-12-16, HIGH: a tag on an unreviewed branch tip would otherwise be built,
   signed and verified against its own tag); `publish` `needs: [build, verify, scan]`. `verify-image.sh check-wiring` (in `make check-fast`) now
   REQUIRES, for any workflow that pushes an image (literal `push: true`, or docker/crane/skopeo/oras
   push), a verify job that needs the pusher, passes `--signer-workflow` and is bound to
   `needs.<pusher>.outputs.digest`, a scan job bound the same way, that every job running after the push
   needs both, and (tag-triggered) that the pusher needs a reachability gate
   (selftest: 13 fixtures, one RED per missing piece). `v*` tags should also be protected by a tag
   ruleset, a repo setting the template documents but cannot apply. Limits, stated plainly: a text pass,
   so `push: ${{ expr }}` is not judged; the two-exporter build (registry image + OCI tarball in one buildx
   invocation) is not run anywhere yet and relies on buildkit >= 0.13, vuln-scan.sh fails closed on a digest
   mismatch; release-build.yaml duplicates ~60 lines of build-attest.yaml on purpose (a callee cannot
   exceed its caller, so one shared file would force `packages: write` onto ci.yaml; the two must be kept in
   step by hand) and its scan runs twice on a release; still no deploy step and no ruleset forcing tags to come from protected refs.
   Original gap, kept for the record: provenance is produced on `pull_request`, not on the
   main-branch build that would be released; a verifier at deploy has no main
   attestation to find. Fix: a `release.yaml` on tag/main push, verified with
   `--source-ref refs/heads/main` (a documented flag; a PR attestation carries a
   pull-request ref, so the pin would refuse it, which is the point).
4. **Same-job signing (L3).** DONE for the image (2026-12-15): `build-attest.yaml`
   (`workflow_call`), called from `ci.yaml`, verified with `--signer-workflow` on
   its path; `workflow-permissions-fitness` rule 9 keeps an attest step out of any
   job that runs a build. Remaining: the PR binary (`pr.yaml`) and a reusable
   workflow hosted in a separate, protected repo (the strongest form).
5. **Verification at deploy.** The template has no deploy path to hook; the
   script is written to be called there. A cluster admission policy (Sigstore
   policy-controller, Kyverno `verifyImages`) is the durable form.
6. **Non-reproducible builds** weaken the value of provenance; another front
   covers reproducible builds, deliberately not touched here.
7. **Source track:** require branch protection / rulesets with review on main and
   record it; no verifier exists in the template.
8. Attest action version was old (`v1.4.4`). DONE in the template (2026-12-15): both
   attest steps use `actions/attest` v4.2.2 at its full commit SHA (tag verified
   against the GitHub API). `prod-new`'s own repo pr.yaml (proof image) is not
   changed here.

## What was implemented

`scripts/verify-attestation.sh <artifact> --repo OWNER/REPO [--signer-workflow P]`
wraps `gh attestation verify` (override with `$ATTEST_VERIFIER`). It fails closed:
missing/empty artifact, missing verifier (exit 2), verifier failure, "no
attestations found", and a verifier that exits 0 with no output are all refusals.
`--repo` is mandatory, since an attestation from any other repo for the same bytes
must not pass. Wired at `.github/workflows/pr.yaml` (right after the attest step)
and, as a selftest, into `make check-fast` through `verify-attestation-selftest`.
The selftest drives the real script against a fake verifier (pass, fail, missing,
silent pass, bad usage, flag forwarding). Mutations proven RED: ignore the
verifier's exit code, drop the empty-verdict refusal, drop `--repo` forwarding.

Doc check (2026-12-12): every flag the script passes (`--repo`, and
`--signer-workflow` in the documented `[host/]owner/repo/path` form) exists in
the manual, and the default predicate type is already
`https://slsa.dev/provenance/v1`, so the script needs no `--predicate-type`.
The manual documents no exit-code table; the script relies only on zero versus
non-zero, which is the safe reading. No script or selftest change was needed.

Not proven: a real `gh attestation verify` round trip (needs a GitHub run; the
first PR of a generated repo exercises it, and the gh output text for "no
attestations" is matched case-insensitively but only against my recollection of
the wording; any other failing text is still refused, just reported as FAILED).

## Claims checked (retrieved 2026-12-12)

| Claim in the note | Source section | Verdict |
|---|---|---|
| Build L1/L2/L3 names and one-line focus | slsa.dev v1.2 Build Track Basics, Build L1-L3 | kept |
| L1 provenance is forgeable, may be unsigned | Track Basics, L1 Summary/Notes | kept, wording tightened |
| L2 = hosted platform generates AND signs | Track Basics, L2 Requirements | kept |
| L2 "not forgeable by someone holding secrets after the fact" | none (not in spec; L2 focus is tampering after the build) | corrected |
| Consumer authentication is an L2 requirement | Track Basics L2 "Consumer: validate the authenticity" | kept, now stated as a consumer duty |
| L3 = isolation between runs + signing secret unreachable from build steps | Track Basics L3; Requirements "Isolation strength" and "Provenance is Unforgeable" | kept, expanded (ephemeral, cache poisoning, field injection) |
| Requirement name "non-falsifiable" | Requirements, note under "Provenance is Unforgeable" (v0.1 name) | corrected to Unforgeable |
| L3 isolation is met by GitHub-hosted runners | Requirements "Isolated"; GitHub concepts page ("by itself ... Build Level 2") | corrected: platform-dependent, not credited to the template; self-hosted runners are not excluded by the spec |
| B-L2.4 / B-L2.5 / B-L1.1 listed as SLSA requirements | Requirements and Track Basics (no such items) | corrected: labelled hardening, not SLSA requirements |
| Source track has L1..L3 | Source Track, Source L1-L4 | corrected to L1-L4 |
| Build-levels URL | slsa.dev/spec/v1.2/build-levels returns 404 | corrected to build-track-basics / build-requirements |
| GitHub docs URL for attestations | old path returns 404 | corrected to the concepts page |
| "GitHub's docs state a plain step gives L2; reusable workflow gives L3" | docs.github.com concepts, "SLSA levels for artifact attestations"; reusable-workflow page | kept (now sourced) |
| Reusable workflow verified by pinned reusable identity | reusable-workflow page, Step 2 (`--signer-workflow`, `--signer-repo`); CLI manual "Understanding Verification" | kept |
| `--repo` or `--owner` is mandatory for verify | CLI manual: "at a minimum ... either --owner or --repo" | kept |
| Verifier hashes the file itself | CLI manual, `--digest-alg` default sha256, "Loading Artifacts" | kept |
| Default predicate type is SLSA provenance v1 | CLI manual, `--predicate-type` default | added |
| `--signer-workflow` accepts `owner/repo/.github/workflows/x.yaml` | CLI manual flag help `[host/]<owner>/<repo>/<path>/<to>/<workflow>` | kept |
| Exit code semantics of `gh attestation verify` | not documented in the manual | not claimed; script uses zero vs non-zero only |
| "No attestations found" output text | not documented | still unverified, as already stated |
| Predicate content is untrusted, certificate fields are not | CLI manual, "Additional Policy Enforcement" | added to the identity argument (supports pinning the signer) |
| Attest action v1.4.4 is old | action README: v4 is a wrapper over `actions/attest` | kept, detail added |
| Attest permissions `id-token`, `attestations`, `contents` | reusable-workflow page, Step 1 | kept |

Final level, re-derived: **Build L2** for the PR-built binary. L1 and L2
producer and platform duties are met (hosted GitHub runner, platform-signed
attestation by OIDC); the L2 consumer duty is met only because
`verify-attestation.sh` runs with repo and signer pins. L3 is not claimed: the
signing step shares the job with user build steps, so "Provenance is Unforgeable"
is not shown, and GitHub's own page rates a plain attestation L2.
