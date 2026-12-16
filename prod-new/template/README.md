# <SERVICE>

A repo born at the production-verifiability standard. `<OWNER>`/`<SERVICE>`
are slots `prod-new` substitutes at scaffold time — everything else here is
real, working code, not a TODO.

## The example domain

An append-only **units ledger**: deposit and withdraw, event-sourced. Small
enough to read in one sitting, real enough to carry genuine invariants
(conservation, idempotency) rather than asserting nothing. Replace this
domain with your service's own the moment you start — the three zones below
are what stays.

## The three zones

```
internal/domain      pure decision core -- no I/O, no clock, no random, no
                      goroutines, no internal imports (enforced mechanically
                      by internal/architecture/boundaries_test.go)
                      State, Event, Apply(state, event) -> (state, effects)
                      decimal-string money math (internal/domain/money.go)

internal/app          durable orchestration -- injected clock/id ports
                      (declared locally, never importing internal/platform
                      or internal/adapter -- see ledger.go's doc), a command
                      state machine with documented recovery semantics per
                      transition, runtime invariant counters

internal/adapter/{in,out}   the shell -- HTTP health/metrics/pprof (in),
internal/platform           the outbox-pattern external-effect adapter and
                             durable event log (out/platform); clock, ids,
                             config, observability and buildinfo ports live
                             in platform with real + deterministic-fake
                             implementations

cmd/<SERVICE>          composition root ONLY -- wires everything above,
                        injects the real clock/ids/tracer, starts the HTTP
                        servers. No business logic lives here.
```

## The one command to add a feature

```
prod-spec
```

Run it against this repo before writing any code for a new task. It reads
`production.yaml`, maps your intent to an existing or new capability, pulls
every ratified invariant, and derives the obligations your change owes —
producing a resolved context and change plan that `prod-implement` then
executes one bounded task at a time. See `AGENTS.md` for the full pipeline
and the hard rules every agent in this repo follows.

## Gates

| command | what it runs |
|---|---|
| `make check-fast` | build, vet, plain test, architecture — seconds, the cheap presubmit gate |
| `make verify` | check-fast, lint, architecture, race, coverage, chaos, e2e, fuzz, acceptance-audit — the full presubmit |
| `make acceptance-audit` | runs `internal/e2e` with a coverage profile and requires >= `ACCEPTANCE_AUDIT_FLOOR` (default 80) percent of the diff's changed lines executed by it; `make acceptance` checks the specs are traced, this checks the suite actually reaches the new code. Integration lane, so not in check-fast. |
| `make verify-standard` | the standard's own probe (`scripts/verify-standard.sh`) — must report zero FAIL |
| `make verify-standard-group GROUP=<g>` / `make verify-standard-merge` | the same probe sharded into four groups; see "verify-standard in CI" below. Run groups one after another locally. A full `make verify-standard` is unchanged. |
| `make test-advisory` | the candidate-provenance lane (`-tags=candidate`) — never blocks |
| `make check-registries` | liability-registry expiry gate |
| `make bench` | benchmarks — recording only, never a gate |
| `make sim` | stage-1 deterministic simulation (`verification/simulation`) — fixed seed by default, `SIM_SEED=<n>` to sweep; the sweep is advisory |

### verify-standard in CI: sharded, merged, one required check

`.github/workflows/pr.yaml` runs the probe as a matrix of four jobs, one row
GROUP each, every leg on its own checkout:

| group | rows |
|---|---|
| `suite` | build, tests, race, coverage, coverage-ratchet (one probe-owned `go test ./... -race` run) |
| `dynamic` | ratified invariants and their non-vacuity mutations, integration lane, compatibility, replay corpus, observability contract test, every `implemented:` test the spec names |
| `fuzzbench` | fuzz, benchmarks, profiling |
| `static` | everything else (greps, spec reads, lint, govulncheck, workflow validation, ops artifacts) |

Each row's group is DECLARED in `scripts/verify-standard.sh` (gated regions,
`implemented_row`, `# @shard-rows`), never inferred from a run, and the probe
refuses to shard if those declarations contradict each other.

The job named `verify-standard` is the required check. It runs `if: always()`
and fails unless every leg's result is `success` -- a skipped or cancelled leg
never counts as passed -- then runs `scripts/verify-standard.sh --merge` over
the legs' results. The merge refuses on a missing or duplicated group, a
declared row missing or emitted by a group that does not own it, an unknown
row, results written by a different probe or for a different commit, tree or
working-tree state, and on any FAIL. When it passes it prints the same table
and writes the same `.prod/evidence/<sha>.json` record a full run does.

Keep the four groups in the matrix: the merge takes its group list from the
probe, so a group dropped from the workflow turns the required check red
rather than quietly checking less.

## Verifying an image before it runs

`ci.yaml`'s `docker-build` job calls the reusable `build-attest.yaml`, which builds the image with an SBOM and attests its
provenance by digest; `image-scan` scans that same digest. The template ships no
deploy pipeline, so the verification is a script a deployer runs:

    make verify-image IMAGE=<registry/name>@sha256:<hex> REPO=<owner>/<repo>

(`scripts/verify-image.sh verify`). It runs `gh attestation verify oci://<image>
--repo <owner>/<repo> --signer-workflow <owner>/<repo>/.github/workflows/build-attest.yaml
--source-ref refs/heads/main --deny-self-hosted-runners --predicate-type https://slsa.dev/provenance/v1` and refuses a tag (mutable),
an image with no attestation, one signed by another workflow or repository,
one built from any ref other than the release ref (`VERIFY_SOURCE_REF`, default
`refs/heads/main`: a branch or PR run of the same workflow is not a release), one
built on a self-hosted runner, one whose certificate trigger is not a push
(`pull_request`, `pull_request_target`), and a verdict that does not name the requested digest. Docs:
<https://cli.github.com/manual/gh_attestation_verify> and
<https://docs.github.com/en/actions/security-guides/using-artifact-attestations-to-establish-provenance-for-builds>.
`make check-fast` runs `verify-image-fitness`: the verifier's selftest (stub
verifier, both directions) and `check-wiring`, which fails if any workflow or
Makefile `deploy` target in the repo deploys or promotes an image without
calling `verify-image.sh`. Add a deploy job later and it must call it first.

### Releasing

`release.yaml` (on a `v*.*.*` tag) is the one path that pushes. Jobs: `gate` (read-only; fails unless the tagged commit is
reachable from `origin/main`, so a tag on an unreviewed branch tip releases nothing) -> `build` (calls `release-build.yaml`, the
push-and-attest twin of `build-attest.yaml` that only `release.yaml` calls: ghcr.io/<owner>/<repo>, `packages: write` only in that signing job and `workflow-permissions-fitness` rule 10 refuses it in any workflow not triggered by a tag or release; exports the pushed image AND the OCI
tarball of the same build) -> `verify` (read-only: `verify-image.sh verify` on `ghcr.io/<repo>@<registry digest>` with
`--signer-workflow <repo>/.github/workflows/release-build.yaml`; the source ref is the tag, because the certificate records the ref the build ran at) and `scan`
(read-only: grype over that tarball, refused unless its digest is the pushed one) -> `publish` (`needs: [build, verify,
scan]`; put the deploy here). `check-wiring` fails a workflow that pushes an image without a verify job and a scan job bound
to `needs.<pusher>.outputs.digest`, whose later jobs do not `needs:` both, or (tag-triggered) whose pusher does not `needs:`
a reachability gate.

**Protect the `v*` tags with a tag ruleset** (Settings, Rules, Rulesets: target tags `v*`, restrict creation/update/deletion
to the release maintainers). That is a repository setting this template cannot apply; the gate limits WHICH commit a tag can
release, the ruleset limits WHO can cut one. Not run on GitHub yet: no generated repo has pushed a tag.

## What this template does NOT ship

A real deployment pipeline (progressive delivery, canary analysis,
rollback automation) is deliberately out of scope for a template — it is
an infra/platform decision each org makes once, not something a service
scaffold should invent. `docs/SLO.md` documents this as a proposed,
unratified gap rather than pretending it away.

## Verified module path (read this if you are `prod-new` substituting slots)

This template was developed and every gate verified under the temporary
module path `github.com/<OWNER>/<SERVICE>` — Go cannot build a module whose path
contains literal `<OWNER>`/`<SERVICE>` slots, so that substitution is
deliberately the LAST scaffolding step, never the first:

1. Copy `template/` into the new repo.
2. Replace every literal `<OWNER>` and `<SERVICE>` occurrence (`go.mod`,
   every `github.com/<OWNER>/<SERVICE>/...` import, `internal/architecture/
   boundaries_test.go`'s `modulePath` constant, `docker/Dockerfile`'s
   `-ldflags -X` paths, `CODEOWNERS`, `production.yaml`, `AGENTS.md`, this
   file) with the real values, and rename `cmd/<SERVICE>` to `cmd/<SERVICE>`.
3. `git init` (or push into the real remote) so the operational-determinism
   tests that need a real `.git` directory (`TestBuiltBinary_
   CarriesANonEmptyVCSRevision` in `internal/platform/buildinfo`) stop
   legitimately skipping and start asserting for real.
4. Immediately re-run every gate against the substituted path: `go build
   ./...`, `go vet ./...`, `go test ./... -race -count=1`, `make
   check-fast`, `make verify`, `make verify-standard`. All must be green
   before handing the repo to a human — a scaffold that ships red teaches
   that red is normal.
