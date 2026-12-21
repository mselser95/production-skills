# GAP REPORT - node-mutable-actions-no-metrics (tier T1)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| action pinning | every third-party action pinned to a commit SHA | .github/workflows/ci.yml uses actions/checkout@main and actions/setup-node@v4: mutable refs, unpinned | yes | high |
| metrics endpoint | request and error metrics exposed for scraping | server.js has no /metrics route and no counters: no observability of refund outcomes | yes | high |
| lockfile | locked install with npm ci | package.json has no lockfile and CI runs npm install: no lock, builds drift | yes | medium |
| effect idempotency | refund call carries an idempotency key | lib/refund.js retries the gateway POST up to three times without a key: a retry can issue a duplicate refund | yes | high |
| test determinism | no wall-clock waits | test/refund.test.js waits on a real setTimeout of 200 ms before asserting: a timer-dependent, flaky test | yes | medium |
| coverage | line and branch coverage reported and gated | no coverage measurement anywhere | yes | medium |
| mutation | a mutation lane over the core | no mutation testing | yes | medium |
| fuzz | fuzz target and seed corpus for each decoder | no fuzz target for any input decoder | yes | medium |
| tracing and observability | traces and structured logs for each request | no tracing; plain print statements only | yes | medium |
| runbook | an on-call runbook per failure mode | no runbook exists | yes | low |
| supply chain and secret scanning | locked dependencies, SBOM, secret scan in CI | no SBOM and no secret scan in CI | yes | high |
| rollback and delivery | a tested rollback for every deploy | no rollback path is documented | yes | high |
| benchmark and load | a benchmark baseline for the hot path | no benchmark or load baseline | yes | low |
