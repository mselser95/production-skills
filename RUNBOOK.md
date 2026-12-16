# Runbook

Every gate in this repo prints its own next step, so this file deliberately does
**not** repeat them. It holds the things a failure message cannot tell you.

## The gate is `make verify`. It is not `scripts/verify-standard.sh`.

`_shared/probes/verify-standard.sh` implements the **Go** toolchain and refuses
to run here (`detected 'unknown'`, exit 2). This repo is shell and markdown. That
refusal is correct and it is not a gap to close by vendoring the probe in — a
vendored probe that refuses to run is a gate the repo believes it has and does
not. It is edited here and executed in scaffolded repos.

| command | what it answers | ~time |
|---|---|---|
| `make check-fast` | what the pre-commit hook runs | 10s |
| `make verify` | check-fast + every selftest + TCB | 25s |
| `make evidence` | all nine gates, written to `.prod/evidence/` | 25s |

## `install.sh --verify` has three exit codes and they mean different work

| code | meaning | what to do |
|---|---|---|
| 1 | **TCB DRIFT** — installed contents differ from the manifest | Read the named files before reinstalling. This is the tamper signal. |
| 2 | **STALE INSTALL** — manifest intact, describes an OLDER source | You edited a skill and did not reinstall. `./install.sh`. Harmless and common. |
| 3 | **TCB WRITABLE** — contents right, read-only guard missing | An install interrupted between the manifest write and the chmod. `./install.sh`. |

Exit 2 is the one you will actually hit, and it is why a session can be running
an older probe than the one in your editor.

## Adding a probe

Put it in `_shared/probes/`, then **wire it into the `Makefile`**. If you do not,
`probe-wiring.sh` fails the commit — deliberately, because a gate nothing invokes
is a document that looks like a gate. Three things it will tell you about:

- naming it only in a **comment** does not count;
- a probe covered by an existing **glob** (`$(PROBES)/*-selftest.sh`) counts;
- a probe that legitimately should not run here needs a **declared exception**
  with its reason, keyed by path, and a stale one is an error.

Give it a `*-selftest.sh` next to it. `make selftests` globs them, so it needs no
registration anywhere — and CI runs `make selftests` for exactly that reason.

## Changing the template blocks your commit until you say so

`make check-fast` — what the pre-commit hook runs — includes
`scripts/template-digest.sh`, and it fails when any of the 16 vendored files
moves without `prod-new/TEMPLATE-DIGEST` moving with it. That is deliberate:
every repo scaffolded from the previous template is now behind, and the change
should be acknowledged by the person making it rather than discovered by whoever
scaffolds next.

```
make template-digest      # recompute, then commit it alongside the change
```

The gate names which files changed and how their hashes moved, so the commit
message can say what downstream repos have to do about it. **Never** regenerate
the digest to make the red go away without reading what it lists — a digest
taken to silence the report certifies a template nobody checked, which is the
same failure the provenance file warns about for re-stamping.

The digest is also the VERSION consumers pin: a scaffolded repo records
`stamped_from: production-skills@<short digest>`. It used to record `unknown` —
always, because the resolver ran `git rev-parse` inside the installed skill
directory, which install.sh produces by copying and is not a git work tree.

## Two config dirs, and both must be installed

`~/.claude-clc` and `~/.claude` each carry their own copy and manifest. Installing
into one leaves the other stale, and the stale one is whichever you are not
looking at. Reinstall both:

```
for c in ~/.claude-clc ~/.claude; do CLAUDE_CONFIG_DIR="$c" ./install.sh; done
```

## The evidence record is not in git

`.prod/evidence/*.json` is gitignored. The durable record is the CI artifact
(`evidence-<sha>`), whose provenance is the run. `.prod/evidence/README.md`
explains why, including what the filename means — `<sha>.json` is an attestation,
`dirty-<sha>-<ts>.json` explicitly is not.

## Read CI through `scripts/ci-status.sh`, never `gh run watch`

`gh run watch` polls every few seconds and `gh run view --log-failed` downloads whole logs; ten agents doing that
exhausted the 5000/h GitHub API limit twice in one day. `scripts/ci-status.sh` answers from ONE on-disk cache shared by every
caller on the host (`CI_STATUS_CACHE_DIR`, default `~/.cache/ci-status`; refused unless owned by you, not a symlink, mode 700), refreshed by at most one conditional
`gh api` request (ETag, a 304 costs no budget) per 60 s under an atomic pid lock:

- `scripts/ci-status.sh conclusion <sha>` prints `success|failure|cancelled|...|pending|unknown` (exit 0 / 1 / 2 / 3).
  `<sha>` may be any commit contained in the run's head.
- `scripts/ci-status.sh wait <sha> [--timeout S]` blocks, reading the cache and never the API faster than the TTL (exit 124 on timeout).
- `scripts/ci-status.sh failures <sha>` lists the failed jobs and their `FAIL` lines; a finished run's logs are fetched once.

`make ci-status ARGS='conclusion <sha>'` runs it. Every call prints the remaining rate budget to stderr. Proof: `scripts/tests/ci-status-selftest.sh [--mutations]`.

`ci-status.sh conclusion` answers for the newest run whose head IS the sha, else the newest whose head CONTAINS it: a green answer of the second
kind proves the combined tree, not the sha. To say which one a landing report has, run `python3 -I scripts/ci-verified-by.py verdict <sha>` (one
paginated `gh api` call, once per landed sha, never in a poll loop): `OWN-GREEN` (exit 0), `OWN-RED` (1), `PENDING` (2), `UNVERIFIED` (3) or
`VERIFIED-BY <descendant sha>` (10: the sha's own run was cancelled, a green descendant carries it). `measure --days N` prints the coverage. Proof:
`scripts/tests/ci-verified-by-selftest.sh [--mutations]`; numbers and the concurrency finding: `notes/cycles/2026-12-16-verified-by-descendant.md`.

## What is NOT enforced

**The forge requires no status check on `master`.** Measured: `branch protection`
returns 404 and both rulesets endpoints return `[]`. "Blocking" here means the
workflow goes red and a human reads it, not that the forge refuses the push.
That is a consequence of the direct-push-to-master workflow, not an oversight —
required status checks and direct pushes are mutually exclusive. Changing it is
the owner's decision; see `.prod/gap-report.md`.

## Three invariants are proposed, none ratified

`.prod/ratify-queue/*.yaml`, all `PENDING-HUMAN`. `verification/ratified/` is
empty by design: bootstrap never writes it, because "what must never happen" is
the one thing an inventory cannot infer. Each package carries a
`non_vacuity_check` whose mutation was run, not written.
