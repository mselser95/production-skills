# ADR-0010: Selftests must run on restricted hosts, and must never pass by being unable to check

Status: proposed
Date: 2026-12-21
Deciders: production-skills CI owners (the workflow files are theirs; agents cannot edit `.github/**`)
Reversal level: R2 about 2 person-days to undo (drop the two ratchets and the host-incapable guards, then re-audit every selftest that asserts absence), no data at risk, blast radius every selftest author and every agent on a sandboxed host

## Context

On 2026-12-21 the agents moved into an OS sandbox (writes only under `$TMPDIR` and the repo, other processes invisible, no nested `sandbox-exec`).
The landing trains of that day (`landing-train-v2.md`, lines 200 onward) turned up two families of selftest defects.

Cannot run here (loud, fixed first):
- A bare `mktemp -d` resolves to `/var/folders`, which the sandbox denies. Hard-coded `/tmp` writes fail the same way.
- `<(...)` and `/dev/fd` need descriptors the sandbox does not give; `nohup` sub-cases cannot detach.
- Nested `sandbox-exec` (eval graders, `hosts/claude.sh`) cannot start.
- `SELFTEST_COUNT_ONLY` mode still built about 335 hardlink mutant trees (p653, 4feeb79b): the "count" mode did the full work.
  These are all handled by 61640da14 (portable scratch, no process substitution, host-incapable probes for ps, pgrep and nested sandbox; the nohup sub-case SKIPs on the host and FAILs under `CI=true`).

Cannot check here, yet passed (silent, the dangerous family):
- A blind `pgrep`/`ps` returns nothing, so every "leaves no process" case passes. Found in acceptance-audit (p681, 188fb337) and in 10 selftest files (432c2c53).
  The first guard (p695) was itself wrong: `BASHPID` inside `$( )` named the subshell, so bash 5 on Linux saw a blind lister and every guarded case would have FAILed under `CI=true` (p701, 41b6a3d9).
- Crash-vacuous mutation checks: a mutant that crashed was "caught" because the check asserted only "not the real outcome", so it printed `MUTATION-RED`. The p674 sweep found 72 such sites in the debt batches, p686 another 34 in 19 pre-existing files (top: suite-inputs-shards 5, row-catalogue 4).
- A mutation fixture that counted only because it failed to parse; in the same family candidate-lane's `red()` globs had literal quotes, so its 4 mutations were fully vacuous (p678), and mutation-baseline-selftest passed 4 "flag gone" checks vacuously on master (p651, 9184384e).

The shared failure: a check whose observer is blind or whose subject is broken reports "nothing found", which reads as pass.

## Options considered

- Skip the whole suite on a restricted host (reversal R1): rejected because a suite that skips everywhere the sandbox runs is unrun on the hosts where agents work, and CI would be the only verdict for every edit.
- Keep fixing each selftest as it breaks, with no rule (reversal R0): rejected because the same defect recurred in 10, 19 and 34 files; 72 crash-vacuous sites were found only by a sweep, and the first guard shipped with the BASHPID bug.

## Decision

1. Temp paths use templates under `$TMPDIR`: `mktemp -d "$TMPDIR/x.XXXXXX"`, never bare `mktemp`, never a literal `/tmp`, no process substitution. Enforced by the tmp-hygiene ratchet in `make lint` (20cc7688, `scripts/tmp-hygiene-check.py`, baseline plus allowlist TSVs that only shrink).
2. Any "absence means pass" check first proves its observer can see: a sentinel child must be visible to the lister before "no process" counts. Enforced by the pgrep sentinel guard and the `pgrep-usable` probe (41b6a3d9), with the guards inserted in 432c2c53.
3. A host that cannot do something gets `SKIP (host)` locally and a FAIL under `CI=true`, through the host-incapable mechanism (61640da14, applied to the absence guards by 432c2c53). Never a silent pass, never a silent skip in CI.
4. A mutation counts only if the mutant parses and its exact degraded outcome (rc and text) is asserted. Enforced by the rule, `scripts/tests/lib/mutant.sh` and the presence ratchet `scripts/mutation-parse-guard-check.py` (0948cf1f; its R46 number clashes with p569 and is to be renumbered R47 at merge), with the suite-level parse guards of 1a5048866.

## Consequences

Easier: a selftest that runs on a sandboxed Mac behaves as on Linux CI; a blind observer is a FAIL under CI instead of a green. Harder: every new selftest carries a sentinel or parse guard, and a Linux CI host that lacks a tool now fails instead of passing. Accepted knowingly: the ratchets only count presence per file, not that each case is exact.

## Reversal trigger

Reopen this ADR (owner: CI owners) if any of these holds:

1. A suite guarded under rule 2 or 3 goes red on CI for a host reason (not a defect) twice in a week: the CI image, not the rule, needs fixing first; if it cannot, move the check to a manual lane.
2. The two ratchet baselines stop shrinking over four weeks of master pushes: a file-level presence check is not driving the debt down, replace it with a per-site check.
3. A crash-vacuous or blind-observer pass is found in a file that already satisfies rule 2 or 4: the guards are insufficient, tighten the rule before adding sites.

## Gaps and open items

- Baselines still to pay down: tmp-hygiene 1086 sites (`scripts/tmp-hygiene-baseline.tsv`, 113 allowlist rows) and 167 of 178 mutation selftest files without a parse guard (`benchmarks/mutation-parse-guard-baseline.txt`, file-level presence only, per 0948cf1f). The 34 crash-vacuous sites of p686 are open.
- Rule 4's "exact outcome" half is reviewed by hand; the ratchet checks only that a parse guard precedes the verdict.
- Nested `sandbox-exec` graders still run only with `EVAL_IMPL_SANDBOX=0 EVAL_OPS_SANDBOX=0` or outside the sandbox.
- Human checkpoint (R2, below the R3 line): status stays `proposed` until the CI owners accept.
