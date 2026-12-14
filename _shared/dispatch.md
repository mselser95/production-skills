# Dispatch — how the arbitrage actually runs

The framework's economics ("expensive models orchestrate, cheap models
implement, the verifier decides") is operational, not aspirational. This file
is the routing table every orchestrator skill applies: **the session model
thinks; pinned cheap agents execute.** An orchestrator skill that does
mechanical work inline is spending flagship tokens on cheap-tier work — that is a
dispatch bug.

## The routing table

| Work | Who runs it | Model | Mechanism |
|---|---|---|---|
| Intent interpretation, resolved context, change plan (`prod-spec`) | main session | the user's session model (expensive) | inline |
| Bootstrap Q&A + synthesis (`prod-bootstrap` phases 2–5) | main session | session model | inline |
| Greenfield four questions + slot instantiation (`prod-new`) | main session | session model | inline |
| Greenfield template body generation (large scaffold builds) | `prod-implementer` agent | standard tier | subagent dispatch |
| Review judgment: divergence, calibration, verdicts (`prod-review` phases 1–5) | main session | session model | inline |
| Incident analysis + invariant candidates (`prod-incident` steps 2–5) | main session | session model | inline |
| Ratification packages, screening interpretation (`prod-curate` judgment) | main session | session model | inline |
| Repo inventories, recon sweeps, full-file reading fan-outs (bootstrap phase 1, review phase 0 on large diffs) | `prod-scout` agent | **cheap tier** | subagent dispatch (pinned in frontmatter — omit `model`) |
| One bounded change-plan task (`prod-implement`) | `prod-implementer` agent | **standard tier** — always; haiku measured 2–5× more turns and 2 of 3 NO-OK on closed-contract fixes (2026-10-02) | a FRESH subagent dispatch per task — never one agent looping over the plan, never a context-inheriting copy of the session; independent tasks in parallel |
| Read-only review of one commit/diff after an implementer hands back | `prod-validator` agent | strong tier | subagent dispatch, a FRESH call per task |
| Acceptance tests for an APPROVED spec (`kind: acceptance-author` tasks) | `prod-acceptance-author` agent | standard tier | a fresh subagent dispatch per ~8 cases, in parallel, BEFORE any implementation task; never the same agent that implements |
| Candidate test generation (`prod-test-synth`) | `prod-implementer` agent | standard tier | subagent dispatch |
| Bisects, reverts, flake repro, sweeps, rebases (`prod-ops`) | `prod-mechanic` agent | **cheap tier** | subagent dispatch |
| Screening runs: refactor-corpus replays, kata runs, mutation dedup (`prod-curate` mechanics) | `prod-mechanic` agent | cheap tier | subagent dispatch |
| Batch fan-outs (N candidates × screening, N clauses × synthesis) | workflow of the above | per row above | run a workflow — only when the user has opted into multi-agent orchestration; otherwise sequential subagent dispatches |

Tiers (cheap / standard / strong) and the dispatch, skill, workflow and background verbs are host-neutral;
`hosts.md`, Vocabulary, maps them to each host's names.

## Rules

1. **The session model is the user's choice, not the skill's.** Orchestrator
   skills never demand a specific flagship — they demand the SESSION tier.
   Upgrading/downgrading the orchestrator is the host's model switch (`hosts.md`, Vocabulary), owned by the human.
2. **Cheap agents are pinned in their definitions** (`agents/*.md`
   frontmatter), not chosen per call by the orchestrator's mood. Overriding a
   pinned model UP requires a reason stated in the dispatch message.
3. **Ambiguity picks the model; tier picks the human** (the framework's two
   axes). A T0 task with `ambiguity: none` still runs on a cheap agent —
   the human moment was the resolved context, not the typing.
4. **Dispatch messages are contracts:** a dispatched agent gets the resolved
   context (or checklist), its ONE task, the output format, and its bail
   conditions — never "figure it out". The quality of the dispatch message is
   what makes the cheap model sufficient.
5. **Results come back as data, and claims get probed.** Scouts return
   structured reports; implementers return the IMPLEMENTED evidence block or a
   BAIL; mechanics return operation outputs. The orchestrator synthesizes — it
   never re-does the work, and it never RELAYS a claim as a fact: every
   dimension a dispatch touched is re-verified by the orchestrator with
   `probes/verify-standard.sh` before it appears in any report. Relaying an
   agent's block verbatim is how a no-op port and an empty profiling section
   both shipped as "done".
6. **No recursive expensive spawns.** A cheap agent never spawns another
   agent; if its task needs judgment, it bails back to the orchestrator
   (that IS the routing working).

## Token and context budget

Measured 2026-10-02 over 672 subagent transcripts: `prod-implementer` was the
largest consumer, 2,865M input tokens over 69 runs. An agent's every turn
re-reads its whole context, so cost is turns × context and both have to stay
small. These rules are what that measurement bought; each names its share.

1. **One fresh agent per task.** 22 of 69 dispatches handed one agent the
   whole plan ("T1..T13 in order"); they were 64% of the total, peaking at
   1,182 turns and 965k tokens of context. Resetting context at each task
   boundary cut the total by 53%. Loop over tasks HERE, in the orchestrator,
   one subagent dispatch each; the implementer bails on a multi-task dispatch.
2. **Never implement in a context-inheriting copy of the session.** Such a copy inherits the parent's whole context
   (median start 170k tokens, against ~20k for a pinned agent with a
   restricted tool list) and re-reads it every turn.
3. **Send only what is relevant.** The message follows the fixed section
   order in `formats/dispatch-message.md` (static to dynamic, ~1.5k tokens
   at most; a dispatch that needs more is a task that is too big). The
   `focus:` from the change plan travels in section 2 of the message.
4. **Small tasks, run in parallel.** A task that touches more than ~3 files
   or two concerns is split at `prod-spec` time. Tasks with empty
   `depends_on` and disjoint `files` are dispatched together, each with worktree
   isolation on its subagent dispatch (on a host without it, give each task its own
   `git worktree add` checkout, or run them one at a time), and merged in plan order — smaller converges
   faster, fails cheaper, and the wall clock is the slowest task, not the sum.
5. **Model: omit the `model` parameter by default.** The subagent dispatch's `model`
   overrides the pinned frontmatter:
   the haiku-pinned scout and mechanic ran 6 times on sonnet because a dispatch passed one. Do not pass the cheap tier as `model` for implementation; `token-report` keeps BAIL
   rate and turns per model so this can be revisited with data. Pass a more expensive model only with a reason in the message.
6. **No waiting laps, no raw logs.** Agents run gates in the foreground or
   in the shell's background mode (see `hosts.md`, 'run a command in the background'), never in `sleep`/`until`/`pgrep` loops (7%
   of implementer shell commands), pipe gate output through a failure filter and
   `tail`, and prove mutations with `probes/prove-mutation.sh` — one call, one
   line. The orchestrator's `verify-standard` re-verification (Rules, item 5)
   runs once after the plan's last task, not once per task.

## What the evidence says NOT to add

- No critic or planner agents in the loop: they add roughly nothing and cost
  about 1.8x the calls (2609.04217, 2604.02460).
- No learned router: the static table above is the router (2601.07206).
- No LLM summarisation of context: truncate verbatim (CliffCompaction 2609.26779).
- No "write tests" instruction to implementers as a score lever: acceptance
  tests come from `prod-acceptance-author` (2602.07900).
- No visible-oracle-only acceptance: a green gate the agent can see is not
  evidence (2605.21384, 2606.28430).

## Landing a fan-out: one at a time per host

When several agents push to the same trunk from ONE host, land them through `scripts/land-lock.sh` (selftest
`scripts/tests/land-lock-selftest.sh`). Four rules:

1. **One landing at a time per host.** `scripts/land-lock.sh <cmd>` holds a host-wide lock (noclobber file, dead-pid reclaim, a live
   holder is warned about after `LAND_LOCK_STALE_MIN` minutes, never stolen; `LAND_LOCK_DIR` picks a directory every pusher shares)
   across fetch, merge, the stale suites and the push. While it is held trunk does not move, so fresh stamps stay fresh.
2. **Slow work BEFORE the lock.** Tests, lint, your own merges and fixes run outside it; inside, only what the pre-push guard lists as
   stale, run directly (not behind the slot limiter: the holder must not queue behind non-landing work). A merge conflict means
   release, resolve outside, retake. Never hold it while waiting on CI. The exit prints the held time; use it to find a slow holder.
3. **A private `SUITE_STAMP_DIR` per agent.** Stamps live in the git common dir, shared by every worktree; one agent's merge or
   re-stamp would stale or overwrite another's.
4. **Measure finished-but-not-landed, not agent count.** The number that says the system is saturated is how many branches are done
   and parked, and for how long. Ten agents busy is not a symptom; seven done branches waiting hours is.

Why, from `notes/cycles/2026-12-14-landing-throughput.md` (48 h on this repo): 181 pushes, master red 20.1% of the window, 135 re-merges
of master across 110 branches (up to 8 on one branch). Since stop-the-line the push rate was 8.0/h against a CI service time of 6.8 min,
a single-lane utilisation of rho = 0.91, where the M/M/1 wait is 72 min and the busiest hour (9/h) is past 1. Landing is a queue near
saturation: each merge invalidated the heavy-suite stamps of every waiting branch, a re-stamp took (at load 40) about 8 minutes, and
trunk moved faster than that, so branches never converged (a livelock, not a slowdown). The lock turns that into an ordinary queue:
the stamps made under it stay valid until the push.

Relation to the literature: Uber's SubmitQueue (`paper:keeping-master-green`, EuroSys 2019) keeps trunk green by testing each change
against the changes queued ahead of it, speculatively and in parallel, committing in order. Our lock is the degenerate single-lane,
non-speculative version: it takes the serial order and drops the speculation, which is the right trade while trunk checks are cheap
to re-run and the landers share one host (so a file lock is a real mutex). It also shows the paper's cost model: with rho near 1 the
queue wait explodes, so the lever is service time (the stale suites inside the lock) and parallel lanes, not more agents. When
landers span hosts, or the held section is no longer seconds, the lock should be replaced by a real merge queue.

## Escalation

A cheap agent that bails with `blocked_on: ambiguity|judgment` escalates to
the session model — once. If the session model resolves it, the task is
re-dispatched with the resolution appended to the contract. Two escalations
on one task mean the task was mis-scoped: back to `prod-spec` to re-plan, not
a third attempt.

Loop bail: a `blocked_on: loop` BAIL is re-dispatched ONCE to a fresh agent
with the parked diff as overlay and the loop's command named in the contract;
a second loop on the same task goes back to `prod-spec`.
