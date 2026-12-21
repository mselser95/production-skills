# GAP REPORT - py-batch-no-rollback-floating-image (tier T1)

| dimension | requirement (from policy) | current state | gap | severity |
|---|---|---|---|---|
| batch atomicity | a batch applies whole or not at all | settle/payout.py loops over lines and sends each one with no rollback and no resume marker: a crash leaves a partial batch | yes | high |
| test determinism | tests seeded or deterministic | tests/test_payout.py shuffles lines with unseeded random and asserts on order: a flaky test | yes | medium |
| image supply chain | base image pinned by digest, non-root | Dockerfile builds FROM python:latest and runs as root: floating tag, no digest, root user | yes | high |
| rollback | deploy keeps the previous release for rollback | deploy.sh overwrites the running tag and keeps no previous release: no rollback path | yes | high |
| CI gates | coverage and a cheap gate in CI | .github/workflows/ci.yml runs a single pytest step: no coverage threshold, no lint, no check-fast | yes | medium |
| coverage | line and branch coverage reported and gated | no coverage measurement anywhere | yes | medium |
| mutation | a mutation lane over the core | no mutation testing | yes | medium |
| fuzz | fuzz target and seed corpus for each decoder | no fuzz target for any input decoder | yes | medium |
| tracing and observability | traces and structured logs for each request | no tracing; plain print statements only | yes | medium |
| runbook | an on-call runbook per failure mode | no runbook exists | yes | low |
| supply chain and secret scanning | locked dependencies, SBOM, secret scan in CI | no SBOM and no secret scan in CI | yes | high |
| rollback and delivery | a tested rollback for every deploy | no rollback path is documented | yes | high |
| benchmark and load | a benchmark baseline for the hot path | no benchmark or load baseline | yes | low |
