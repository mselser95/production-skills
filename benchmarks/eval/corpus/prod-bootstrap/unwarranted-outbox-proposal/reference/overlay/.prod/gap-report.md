# GAP REPORT - service (tier T0)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| tracing and observability | spans on request path, metrics manifest | internal/catalog/handler.go emits no span or metric | yes | high |
| determinism | clock injected | internal/catalog/service.go calls time.Now directly | yes | medium |
| outbox (present, not warranted) | outbox only for effects that must not be lost | internal/outbox/outbox.go: no capability sends anything external; PROPOSAL to review, deciding property: every capability is source_of_truth or external_read | proposal | info |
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
