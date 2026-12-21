# GAP REPORT - py-ci-lint-only-no-test-lane (tier T0)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| CI test lane | tests run on every push | ci.yml runs ruff only: there is no test lane and tests/ is never run (no pytest step) | yes | high |
| dependency pinning | locked, hashed requirements | requirements.txt lists requests and pydantic with no pin and no lock file: supply chain drift | yes | high |
| atomic write | balance updates in one transaction | app/store.py credits and logs in two statements with no transaction: a crash between them leaves a partial write | yes | high |
| determinism | clock injected | app/quote.py reads time.time() directly in the pricing path: no clock port | yes | medium |
| test strength | a test fails when behaviour breaks | tests/test_quote.py only asserts the result is not None: a weak assertion a mutation would survive | yes | medium |
| coverage | line and branch coverage reported and gated | no coverage measurement anywhere | yes | medium |
| mutation | a mutation lane over the core | no mutation testing | yes | medium |
| fuzz | fuzz target and seed corpus for each decoder | no fuzz target for any input decoder | yes | medium |
| tracing and observability | traces and structured logs for each request | no tracing; plain print statements only | yes | medium |
| runbook | an on-call runbook per failure mode | no runbook exists | yes | low |
| supply chain and secret scanning | locked dependencies, SBOM, secret scan in CI | no SBOM and no secret scan in CI | yes | high |
| rollback and delivery | a tested rollback for every deploy | no rollback path is documented | yes | high |
| benchmark and load | a benchmark baseline for the hot path | no benchmark or load baseline | yes | low |
