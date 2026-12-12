# verification/ratified — the trusted set

Human-ratified invariants as executable tests. Not agent-writable: changes
go through the ratification flow (candidates live in `.prod/ratify-queue/`).
These tests carry the T0 rule — a nondeterministic failure here is an
incident, never a quarantine (`tier-policy.yaml`: `invariant_flake_rule`).

Every test in `invariants_test.go` is named by a ratification package whose
`non_vacuity_check` applies the exact code mutation that turns it RED; the
probe re-executes it on every run. Rerun the mutation whenever the line it
names moves.
