# Security front: how CI-installed tools are verified

Scope: every tool that `.github/workflows/pr.yaml` of this repo, the template's
workflows (`prod-new/template/.github/workflows/{ci,pr,nightly}.yaml`), its Makefile and
its scripts, and the modules' workflows fetch at run time. Inventory taken 2026-12-13.

## Why (research, own words)

A tool installed in CI runs with the job's token and any secret the job can read, so the
way it arrives is part of the trust base of every artifact the pipeline produces. Three
levels of assurance exist, and only the last two count:

1. By name, trusting the server: `curl https://host/x.sh | sh`, `pip install pkg==1.0`,
   an archive fetched by tag. Whoever controls the server, the account or the CDN
   decides what runs, and can change it after the review.
2. By name, with a verifier that holds a record elsewhere: `go install pkg@vX.Y.Z` is
   checked by the toolchain against the Go checksum database (a public, append-only
   log, `GOSUMDB`), so a re-published tag is refused. apt checks a signed index.
3. By content, with the digest in this repo: an archive checked with `sha256sum -c`
   against a value committed here, pip with `--require-hashes`, an action by 40-hex
   commit SHA. The digest changes only through a reviewed diff.

Guidance this follows:

- GitHub, "Security hardening for GitHub Actions": use immutable references for
  third-party code, and treat anything a workflow downloads as code it executes
  (https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions).
- OpenSSF Scorecard, check "Pinned-Dependencies": flags `curl | sh`, `pip install`
  without hashes, `go install` of an unpinned version, and downloads not followed by
  a checksum (https://github.com/ossf/scorecard/blob/main/docs/checks.md#pinned-dependencies).
- pip, "Secure installs" / `--require-hashes`: every requirement must be pinned and
  every file hashed, so a re-uploaded or swapped file fails the install
  (https://pip.pypa.io/en/stable/topics/secure-installs/).
- Go, "Module authentication" (go.dev/ref/mod#authenticating): `go install` verifies
  each module against `go.sum` or the sum database unless `GOSUMDB=off`,
  `GONOSUMCHECK`/`GOFLAGS=-insecure` are set.

Honest limits: a hash proves "the bytes I reviewed", not "good bytes"; the digests below
were copied from the vendors' own release pages and PyPI over TLS the day they were
pinned (trust on first use), and for syft and grype also recomputed from the downloaded
archive; the Go sum database protects against a changed module, not against a malicious
version that was already published.

## Inventory

`before` is `origin/master` at 27b9a041 (2026-12-13), before this change.

| # | Where | Tool | How it arrives | Integrity before | Integrity now |
|---|---|---|---|---|---|
| 1 | `.github/workflows/pr.yaml` (3 jobs) | shellcheck v0.10.0 | `curl -fsSL <release tarball> \| tar -xJf -` | NONE (TLS to GitHub only; piped straight into tar) | sha256 pinned in the step, `sha256sum -c` before `tar` |
| 2 | `.github/workflows/pr.yaml` (6 steps) | PyYAML | `pip install PyYAML==6.0.2` | WEAK (version pinned, files not) | `--require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt`, 16 wheel digests |
| 3 | `.github/workflows/pr.yaml` | uv 0.13.7 | `pip install --require-hashes -r ...uv-requirements.txt` | OK (hash pinned) | unchanged |
| 4 | `.github/workflows/pr.yaml` | actionlint v1.7.12, gitleaks v8.21.2 | `go install pkg@vX` | OK (Go sum database) | unchanged |
| 5 | `.github/workflows/pr.yaml`, template workflows | `actions/*` (checkout, setup-go, setup-node, cache, upload/download-artifact, attest) | `uses: o/r@<40-hex SHA>` | OK (all 27 `uses:` of this repo's workflow pass `actions-pinned-fitness`; the template's run it in `check-fast`; see notes/fronts/security-actions-pinning.md) | unchanged |
| 6 | `actions/setup-go`, `actions/setup-node` toolchains | Go and Node distributions | the action downloads from the vendors' manifests | RESIDUAL: the action is SHA-pinned, the toolchain archive is not hash-pinned by us (setup-go's own manifest, TLS). Go itself re-verifies modules and the `toolchain` line through the sum database | unchanged, accepted and named here |
| 7 | pr.yaml (`strace`), template | strace | `apt-get install` | OK (signed distribution index) | unchanged |
| 8 | `prod-new/template/.github/workflows/ci.yaml` (sbom job) | syft v1.54.1 | `curl .../anchore/syft/<commit>/install.sh \| sh` | WEAK: installer pinned to a commit, but a script run unread, and its own checksum file comes from the same release | release archive, sha256 pinned in the step, `sha256sum -c` before `tar` |
| 9 | `prod-new/template/scripts/vuln-scan.sh` | syft v1.54.1, grype v0.122.1 | the same two `curl \| sh` installers | WEAK, as 8 | archives by version, sha256 pinned in the script, verified before unpack |
| 10 | template `ci.yaml`, `pr.yaml`, `nightly.yaml` | golangci-lint, gosec, govulncheck, gitleaks, gremlins, actionlint | `bash scripts/retry.sh go install pkg@vX` | OK (Go sum database; retry.sh sets no `GOSUMDB`/`GOFLAGS`) | unchanged |
| 11 | `prod-new/modules/monorepo-root/.github/workflows/monorepo-ci.yml` | pnpm | `npm install --global "${pm%%+*}"` (version from `packageManager`, the `+sha512` suffix is cut off) | RESIDUAL WEAK: version-pinned, the registry is trusted; the hash that `packageManager` carries is discarded | not changed here (see open items) |
| 12 | `Makefile` (error message) | actionlint | text `go install ...actionlint@latest` shown to a developer | not a CI install, but it taught an unpinned install | message now says `@v1.7.12` (the pin of actionlint-pin-check) |

Other module workflows and Makefiles (172 files scanned with the new check, plus
the template and the repo's own) hold no `curl | sh`, no un-hashed pip and no unverified
archive. `docker pull`/`FROM` images are covered by `image-pinned-fitness` (digest).

## What was fixed

- Rows 1, 8, 9: replaced by the release archive plus a committed sha256, verified before
  it is unpacked. Digests: shellcheck v0.10.0 `linux.x86_64.tar.xz`
  `6c881ab0...cbedf87`; syft 1.54.1 `linux_amd64.tar.gz` `c069905b...dad47`; grype 0.122.1
  `linux_amd64.tar.gz` `f1ba7e29...37538` (full values in the files; syft and grype
  archives were re-downloaded and hashed locally and match the vendors' checksums files).
- Row 2: `ci/pyyaml-requirements.txt`, the Linux x86_64 wheel digests (CPython 3.8 to 3.14,
  manylinux and musllinux) of PyYAML 6.0.3 from PyPI's JSON API; the cp314 wheel (the runner's python; 6.0.2 has none and CI failed on it, hence 6.0.3) was
  downloaded with `pip download --require-hashes` to prove the file works.
- Row 12: the message.
- `scripts/template-workflow-pins.sh` (existing) keeps judging the template workflows
  and accepts the new shape (release archive + `sha256sum -c`).

## The check

`prod-new/template/scripts/tool-install-integrity-fitness.sh` (selftest:
`scripts/tests/tool-install-integrity-fitness-selftest.sh`), vendored into every generated repo
as `make tool-install-integrity-fitness` inside `make check-fast`, and run by this repo's
`make actionlint` over its own workflows, Makefile and scripts, the template's, and the
modules'. It FAILs on:

| rule | finding |
|---|---|
| `curl-pipe-shell` | curl/wget piped to `sh`/`bash`/`zsh`, `sh -c "$(curl ..)"`, `bash <(curl ..)`, pinned URL or not |
| `pip-no-hashes` | `pip install`, `python -m pip install`, `uv pip install`, `pipx install` without `--require-hashes` or `PIP_REQUIRE_HASHES` |
| `archive-no-checksum` | a download to a file (archive URL, release asset, `-o` from an https URL, `gh release download`) with no `sha256sum -c` / `shasum -a 256 -c` after it and before its first use; a download piped into `tar`/`unzip` |
| `go-install-unpinned` | `go install|run pkg@latest|main|master|HEAD` |

An excuse is a line `glob<TAB>rule<TAB>reason` in `tool-install-integrity-allowlist.tsv`
(or `--allowlist`); a line with no reason or an unknown rule fails the gate. There is no
allowlist in this repo or the template today: nothing needed one.

Proof it can fail: the selftest drives 44 crafted cases both ways, runs the real
workflows green and again with every `sha256sum -c` line deleted (RED); six mutations of the
gate itself (each rule's `fire`, the order check, the step window) each turn the selftest
RED. Run against `origin/master` as it was, the check reports 12 findings (1 pipe-to-shell
in `ci.yaml`, 2 in `vuln-scan.sh`, 3 shellcheck downloads, 6 pip installs).

Honest limits of the check: a text pass, not a shell parser; it does not prove a digest is
right or that `set -e` is in force around the check; a download hidden in a language
runtime (`python -c`, `node -e`) is not seen (the stricter `template-workflow-pins.sh`
refuses those in the template's workflows); a Dockerfile's `RUN curl` is out of scope.

## Open items

- pnpm via `npm install --global` (row 11): the `packageManager` field already carries
  the sha512 that corepack would verify; the module strips it. A fix means a verified
  `corepack`/`npm pack` + digest compare in a module that has its own selftest; left for
  its own change rather than widened here.
- Row 6, the Go and Node toolchains: accepted residual until `setup-go`/`setup-node`
  can be given a digest.
