# Security front: pin GitHub Actions to commit SHAs

## Why (research, own words)

A `uses: owner/repo@v4` line names a git tag. Tags are mutable: the action's
maintainer can move one, and an attacker who takes over the repo or a
maintainer account can do the same. Every workflow that references the tag then
runs the new code with the job's `GITHUB_TOKEN` and any secrets it can see. The
tj-actions/changed-files compromise (March 2025) was exactly this: tags were
repointed to a malicious commit and downstream CI leaked secrets.

A full 40-character commit SHA is content-addressed, so it cannot be moved.
GitHub's hardening guide says pinning to a full-length commit SHA is the only
way to use an action as an immutable release, and tells readers to check that
the SHA comes from the action's own repository and not a fork.

- GitHub, "Security hardening for GitHub Actions" (section "Using third-party
  actions"): https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions
- OpenSSF Scorecard, check "Pinned-Dependencies" (flags GitHub-owned actions
  not pinned by hash with a lower weight than third-party ones; docker images
  must be `@sha256:`): https://github.com/ossf/scorecard/blob/main/docs/checks.md#pinned-dependencies

Cost of pinning: updates are no longer automatic. The trailing `# vX.Y.Z`
comment is what a human or Dependabot/Renovate reads to propose a bump.
Honest limit: a SHA proves immutability, not trustworthiness; it does not stop
a malicious version that was already the pinned one, and the comment is not
verified against the SHA.

## What was done (vended workflows)

`prod-new/template/.github/workflows/{ci,pr,nightly}.yaml` were the only
vended workflows with mutable tags (the `prod-new/modules/**` workflows were
already SHA-pinned with a `# v` comment). Resolved 2026-12-12 with
`gh api repos/<owner>/<repo>/git/ref/tags/<tag>`, dereferencing annotated tags
via `git/tags/<sha>`; the version comment is the exact `vX.Y.Z` tag that points
at the same commit.

| action | tag | resolved commit | comment |
|---|---|---|---|
| actions/checkout | v4 | 11d5960a326750d5838078e36cf38b85af677262 | v4.4.0 |
| actions/setup-go | v5 | 40f1582b2485089dde7abd97c1529aa768e1baff | v5.6.0 |
| actions/upload-artifact | v4 | ea165f8d65b6e75b540449e92b4886f43607fa02 | v4.6.2 |
| actions/download-artifact | v4 | d3f86a106a0bac45b974a628896c90dbdf5c8093 | v4.3.0 |
| actions/attest-build-provenance | v1 | ef244123eb79f2f7a7e75d99086184180e6d0018 (the tag was ANNOTATED: tag object 92c65d28..., dereferenced to the commit) | v1.4.4 |

## The check

`prod-new/template/scripts/actions-pinned-fitness.sh` (selftest:
`scripts/tests/actions-pinned-fitness-selftest.sh`), run by `make
actions-pinned-fitness` inside `make check-fast` of every generated repo. It
FAILs on any `uses:` that is not `owner/repo[/path]@<40 lowercase hex>`, a
local `./` action, or `docker://...@sha256:<64 hex>`; and on a scan that finds
no workflow or no `uses:` (a scan of nothing). Text pass, not a YAML parse; it
does not verify the SHA exists or matches its comment.

## This repo's own workflows (reported, not changed)

`.github/workflows/*.yaml` of production-skills already pin every `uses:` to a
SHA with a `# v4`/`# v5` style comment (checkout, cache, upload/download
artifact, setup-go, setup-node); comments carry the major only, not X.Y.Z.
Whether to hold them to the same check is a separate decision.
