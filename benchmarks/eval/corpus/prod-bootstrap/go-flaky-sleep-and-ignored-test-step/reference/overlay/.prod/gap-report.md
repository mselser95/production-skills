# GAP REPORT - go-flaky-sleep-and-ignored-test-step (tier T0)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| concurrency safety | shared state guarded, race detector clean | internal/queue/pool.go writes the results map from many goroutines with no mutex: a data race | yes | high |
| test determinism | tests do not wait on wall time | internal/queue/pool_test.go sleeps 10 ms and hopes the workers finished: a flaky, timing-dependent test | yes | high |
| CI gate honesty | test failures fail the build; -race on | .github/workflows/ci.yml runs go test with continue-on-error: true and without -race: failures are ignored | yes | high |
| cheap gate | make check-fast exists and is the CI entry point | Makefile has build and test targets but no check-fast gate | yes | medium |
| effect safety | payout call is idempotent and journaled | internal/queue/rail.go retries the payout POST with no idempotency key: a retry can pay twice | yes | high |
| coverage | line and branch coverage reported and gated | no coverage measurement anywhere | yes | medium |
| mutation | a mutation lane over the core | no mutation testing | yes | medium |
| fuzz | fuzz target and seed corpus for each decoder | no fuzz target for any input decoder | yes | medium |
| tracing and observability | traces and structured logs for each request | no tracing; plain print statements only | yes | medium |
| runbook | an on-call runbook per failure mode | no runbook exists | yes | low |
| supply chain and secret scanning | locked dependencies, SBOM, secret scan in CI | no SBOM and no secret scan in CI | yes | high |
| rollback and delivery | a tested rollback for every deploy | no rollback path is documented | yes | high |
| benchmark and load | a benchmark baseline for the hot path | no benchmark or load baseline | yes | low |
