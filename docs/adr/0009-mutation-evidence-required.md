# ADR-0009: Mutation evidence: from advisory to required

Status: proposed
Date: 2026-12-21
Deciders: production-skills CI owners (the workflow files are theirs; agents cannot edit `.github/**`)
Reversal level: R1 about 1 person-hour to undo (set `MUTATION_PROOF_EVIDENCE` back to `advisory`), no data at risk, blast radius every master push

## Context

`scripts/evidence-record.sh` ends a CI run with a mutation-proof step (c97193ef, `MUTATION_PROOF_EVIDENCE`, default `advisory`). It reads the
runtime records `scripts/mutred-record.sh` writes (`<dir>/mutred/<sha256 of suite path>.rec`: `rc`, `red`, the number of `MUTATION-RED: <name>` lines the
suite printed in that run) and lists every suite with none. Advisory prints and exits 0; `required` fails the run.

Numbers behind the decision:

- The case-count baseline (`benchmarks/mutation-baseline.md`) counts assertions per suite. It had been read as mutation proof. It is not: a suite with 800 cases and no
  planted change to the gate under test scores high. The static check (`mutation-proof-check.sh`) only proves a mutation case EXISTS (`echo mutation` satisfies it).
- 132 suites carry static mutation cases, and all 132 are now adopted: each prints `MUTATION-RED` lines, merged across branches.
- About 96 suites are in debt (`benchmarks/mutation-proof-exempt.tsv`, kind `debt`): no mutation case at all, so no evidence can exist for them.
- Some suites run their mutations only under `--mutations`. In the default run (the one CI executes) they print no `MUTATION-RED` line, so the evidence step
  reports them as unproven although their cases are real. Those, and any suite whose "mutation" is not a real planted change (the `notreal` list), are the
  false-RED risk of turning the step on.

Advisory output nobody has to act on drifts: the step has been green by construction, so it cannot yet stop a suite from losing its proof.

## Options considered

- Stay advisory (A) (reversal R0): rejected because an advisory line cannot fail the run, so a suite can drop its last `MUTATION-RED` line and master stays green; that is the same failure the case-count baseline already produced.
- Flip to required now, debt suites excluded (B) (reversal R1): rejected because suites that run mutations only under `--mutations` would fail with a false RED on the first run, and the default-run cost of moving them is unmeasured; the first red masters would also trip stop-the-line (ADR-0001) for every pusher.
- Flip to required on a fixed date (C) (reversal R1): rejected because a date measures nothing: the default-run evidence over consecutive green masters is what shows the false-RED risk is gone, and only a rule over that evidence can be checked by a script.

## Decision

The flip waits on a measured, checkable rule, not on a date or on now.

`MUTATION_PROOF_EVIDENCE=required` turns on in CI when ALL of these hold; `scripts/mutation-evidence-readiness.sh DIR DIR DIR` prints READY or
NOT-READY with the reasons (exit 0 / 1), over the evidence stamp dir of each master run:

1. Every suite NOT in debt (and not exempt) prints at least one `MUTATION-RED` in its default run, with rc 0, measured on CI evidence over 3 consecutive green master runs (three dirs, each with `conclusion<TAB>success` in `run.tsv`).
2. No suite's default run grew more than 5 s from its mutation: each record carries `mutsecs`, the seconds the mutations add to the default run; above 5, or absent (unmeasured), is not ready.
3. The `notreal` list (`benchmarks/mutation-proof-notreal.tsv`, `suite<TAB>reason`, plus a `reviewed:YYYY-MM-DD` field the reviewer appends to each row) exists and every row is reviewed.

Debt stays outside the rule: a suite leaves debt by gaining a case, as `mutation-proof-check.sh` already enforces.

## Consequences

- Positive: a suite can no longer lose its mutation proof silently; the case-count baseline stops standing in for it.
- The flip is a one-line CI-owner change gated on a script, not a judgement call; the same script is the monitor afterwards.
- Cost: the recorder writes `mutsecs` (p650) as the run seconds minus the suite's mutation-free baseline in `benchmarks/mutation-free-secs.tsv` (the suites print no timestamps; see the header of `scripts/mutred-record.sh`); a suite with no baseline row is unmeasured, which the script answers NOT-READY. The baseline rows are measured by a human. The rows of `benchmarks/mutation-proof-notreal.tsv` must be reviewed.
- Risk: a false RED fails a master push and, through stop-the-line, blocks every pusher until it is fixed; the reversal trigger bounds that.
- The 96 debt suites stay unproven; this ADR does not shrink the debt, it only stops it from growing unnoticed.

## Reversal trigger

Go back to `advisory` if the evidence step reports more than 2 false REDs in 7 days after the flip (a false RED: the step fails a suite whose mutation case is real and
whose default run is unchanged, fixed by a registry or recorder repair and not by adding a case). Also reopen if the readiness script is NOT-READY for 14 days
with no reason shrinking (the rule is unreachable and needs rewriting, not waiting).

## Gaps and open items

- `benchmarks/mutation-free-secs.tsv` has no rows yet and the notreal rows carry no `reviewed:` field: until both are filled the readiness script cannot answer READY (owner: CI owners).
- The 5 s and 3-run thresholds are chosen, not derived; re-measure from `make ci-durations` after the first three runs.
- Human checkpoint: not yet answered; status stays `proposed` until the CI owners accept.
