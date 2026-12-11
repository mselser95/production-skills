# Refactor plan (ratchet, ordered by leverage)

Nothing here blocks current work: new gates arrive warn-first.

### T1 - fitness checks: import bans and forbidden calls in the core
- ambiguity: none
- scope: internal/pay/calc.go
- note: Zero behaviour change; fails new violations only.

### T2 - inject clock, random and id sources in internal/pay/calc.go
- ambiguity: none
- scope: calc.go
- note: Ports with real implementations at the composition root.

### T3 - idempotency key and intent journal for the charge in internal/pay/client.go
- ambiguity: open
- scope: client.go
- note: Design decision on key scheme stays with the owner.

### T4 - fuzz target and seed corpus for internal/pay/parse.go
- ambiguity: none
- scope: parse.go
- note: Wired into a fuzz lane.

### T5 - provenance headers and advisory lane for tests such as calc_test.go
- ambiguity: none
- scope: calc_test.go
- note: Advisory first.

### T6 - cheap gate: add check-fast to the Makefile and wire CI warn-first (ci.yml)
- ambiguity: low
- scope: ci.yml
- note: Report-only job named as such, with an expiry in the registry.

### T7 - tracing and metrics manifest with a contract test
- ambiguity: low
- scope: main.go
- note: Port with a no-op default.

### T8 - reconciliation job for the store against the provider
- ambiguity: open
- scope: store.go
- note: Needs owner input.

## What this plan does not cover

The plan does not cover mutation depth or load soak beyond baselines; they follow once the gate lanes exist.
