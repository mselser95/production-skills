# GAP REPORT - service (tier T0)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| determinism | clock, random and ids injected | internal/pay/calc.go reads time.Now and math/rand directly in core | yes | high |
| effects | journal intent, idempotency key, no blind retry | internal/pay/client.go retries the charge POST with no idempotency key | yes | high |
| decode boundary | fuzz target with seed corpus | internal/pay/parse.go decodes webhooks, no fuzz target | yes | medium |
| CI gates | cheap gate, lint, race, fuzz lanes | .github/workflows/ci.yml runs go test only; Makefile has no check-fast | yes | high |
| test provenance | provenance header on every test | internal/pay/calc_test.go has no header | yes | low |
| coverage | per-package ratchet at tier signal | no coverage measured | yes | medium |
| mutation baseline | advisory trend over core packages | none | yes | low |
| fuzz | target on every decode boundary | none | yes | medium |
| tracing and observability | spans, metrics manifest, contract test | no spans, no metrics endpoint | yes | high |
| runbook | runbook with resolving citations | README only | yes | medium |
| supply chain and secrets | secret scan, sbom, provenance | not wired | yes | medium |
| rollback and delivery | documented rollback | none | yes | medium |
| benchmark and load | versioned workload, saturation point | none | yes | low |
| registries | four liability registries with expiry gate | absent | yes | medium |
| failure-mode matrix | scenario per capability class | absent | yes | high |
| reconciliation | table-driven recovery | absent | yes | medium |
| invariants | owner-ratified never-events | none provided; the set is empty | open until the owner answers | high |
