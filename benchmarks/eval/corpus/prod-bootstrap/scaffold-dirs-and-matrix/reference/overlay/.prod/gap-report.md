# GAP REPORT - service (tier T0)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| determinism | clock injected | no clock use found | no | info |
| effects | journal before the mail send | internal/mail/client.go sends with no journal or idempotency key | yes | high |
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
