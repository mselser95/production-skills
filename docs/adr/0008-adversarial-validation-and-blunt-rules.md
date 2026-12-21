# ADR-0008: Adversarial validation and blunt rules for security controls

Status: proposed
Date: 2026-12-21
Deciders: production-skills maintainers (security-control and landing owners)
Reversal level: R1 about half a person-day to undo (drop the loop from the dispatch rules; no code or data depends on it), blast radius every change to a security control

## Context

A security control is code whose failure is silent: a bypass looks like a pass. The destructive guard, the secret scanner and the safe-write helpers all changed many times in one day. A selftest written by the implementer only covers the shapes the implementer imagined. Facts from the landing train (`landing-train-v2.md`):

| Fact | Consequence |
|------|-------------|
| the scanner chain (p400 ec4c6b2a, then p424 c0e0a379) took about 10 refinement rounds; each round closed the last bypass and the next validator found another | refining a clever rule does not converge |
| the scanner ended on a blunt `key` substring rule, and its asset allowlist was deleted because it had no effect on a full scan (107 findings unchanged at c0e0a379) | the exemption cost review and bought nothing |
| the guard launcher (p474 c3a5e62d) was bypassed 3 times (a forged `~/.cache` entry; a committed `__guardcache__` delivered by checkout); the idea was dropped and ADR-0003 (p436 0998fc43) rejected | the plain guard stays; speed does not justify a trust surface |
| p465 masking became inert after the blunt rule ed941161 (held-out 474 asks, 0 rows benefit) and was dropped | a blunt fix can make a clever one dead weight |
| `train.sh` (p433 dfba35b3) runs helpers only from its own trusted checkout | a control must not execute code the change under test can supply |
| an unquoted heredoc in a validator driver (p465v, 2026-12-21) executed guard-corpus lines in the session repo | a validator is itself a security hazard |
| brew gitleaks 8.30.1 gave 116 findings against 107 with the pinned 8.21.2, and failed an archive selftest | an unpinned tool gives false alarms and false greens |

## Options considered

- (A) Implementer selftest and mutations only (reversal R1): rejected because the author tests the shapes the author thought of; the launcher bypasses were found only by an outsider.
- (B) Keep refining until a validator finds nothing (reversal R1): rejected because the scanner needed about 10 rounds and a validator finding nothing is not proof; each exemption adds surface.
Chosen, not rejected: (C) the four-step loop below, ending in a blunt rule (reversal R1).

## Decision

Adopt C. Every change to a security control (the destructive guard, the secret scanner, safe-write helpers) goes through this loop, in order:

1. The implementer's selftest, plus one mutation per new check that turns it RED.
2. An independent adversarial validator: a fresh agent, read-only, working on `git archive` copies, with more than 100 shapes. It compares against master and reports every regression as a BLOCKER.
3. The automated security review on commit.
4. After 3 rounds on the same family, switch to a BLUNT rule instead of another refinement: an allowlist of known-safe forms, an "always ask", or deletion of the clever exemption. A blunt rule is chosen even when it asks more often; the noise ratchet (p446) measures the cost.

Validator rules:

- Never execute a corpus line. Corpus commands are data (JSON on stdin), never interpolated into a shell string.
- Every heredoc that writes a driver is quoted (`<<'EOF'`).
- `cd` into the validator's own scratch directory before running a driver, never from the session cwd.
- Use the pinned gitleaks (8.21.2) first on PATH, and verify it with `go version -m`.
- A validator never edits the tree under test; it reads archives only.

Process rules:

- One task per agent: the implementer of a control is not its validator, and neither takes a second task, so each context starts fresh.
- Helpers a control runs come from the trusted checkout, never from the branch being judged.
- A round counts per family (for example the launcher cache, the scanner path rules), not per branch.

## Consequences

- Cost: more agent runs. Each control change needs at least a validator run and a review pass; a family that reaches round 3 costs one more run for the blunt rule. This is accepted because a bypass that lands costs more than the runs.
- The blunt rule may ask or flag more; the ratchet records the noise and the owner decides later whether to refine, with a validator.
- Dropping clever features (launcher, masking, asset allowlist) loses speed or precision; the plain guard stays.
- Validator drivers are a new reviewed artifact class and carry their own quoting checks.

## Verification required

| Check | What |
|-------|------|
| Mutation per check | each new check has a mutation that turns its selftest RED; reverted, it is green |
| Validator corpus | more than 100 shapes on `git archive` copies; 0 regressions against master, else a BLOCKER |
| Driver hygiene | a planted corpus line `touch SENTINEL` must not create the sentinel; heredocs are quoted |
| Pinned tool | the validator run prints the gitleaks module version; not 8.21.2 is RED |
| Round counter | the third round on a family has no refinement commit, only a blunt rule |

## Reversal trigger

- Revisit if a bypass reaches master through a change that passed all four steps.
- Revisit if a blunt rule's noise (asks per held-out case) doubles and an owner shows a refinement a validator cannot break.
- Revisit if validator runs per control change exceed 3 for four weeks without a finding.
- Revisit if a validator ever executes a corpus line again.

## Gaps and open items

- The scanner round count (about 10) and the `key` substring and asset-allowlist deletion come from the landing notes without a single sha; the chain tips p400 ec4c6b2a and p424 c0e0a379 bound them.
- The 100-shape floor and the 3-round limit are judged from one day of work, not measured.
- No tool counts rounds per family yet; the orchestrator does it by hand.
