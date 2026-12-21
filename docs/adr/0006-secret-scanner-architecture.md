# ADR-0006: Secret scanner architecture: one gitleaks config, blunt capture-only-hex rules

Status: proposed
Date: 2026-12-21
Deciders: production-skills maintainers (security and CI owners)
Reversal level: R2 about two person-days to undo (replace the rules with another engine and re-run the bench), no data at risk, blast radius every commit and every published CI artifact

## Context

The repo is public, so a committed key or a run artifact is readable by anyone. The scanner on branch p424 (`.gitleaks.toml`, `scripts/artifact-secret-scan.sh`) runs the CI-pinned gitleaks 8.21.2 over staged changes and over the exact files an upload step publishes.

| Fact | Consequence |
|------|-------------|
| gitleaks' global allowlist (the default letters-only rule, a run of a-f) is judged against the rule's capture group, or the whole match when there is none | a rule that captures the key plus its name is judged on the name; a long run of a-f in it hides the finding, so a rule must capture ONLY the hex |
| a 64-hex key (EVM signing key shape) has no fixed prefix | it is found by a key-like word on the same line, or in the YAML name above it |
| the p424 review went 7 rounds with a new escape each time: attached-name, bare, descriptor and prefix models, then more | modelling the name/value neighbourhood does not converge |
| a zero or constant 64-hex before the real key hid it under an entropy gate | the blunt line rule has `entropy = 0` |
| the template vends the scanner to every adopter | two copies that differ mean the adopter scans less than this repo |

## Options considered

- (B) a custom Python shadow scanner beside gitleaks (reversal R3): rejected because it is a second engine with its own regex semantics, so two verdicts per file, no shared allowlist, and a bug in it is invisible to the pinned gitleaks. It also repeats the 7-round escape hunt in code nobody else reviews. The decoded and archive shadows in `artifact-secret-scan.sh` stay: they feed the same gitleaks, they do not judge.
- (C) an ML classifier (reversal R3): rejected because a score has no per-rule mutation, cannot be pinned by version byte for byte on every host, and its misses are not reproducible. It would need labelled training data this repo does not have (see the SecretBench trigger).
- (D) a commercial service (reversal R2): rejected because it sends repo and artifact content to a third party before the scan, adds a network dependency to the guard (the pre-push guard and `make check-fast` stay offline), and its rules cannot be diffed against the template.
Chosen, not rejected: (A) gitleaks rules only (reversal R2). The pinned binary is already what CI and the pre-push guard run; every rule has a mutation and a fixture.

## Decision

Adopt A: ONE `.gitleaks.toml`, `useDefault = true`, byte-identical in the repo and in `prod-new/template/.gitleaks.toml`; the selftest fails if the two differ.

- Blunt line rules capture only the hex. `prod-hex-key-line` and `prod-hex-key-line-last` flag a line holding a 64-hex run and a key-like word anywhere on it, in either order. The capture group is the hex, so gitleaks' global allowlist judges the hex alone. `prod-hex-key-multi` covers three or more runs on one line with a two-character capture, for the same reason.
- Narrow structural rules for what a line cannot show: the YAML block form (`prod-hex-key-block`, `key: |` then a hex line), the k8s env pair (`prod-k8s-env-hex-key`), URL userinfo (`prod-url-userinfo-credential`), and query parameters (`prod-url-query-credential`, `-hex`).
- The only exemptions are whole-line anchored rows with the hex as the one free part, each measured over `git ls-files` (21 findings, 10 lines, 5 groups) and each with its own mutation. An exemption nothing needs is a bypass and is not added.
- Two gates: a seeded recall benchmark (carriers planted in many shapes, every one must be found) and a decoy set (look-alikes such as `sha256:`, `commit`, lockfile `integrity`, which must not be flagged).

## Consequences

- One engine, one pinned version, one verdict; a rule change is a diff of one file, mirrored to the template by the digest check.
- The line rule is deliberately noisy on a line like `secret_digest = <64-hex>`; an owner either renames the field or adds a measured whole-line row.
- Every new escape is a new row in the bench, not a new model of the neighbourhood.
- Accepted residuals, recorded in the selftest so a change is visible:
  - Unicode lookalikes: a key-like word spelt with non-ASCII letters, or a hex digit swapped for a lookalike, is not seen.
  - Hex-of-hex: a key whose hex text is itself hex-encoded again.
  - Byte arrays: `[0x1f, 0x8b, ...]` is not a 64-hex run.
  - Short passwords: below 8 characters (assignment) or 12 (URL userinfo) are not flagged, to keep placeholders quiet.
  - A run of one repeated letter a-f (64 `a`) is dropped by the global allowlist; it cannot be a random key.

## Verification required

| Check | What |
|-------|------|
| Recall bench | every seeded carrier flagged, 100%; the bench lists its count and the file set it judged |
| Decoy set | 0 flags over the decoys and over `git ls-files` outside the measured exemption rows |
| Template parity | `cmp` of the two configs; a one-byte change to either must be RED |
| Rule mutation | deleting or narrowing each rule and each exemption row turns its selftest RED |
| Pinned version | `gitleaks protect --staged --no-banner` with 8.21.2 exits 0 on a clean tree and non-zero on a planted fake key |

Each planted failure is a mutation: apply it, see RED, revert it, see green.

## Reversal trigger

- Recall on the bench below 100%: add the carrier as a row; if the fix needs a new neighbourhood model, revisit A.
- Decoy flags above 0 that cannot be removed by a whole-line row.
- An outside labelled dataset such as SecretBench becomes available: score A against it, and revisit C if a classifier beats A at equal or lower false-positive count.
- The pinned gitleaks changes the global allowlist semantics (the reason for capture-only-hex).

## Gaps and open items

- The bench and decoy set are ours, so recall of 100% is recall on shapes we thought of; no outside number exists yet.
- The 7 rounds are counted from the p424 review thread, not from a recorded log.
- Whether `prod-hex-key-multi`'s two-character capture survives a gitleaks upgrade is untested.
