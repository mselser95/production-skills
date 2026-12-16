---
name: prod-review
description: >
  Hard senior review of a diff against its resolved context: recomputes obligations, finds gaps, audits test
  provenance; classified findings with file:line, fixes nothing. Use when an implemented change needs review
  ("review this against the contract", a PR carrying a resolved-context artifact); not for local or staged
  changes, "ready to commit", or reviews without a resolved context.
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- What it is: Orchestrator skill: hard senior review of a diff against its resolved context, with no approval bias.
- Use when: a change produced under a resolved context needs review ("review this against the contract", the post-implement step of a prod-* pipeline, or a PR whose branch carries a resolved-context artifact).
- Do not use when: there is no resolved context for the change (use the org's general review skill instead), or the user wants fixes applied (that goes back to prod-implement with these findings as input).

# prod-review — claimed vs actual, then gaps, then the deep pass

Read `references/preamble.md` first, then `references/review-depth.md` — the
audit engine: its Hard Rules, idiom layer, severity buckets, and review areas
govern every finding this skill produces. Contract artifacts follow
`references/resolved-context.md` and `references/change-plan.md` (read from
`PROD_CONTEXT_DIR`); test provenance per `references/test-provenance.md`. If
the diff's repo declares `owning_domain`, also read
`references/domain-boundaries.md` before Phase 1.

The framing matters: `prod-spec`'s interpretation is a **hint**. This skill is
the deterministic-side check that the hint matched reality, followed by an
unsparing senior review of the code itself. You are not here to like the code;
you are here to refute the claim that the contract was followed and that the
change is production-grade.

## Contract

- **Input:** the diff (branch or PR), the task's `resolved-context.yaml` and
  `change-plan.yaml` from `PROD_CONTEXT_DIR`, plus `PROD_BLOCKER_CALIBRATION`
  and `PROD_DOMAIN_CONTEXT` from `config.sh`.
- **Output:** a classified findings report (format below). No commits; no
  comments posted unless `PROD_REVIEW_POST=true`.

## Algorithm

Dispatch per `references/dispatch.md`: on large diffs, Phase 0's conventions
recon and full-file reading fan out to `prod-scout` agents (cheap); judgment
(phases 1–5 verdicts, calibration) stays on the session model. Dispatch messages follow `references/dispatch-message.md`.

### Phase 0 — Recon (before any finding exists)
Read the repo's conventions: agent/contributor docs, linter config, and the
dominant patterns in the untouched code around the diff. This feeds the idiom
layer — the single largest source of false positives is skipping this. Then
read EVERY changed file in full, not hunks.

A changed file you CANNOT read in full — generated, vendored, binary, or
larger than your context — is listed under `NOT VALIDATED` with that exact
reason and its path. It is never reviewed from its hunk instead: Hard Rule
4 exists because diff-only reading misses the contradictions that live in
the untouched part of the file, and a hunk-only pass on a file you could
not open reproduces precisely that failure while reporting coverage.

### Phase 1 — Recompute obligations from the diff
From the actual changed paths and symbols, derive independently: which zones
(core/orchestration/shell), which capabilities (which ports/adapters were
touched), which semantic events actually occurred. THEN compare with the
claimed context:
- a zone touched that the context/plan did not claim (the plan says
  shell-only and the diff edits orchestration or core; ANYTHING added to
  the pure core) → **DIVERGENCE**. This bullet exists because the phase's
  own first sentence tells you to recompute zones and the list used to
  compare everything except them.
- touched a capability not in `capabilities.touched` → **DIVERGENCE**
- semantic event occurred that the plan didn't declare → **DIVERGENCE**
- tier of touched paths higher than context `tier` → **DIVERGENCE**
- `owning_domain` declared and the diff adds a dependency crossing it that
  `crosses_domain_boundary` didn't flag → **DIVERGENCE**
Any divergence is a BLOCKER by definition — the loop optimized the wrong
contract, and everything downstream of it is unaudited.

### Phase 2 — Gap discovery
The framework checklist, applied to what the diff introduces:
- new external dependency → timeout? retry policy? failure model?
  observability? resilience scenarios in the plan?
- new state/transition → crash-here semantics? retry class? reconciled by
  what? observable outcome?
- new failure branch → distinguishable in production from existing failures?
  (a bare error return with no new signal is a gap)
- loop/fanout over a collection that used to be O(1) → benchmark scenario?
- new queue or retry loop with no declared bound or global budget → overload
  gap (dimension 26), and it stays a gap when each call's own timeout and
  retry policy is present and correct. Amplification is a property of the
  fleet, not of the call: every caller retrying its individually-bounded
  attempts at the same moment is what sustains a metastable failure after the
  trigger is gone (Bronson et al., HotOS 2021). A per-call policy answers a
  different question, so citing it here is the vacuous form of this check.
- semantic change with the spec (`PROD_SPEC_FILE`) and capability
  declarations untouched → either the spec changes or the PR asserts it
  remains complete.
- new dependency reaching another domain (`owning_domain` declared) → does it
  resolve to a `domain_gateway`-classed capability in the target's own spec?
  Unresolvable (target repo unavailable) → gap, not a pass
  (`references/domain-boundaries.md`).

**Severity of a GAP or an EVIDENCE finding.** WARNING by default; BLOCKER
only when the missing control is itself the blocker bar — an unbounded
queue or a retry loop with no global budget on a path that can lose money,
a new external effect with no idempotency strategy, a new state with no
recovery on a durable path. Phase 1 fixes DIVERGENCE at BLOCKER and Phase 3
fixes a deleted test at BLOCKER; without this line the other two classes
had no mapping at all, and `severity` is mandatory on every finding.

**A row's verdict is a claim about the REPO, and sometimes it is a claim about
the ROW.** Before filing a probe FAIL as a finding against the diff, ask whether
the row could pass at all for a repo of this shape: a row demanding a field no
format defines, a structure only one organisation's CI produces, or a dimension
with no decline branch cannot be satisfied honestly, and reporting it as the
author's defect sends them to fake it. Measured on this framework's own
scaffold, five of six probe FAILs were rows describing something other than the
code under them. When that is the case, the finding is against the probe.

### Phase 3 — Provenance audit
For every test file in the diff:
- deleted test or weakened assertion → **BLOCKER: human review required**
  (preamble §3), regardless of tier.
- new test without a provenance header → finding.
- `provenance: ratified|derived` whose `verifies:` doesn't resolve → finding
  (that header is a claim; an unresolvable claim is laundering).
- exact-value assertions with no ratified property behind them, not marked
  `pinning: true` → finding.
- coverage theater (mock-was-called assertions, re-asserted implementation
  arithmetic) → finding even when the coverage number is fine.
- **acceptance suite** (when the plan carries an acceptance spec): run
  `references/probes/acceptance-coverage.sh <spec>`; any FAIL is a
  **BLOCKER**. The audit also requires `make acceptance-audit` green on the diff (changed lines actually executed by the suite); a green `acceptance` with a red `acceptance-audit` is a BLOCKER (a green oracle over dead code, 2606.28430). A test or spec case edited by an implementer task →
  **BLOCKER** (only the author agent writes them, only against an approved
  spec). Then judge what the probe cannot: is each matrix `na:` reason true
  for this feature, does each test drive the declared surface and assert what
  `observe:` names (an acceptance test calling internals is a unit test with
  the wrong header → finding), and is every `mutation: pending
  implementation` now proven RED. When visible and held-out result files exist
  (`AC-NN PASS|FAIL` lines), run `references/probes/acceptance-gap.sh <spec>
  <visible> <held_out>`; its `verdict=BLOCKER` is a **BLOCKER**, and exit 2
  (unmeasured) is a finding, never a pass.

### Phase 4 — The deep pass
Apply every review area in `references/review-depth.md` (architecture &
boundaries, logic & bugs, data & persistence, error handling, observability,
performance, cross-boundary contracts, tests, completeness, stale docs) to
the full files read in Phase 0. Every area is checked or explicitly listed
`NOT VALIDATED` with the reason — silence is not OK. Cross-boundary changes
get their counterpart verified at its source, never assumed from compilation.

A gap you are about to raise against a mechanism nobody in the org has ever
run end to end is still a gap, but its remediation is a demo, not a code
review comment — `demos/INDEX.md` says which properties are executable today.
Name the vehicle; "add reconciliation" against a mechanism with no working
example is a finding the author cannot act on.

A load or chaos artifact in the diff is reviewed against
`references/chaos-load-framework.md`, and the first question is not whether the
numbers look right — it is whether the experiment could have FAILED. An
experiment with no executed control, a percentile from a closed-loop harness, a
steady state measured from inside the process, or a partition asserted from
`iptables`' exit code rather than from inside the pod: each is a finding, and
each has produced a green false result in this collection's own demos.

### Phase 5 — Evidence check
Every entry in `required_evidence.gates` has a corresponding green result for
THIS diff; missing evidence is a gap, not a promise. Run
`references/probes/write-mask-check.sh --base <base> --head <head>` (mask = the
context's `do_not_touch`): each `VIOLATION` line is a BLOCKER (existing test
edited, or a masked path touched); only a human's `WRITE_MASK_OVERRIDE` with
`WRITE_MASK_APPROVER` waives one, and its NOTICE line goes in the review.

## Output format

```
FINDINGS
- id: F1
  class: DIVERGENCE|GAP|PROVENANCE|EVIDENCE|CORRECTNESS
  severity: BLOCKER|WARNING|MISSING-TESTS
  where: <file:line — mandatory; no citation, no finding>
  claim: <what the context/plan/description said, if applicable>
  actual: <what the code does>
  required: <the specific remediation — actionable, one step>
NOT VALIDATED
- <area>: <why it could not be verified>
VERDICT: contract-satisfied (every area verified, no findings)
       | contract-satisfied-with-findings (<w> warnings, <m> missing-tests, <u> not-validated)
       | blocked (<n> blockers)
```

### Records and validation (before you report)

The prose above stays for humans. After the VERDICT line, emit the same
findings as ONE fenced `json` block, an object `{"schema_version": 1,
"findings": [...]}` matching `_shared/formats/review-findings.schema.json`,
one record per FINDINGS entry and per NOT VALIDATED entry. Field map:
`severity` -> `class` (`MISSING-TESTS` is spelled `MISSING TESTS` in the
record; a NOT VALIDATED entry is `class: NOT VALIDATED`, `verdict:
needs_validation`); text `class` -> `kind`; `where` -> `file` plus one
`evidence` record `{path, line, quote}` (the quote is copied from that line);
`rule` and `symbol` name the broken rule and the code symbol; `fingerprint` is
the first 16 hex of sha256 of `file|rule|symbol` (lowercased, whitespace
collapsed, no line number). A finding you hold is `verdict: confirmed`.

Example (F1 above, as a record):

```json
{"id": "F1", "fingerprint": "<16 hex>", "file": "prod-review/SKILL.md",
 "kind": "EVIDENCE", "class": "WARNING", "verdict": "confirmed",
 "rule": "evidence gate has no result", "symbol": "Phase 5",
 "claim": "Every entry in required_evidence.gates has a green result",
 "actual": "gate X has no result for this diff", "required": "run gate X",
 "evidence": [{"path": "prod-review/SKILL.md", "line": 1, "quote": "### Phase 5"}]}
```

Write the block to a scratch file and run
`python3 -I scripts/validate-findings.py --repo <repo> <file>`. A finding
that fails validation is fixed or dropped, and a record that cannot be made to
validate moves to NOT VALIDATED. Never report an unvalidated finding.

## Guardrails

- The Hard Rules of `review-depth.md` bind: default to findings; cite
  file:line always; never inflate to be safe (a false blocker teaches the
  team to ignore blockers); MISSING-TESTS on new code always survives and
  never gets challenged away.
- The idiom layer binds: a consistent house pattern is the standard; an
  enabled linter rule is CI's finding, not yours.
- You fix nothing. Findings go back to `prod-implement` (or a human).
- **Round bound:** at most 3 review rounds per change (3: a repair loop needs a
  small cap, and 5 is already the per-task cap in `prod-implement`). If round 3
  still has blockers, stop and escalate to the human with the open findings and
  the branch state; never send it back to `prod-implement` a fourth time.
- The middle verdict is not a courtesy. A run with zero blockers, eight
  warnings and four missing-tests is not `contract-satisfied`, and forcing
  it into that word is how a review with real findings gets read as a pass.
- You do not soften DIVERGENCE findings because the code "looks right" — the
  point is that nobody audited it against the right contract.

## Bail

Preamble format. Mandatory bail: no resolved-context artifact exists for the
diff → this skill does not apply; say which skill does.
