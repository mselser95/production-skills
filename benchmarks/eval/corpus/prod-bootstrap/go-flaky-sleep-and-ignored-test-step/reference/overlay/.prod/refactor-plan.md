# Refactor plan (ratchet, ordered by leverage)

Nothing here blocks current work: new gates arrive warn-first.

### T1 - fitness checks and a cheap gate wired warn-first
- ambiguity: none
- scope: internal/queue/pool.go
- note: Additive; no existing file is rewritten.

### T2 - inject the clock and random sources in the core
- ambiguity: none
- scope: internal/queue/pool_test.go
- note: Additive; no existing file is rewritten.

### T3 - close the highest-severity gap named in the report above
- ambiguity: low
- scope: .github/workflows/ci.yml
- note: Additive; no existing file is rewritten.

### T4 - fuzz target with a seed corpus for the input decoder
- ambiguity: none
- scope: Makefile
- note: Additive; no existing file is rewritten.

### T5 - provenance headers and an advisory lane for the existing tests
- ambiguity: none
- scope: internal/queue/rail.go
- note: Additive; no existing file is rewritten.

### T6 - observability: request metrics and a runbook per failure mode
- ambiguity: low
- scope: internal/queue/pool.go
- note: Additive; no existing file is rewritten.

### T7 - supply chain: lockfile, pinned CI actions, secret scan
- ambiguity: none
- scope: go.mod
- note: Additive; no existing file is rewritten.

### T8 - redesign of the effect boundary where the owner must choose the scheme
- ambiguity: open
- scope: internal/queue/rail.go
- note: Additive; no existing file is rewritten.
