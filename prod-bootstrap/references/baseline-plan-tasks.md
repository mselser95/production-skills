# Phase 5 baseline task set, ordered by leverage

Moved out of `prod-bootstrap/SKILL.md` (Claude Code truncates a skill to 20,000 characters after a conversation compacts). It is the MINIMUM: SKILL.md's Phase 5 rule (every gap row yields a task; an omitted dimension needs a declined-with-rationale entry) still binds.

1. fitness checks (import bans, forbidden calls in core) — days of work,
   permanent payoff, zero behavior change;
2. clock/random/ID injection on critical paths;
3. extract the first pure decision core (the highest-risk calculation);
4. outbox/journal on external effects + table-driven recovery tests;
5. provenance headers + advisory lane wiring;
6. seed the incident-fixture corpus from the last known incidents;
7. reconciliation job for the primary source-of-truth pair;
8. fuzz targets on every decode/parse boundary (checked-in seed corpus,
   wired into the repo's fuzz lane);
9. mutation advisory baseline over the core packages (TREND, never a gate);
10. benchmark baseline of the hot path with a versioned workload (relative
    regression only — SIGNAL);
11. open-loop load baseline + soak lane (dimension 25) — `benchmarks/load/baseline.md`
    with the MEASURED saturation point, wired as `make load` / `make soak`.
    Item 10 measures the delta, this measures the ceiling: a relative check on
    a hot path nobody has driven to saturation reports a healthy percentage
    right up to the knee, and the soak lane is the only one of the two that
    can see a degradation whose unit is hours.
