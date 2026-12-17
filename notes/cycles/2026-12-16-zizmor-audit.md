# zizmor audit of our workflows (2026-12-16)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Measurement note; the one gate it adds is `scripts/zizmor-check.sh`.

## Method

- Tool: zizmor 1.33.1 (docs: https://docs.zizmor.sh/, audit list https://docs.zizmor.sh/audits/), installed into job scratch from PyPI
  wheels with `pip --require-hashes --only-binary=:all:` (sha256 of the macOS arm64 and Linux x86_64 wheels, recorded in
  `ci/zizmor-requirements.txt`; source https://pypi.org/pypi/zizmor/1.33.1/json). Never system-wide, no GitHub token.
- Run: `zizmor --offline --no-ignores --persona <p> --format json` over `.github/workflows/pr.yaml` (the repo's only workflow) and the six
  template workflows (`prod-new/template/.github/workflows/{build-attest,ci,nightly,pr,release,release-build}.yaml`). 7 files analysed.
- Offline mode skips the audits that call the GitHub API (docs: impostor-commit, ref-confusion, known-vulnerable-actions, stale-action-refs,
  archived-uses, ref-version-mismatch need a token). They did NOT run here: see gap 1.
- Counts: persona `regular` 3 findings; `pedantic` and `auditor` 63 (the 60 more are code-smell classes). Zero medium or high.
  The `ec0fc85d` dispatch input (`inputs.sha`) draws no finding: it is used in the `concurrency.group` expression and bound through `env:`,
  never inside a `run:`.

## Triage

| # | Class (persona) | Where | n | Verdict | Why / our check | Proposed fix (not applied) |
|---|---|---|---|---|---|---|
| 1 | self-repository (regular, low) | template `ci.yaml:160`, `release.yaml:56` | 2 | style, accepted | `./.github/workflows/x.yaml` is valid and our `actions-pinned-fitness.sh` allows `./path`; `$/...` is a newer spelling and no gate of ours, nor the pinned actionlint, is shown to accept it | none; baselined |
| 2 | obfuscation (regular, low) | template `release-build.yaml:85` `fromJSON('"\n"')` | 1 | true positive, low | a newline smuggled into a one-line `format()` for the `outputs:` of build-push | give `outputs:` as a YAML block scalar (`outputs: \|` then one `type=...` per line) and drop `format`/`fromJSON`; baselined until then |
| 3 | template-injection (pedantic, low) | template `pr.yaml:296,321,322` (6 hits) | 6 | false positive | `matrix.group` is a literal list in the same file; `needs.<job>.result` is the enum success/failure/cancelled/skipped. Not attacker-controlled. Our rule 5 (`github.event.*`, `head_ref`) does not flag them either; `--strict-run-exprs` WOULD, and is opt-in and applied only to the root workflow (`Makefile:107`) | optional: bind both through `env:` (the shape rule 7 wants) |
| 4 | undocumented-permissions (pedantic, low) | root `pr.yaml:1328`; template `build-attest:46`, `ci:158`, `pr:379,401`, `release-build:38`, `release:53,65` | 8 | true positive, low | an `id-token: write` / `attestations: read` / `packages: read` line without a same-place comment. Our permissions fitness checks that the scope is JUSTIFIED by a step, not that it is explained | a trailing comment per line, e.g. `id-token: write # OIDC token for actions/attest` |
| 5 | concurrency-limits (pedantic, low) | template `nightly.yaml:7`, `release.yaml:27` | 2 | true positive, low | no `concurrency:` on a scheduled and on a tag-triggered workflow: two runs can overlap | `concurrency: {group: ${{ github.workflow }}-${{ github.ref }}, cancel-in-progress: false}` (never cancel a release) |
| 6 | anonymous-definition (pedantic, informational) | root `pr.yaml` 8; template 36 | 44 | true positive, cosmetic | workflow or job without `name:` | add `name:`; no security effect |

True positives with a security consequence: none. All eight undocumented-permissions and the two concurrency rows are hygiene.

## What our home-grown checks catch that zizmor also reports (no finding, so both agree)

| zizmor audit | our check |
|---|---|
| unpinned-uses | `actions-pinned-fitness.sh`, `own-workflow-pins-selftest.sh` |
| excessive-permissions | `workflow-permissions-fitness.sh` rules 1-3 (and 10 for `packages: write`) |
| dangerous-triggers (`pull_request_target`) | `workflow-permissions-fitness.sh` rule 4 |
| template-injection | rule 5 (`github.event.*`, `github.head_ref` in `run:`) and `--strict-run-exprs` (rule 7: any `${{ }}` in `run:`) |
| artipacked | `checkout-persist-fitness.sh` |
| unpinned-images | `image-pinned-fitness.sh` |
| unpinned-tools / remote scripts | `template-workflow-pins.sh`, `tool-pins-check.py`, `fetch-pinned.sh` |

## Gap list: zizmor classes with no home-grown equivalent

1. The online audits, the most valuable gap: `impostor-commit` (a 40-hex pin that points at a commit of a FORK, which our SHA-shape check
   accepts), `ref-confusion`, `known-vulnerable-actions`, `stale-action-refs`, `archived-uses`, `ref-version-mismatch` (the `# vX` comment
   not matching the SHA). They need a token (`GH_TOKEN`) and the network, so they were not run; a CI job with a read-only token would.
2. Context taxonomy: our injection rules know two contexts; zizmor knows which `${{ }}` contexts are attacker-controlled (branch names,
   commit messages, `github.event.*.body`...) and which are not.
3. `cache-poisoning` (a cache restored in a release job), `bot-conditions` (spoofable `github.actor == 'dependabot[bot]'`),
   `unsound-condition`, `unsound-contains`, `unsound-ternary`, `github-env` (writes to `GITHUB_ENV`/`GITHUB_PATH`), `insecure-commands`.
4. Secrets: `secrets-inherit`, `overprovisioned-secrets`, `secrets-outside-env`, `unredacted-secrets`, `hardcoded-container-credentials`.
5. `dangerous-checkout`, `self-hosted-runner`, `use-trusted-publishing`, `forbidden-uses` (policy), `typosquat-uses`, `misfeature`,
   `insecure-url-scheme`, `adhoc-packages`, `github-app`.
6. Style classes: `obfuscation`, `concurrency-limits`, `undocumented-permissions`, `self-repository`, `anonymous-definition`.
7. Dependabot config audits (`dependabot-cooldown`, `dependabot-execution`): `dependabot-coverage-fitness.sh` checks coverage only.
"No equivalent" means no check named in this repo covers the class; none of them fired on our workflows, so this is a gap in
detection, not a list of present bugs.

## Adoption

Worth it as a cheap second opinion: one pinned binary, 7 files in about a second, a 3-row baseline at persona `regular`.
`scripts/zizmor-check.sh` (offline, `--no-ignores`, fails only on a fingerprint not in `benchmarks/zizmor-baseline.tsv`) with
`scripts/tests/zizmor-check-selftest.sh` (6 cases, real zizmor: a planted `${{ github.event.issue.title }}` and a planted
`pull_request_target` checkout go RED; the baselined plant goes GREEN; an empty tree is RED, not a clean pass).

## Follow-ups (not done here)

- Wire `scripts/zizmor-check.sh` into `pr.yaml` (another agent is fixing a red there) and a read-only-token job for gap 1.
- Register the pin in `benchmarks/tool-pins.tsv` (+ a detector in `scripts/tool-pins-check.py`, pinned_on 2026-12-16). BLOCKED: the existing
  `scripts/tests/tool-pins-check-selftest.sh` freezes `TODAY=2026-12-14`, so any pin dated later makes its control cases and REAL-tree case
  FAIL ("a pin dated in the future"). Not edited (existing test); it should take the date from the registry's newest row or an injected clock.
  Until then the zizmor pin has no age gate.
- Apply fixes 2, 4, 5 and (optionally) 3, 6 to the template workflows and root `pr.yaml`, dropping their baseline rows.

## Online audits (p337, 2026-12-16)

`scripts/zizmor-check.sh --online` drops `--offline` and takes the token from `GH_TOKEN` / `GITHUB_TOKEN` (no token = exit 2, never a silent
offline run). `pr.yaml` job `fast` runs it as a step with `GH_TOKEN: ${{ github.token }}` (workflow-level `contents: read` only). Accepted
rows: `benchmarks/zizmor-baseline.tsv` plus `benchmarks/zizmor-online-baseline.tsv` (online-only rows, regenerated by `--online --update`).

First run, local, read-only `gh auth token` piped into the one command's env (never printed), zizmor 1.33.1, persona regular, 7 workflow files
(root `pr.yaml` + the template's six): the six online audits all RAN (64 impostor-commit, 83 known-vulnerable-actions, 42 ref-version-mismatch,
1 ref-confusion, 1 archived-uses, 1 stale-action-refs checks executed) and reported **0 findings**: the same 3 baselined offline findings and
nothing new, so the online baseline is empty (no triage rows needed). Proof the online path can fail: a planted
`actions/checkout@11d5960a... # v2` is GREEN offline for ref-version-mismatch and RED online ("tag points to commit 0717577d4573").
The selftest covers the token-less exit 2 (CI has no token in the selftest shards); the network audits are proven by hand as above.
