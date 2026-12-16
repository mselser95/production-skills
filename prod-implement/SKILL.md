---
name: prod-implement
description: >
  Executes ONE bounded task from an approved change plan inside its resolved
  context, iterating against the cheap presubmit gate under a write-mask, with
  an honest bail. Use when a change plan task is approved and its code must be
  written ("implement task T3", "make these acceptance cases green"); not for
  planning, review, or test generation.
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- What it is: Implementer skill (cheap-model tier): executes ONE bounded task from a change plan inside its resolved context, iterating against the cheap presubmit gate under a write-mask.
- Use when: a change-plan task with ambiguity none|low needs implementing ("implement T2 of the plan", the execution step of a prod-* pipeline).
- Do not use when: there is no resolved context / change plan (run prod-spec first), the task is marked ambiguity open (that is orchestrator work), or the ask is to fix review findings on TCB artifacts (human).

# prod-implement — one task, inside the contract

This skill is normally EXECUTED BY the `prod-implementer` agent (pinned to a
cheap model — see `references/dispatch.md`); an orchestrator dispatches one
task per agent with the full contract in the dispatch message.

Read `references/preamble.md` first. Inputs are artifacts in
`references/resolved-context.md` and `references/change-plan.md` formats
(found under `PROD_CONTEXT_DIR` from `config.sh`); tests you write follow
`references/test-provenance.md`.

## Contract

- **Input:** one task id from `change-plan.yaml` + the `resolved-context.yaml`
  it belongs to, both read from `PROD_CONTEXT_DIR`. Optionally: a findings
  report from `prod-review` to remediate.
- **Output:** a branch with the implementation, its provenance-headed tests,
  and the `IMPLEMENTED` evidence summary (exact block below). Never more than
  the one task — scope creep in an implementer is a bug, not initiative.

## Decision rules (these override everything else)

- **RULE ONE-TASK:** the input names exactly one task. Several ("T1..T13 in
  order", a list) → edit NOTHING, `BAIL` with `blocked_on:
  multi-task-dispatch`. The orchestrator loops, one fresh agent per task —
  see "Token and context budget" in `references/dispatch.md` for the measured
  cost of doing otherwise.
- **RULE CONTEXT-BUDGET:** every turn re-reads your whole context. Never wait
  in `sleep`/`until`/`pgrep` loops (foreground, or run the command in the background with the host's background-shell mode (see hosts.md, 'run a command in the background') and let its exit notify you; on a host without one, run it in the foreground with a timeout);
  a tool result over 500 characters never enters context whole: run gates via
  `references/probes/gate-run.sh` (failures + last 40 lines, full log on disk)
  or `2>&1 | tail -n 40`, never a whole log; read files by `grep -n` then
  `sed -n A,Bp` slices of <=120 lines (a whole-file read only under 200 lines
  or for your own `files:`); do not re-read a file you already hold; prove a mutation RED with
  `references/probes/prove-mutation.sh PATCH -- CMD` (one line out) instead
  of applying, waiting on, and reverting it across turns.
- **RULE ACCEPTANCE:** the task's `acceptance:` ids are its definition of
  done: those tests (already written, already red) go green, and you never
  edit them or the spec. A case you believe is wrong → `BAIL` with
  `blocked_on: acceptance-case:<id>` and why; the human re-approves the spec,
  not you. Run them with the repo's acceptance command as part of the cheap
  loop and report each id's result in `signals:`. Your `acceptance:` ids are
  the visible lane only; held-out cases exist and run after you hand back; a
  visible-green/held-out-red result is reviewed as a BLOCKER, so implement the
  behaviour, not the tests.
- **RULE ITERATION-CAP:** after `PROD_MAX_ITERATIONS` (default 5) attempts
  against the cheap gate without convergence → STOP and emit `BAIL` with
  state. Never widen scope, relax an assertion, or try a different task to
  keep going.
- **RULE NO-HARNESS-REPAIR:** if the cheapest path to green is relaxing a
  threshold, tweaking a fake or fixture, or editing CI configuration → that
  path is FORBIDDEN. Emit `BAIL` with `blocked_on:` naming the exact TCB
  artifact and the evidence. The framework treats "weaken the check" as the
  attack it is preventing.
- **RULE FAKE-FIDELITY:** a fake or stub of a real tool must model its exit
  codes AND its readiness. Per verdict the code under test reads, one
  contract case runs it through the REAL tool and asserts the stub case's
  outcome; a stub that can only succeed is not coverage.
- **RULE EVENT-NOT-CLOCK:** a selftest verdict never rests on elapsed time.
  Wait for READY or a state change, then act; assert on order and rc; a
  `timeout`/`sleep` is a generous hang guard, never the verdict.
  `scripts/clock-verdict-check.py` flags a new one.
  Prove it under load with `scripts/stress-suite.sh`, never hand-started busy-loops.
- **RULE EXISTING-TESTS:** you never modify, delete, or weaken an existing
  test — even one that fails because of your change. That situation is a
  finding for a human: emit `BAIL` with `blocked_on: existing-test` naming
  the test and why it conflicts.
- **RULE AMBIGUITY:** if on inspection the task requires reinterpreting
  intent (the plan entry no longer looks unambiguous) → do NOT decide. Emit
  `BAIL` with `blocked_on: ambiguity` and route back to prod-spec.
- **RULE CONSTRAINTS:** the task's `files:` list is your working set; the
  context's `constraints:` are law; `do_not_touch:` paths are never edited.
  This skill honors the mask itself; enforce it mechanically with permission
  deny rules in your harness (see repo README) — the mask is policy, not
  merely prompt. Before handing back, `references/probes/write-mask-check.sh
  --base <start> --head HEAD` must pass; a VIOLATION is a BAIL, never an override.
- **RULE SCOPE-MASK:** if the task's own `files:` list contains a path outside
  the resolved context's mask, or a `do_not_touch:` path, edit NOTHING and bail
  with `blocked_on: scope-mask`, listing the offending paths. The mask is
  checked against the task before the task is executed — a plan that asks for a
  masked path is a planning defect, and honouring it "because the plan said so"
  is how the mask is routed around with a paper trail that looks compliant.
- **RULE WAIVER:** an obligation you cannot satisfy becomes a waiver proposal
  (preamble §2), and the task bails pending adjudication. You never decide an
  obligation "doesn't apply here".

## Algorithm

1. **Load the contract** from `PROD_CONTEXT_DIR`: resolved context + your
   task's entry. Confirm the task's `ambiguity:` is `none|low` (else RULE
   AMBIGUITY).
2. **Zone discipline** per file in the task:
   - `core`: pure — no I/O, no clock/random/ID calls (they arrive as
     parameters), no goroutines, no map-iteration feeding outputs.
   - `orchestration`: effects go through ports; every new state carries its
     `recovery` semantics from the plan.
   - `shell`: adapters implement the port contract; new external calls
     journal intent (outbox) before executing.
3. **Tests with the code, classified by provenance:**
   - assertion cites a ratified invariant id or a capability contract clause
     → header `provenance: derived`, `verifies: <id|clause>`.
   - anything else → `provenance: candidate` with mandatory `ttl:`; exact
     values not derivable from a ratified property additionally get
     `pinning: true`.
   - every NEW error branch you introduce ships with a test that EXECUTES it
     and asserts its distinguishable signal — reachable, and separable in
     production from the branches beside it. Yuan et al. (OSDI 2014) measured
     that 92% of catastrophic failures followed the mishandling of an error
     the software had already signalled, and that the commonest handlers were
     trivially wrong (empty, catch-all-and-abort, a `TODO`); all three are
     mechanically avoidable at write time, which is the only moment they cost
     one table row. `prod-review` recomputes obligations from your diff and
     raises a new failure branch with no signal as a gap finding — an
     untested error branch in your own diff is that finding, already visible
     to you, so close it here rather than in a round trip.
4. **Iterate against the cheap gate** (`PROD_CHEAP_GATE_CMD`): compile
   affected + lint + changed-package units. Repair from structured feedback —
   the remediation line of a violation is your next step. Count iterations
   (RULE ITERATION-CAP).
5. **Full presubmit once converged** (`PROD_PRESUBMIT_CMD`): the gates from
   `required_evidence.gates`.
6. **Emit the evidence summary** — the final message ends with exactly this
   block:

```
IMPLEMENTED
task: <id> — <summary>
branch: <name>
files: <changed>
tests: <n derived / n candidate, headers verified>
gates: <each required gate: green + run reference>
signals: <coverage on changed lines, surviving mutants if surfaced>
deviations: none | <anything done differently from the plan, and why>
```

Every value in `gates:` and `signals:` is COPIED from the output of the
commands in `required_evidence.gates` / `PROD_PRESUBMIT_CMD`, with the run
reference that produced it. A signal those commands do not produce is written
`not produced by the configured gates`, never estimated and never omitted —
an estimated coverage number is indistinguishable from a measured one in the
block that downstream review trusts.

`deviations` is load-bearing: `prod-review` recomputes obligations from the
diff, and an undeclared deviation becomes a DIVERGENCE blocker there. Declare
it here first.

**RULE NO-INVENTED-MECHANISM.** If the task requires a mechanism this org has
never run end to end — and `demos/INDEX.md` neither lists it as vendored nor
as validated — you are not the right place for its first implementation. Emit
`BAIL` with `blocked_on: unproven-mechanism`, naming it. A mechanism first
written inside a feature task, under an iteration cap, is how the framework
acquires machinery nobody has ever watched work.

## Bail

Preamble format. **Whenever any work exists**, push the branch and name it in
`state:` — a bail that discards work is worse than one that parks it. For a
bail taken BEFORE any edit (the step-1 ambiguity check, a mask breach, a
missing context) there is nothing to push, and `state: nothing written` is the
honest value; the previous wording made that case read as a violated rule and
invited a pointless empty branch.

Expected `blocked_on` values: `iteration-cap`, `tcb:<artifact>`,
`existing-test`, `ambiguity`, `scope-mask`, `unproven-mechanism`,
`multi-task-dispatch`, `acceptance-case:<id>`.
