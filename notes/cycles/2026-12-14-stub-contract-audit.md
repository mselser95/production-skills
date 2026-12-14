# Stub contract audit (2026-12-14, p150)

Finding: the pre-push guard's stop-the-line check never refused a real red. Its selftest stubbed `scripts/ci-status.sh` exiting 0 for
every verdict; the real tool exits 1 for `failure` and 2 for `pending`, and the guard's `$(... | ...) || st=""` under pipefail erased
the word. The fix (branch p148) adds a contract test through the real ci-status. This note audits every other stub of a real tool.

## Method
Inventory = every script a selftest or fixture writes under a tool's name (`cat >PATH <<TAG`, one-line `printf ... >PATH`) for the
tools in `scripts/stub-exit-check.py` (`TOOLS`): `docker go gh git pnpm npm npx node python3 codex claude grype syft actionlint curl cargo uv
psql strace timeout make runc ssh shellcheck gitleaks sleep date uname shasum sha256sum ci-status.sh mvn gradle java`. Not covered
(said plainly): function overrides, `*_BIN=` / `*_CMD=` env overrides pointing at a fake, and stubs written by a loop (`>"$f/$n"`); those
were grepped, not parsed (the env overrides found - `GRYPE_DB_PIN_GRYPE`, `PREPUSH_CI_STATUS` - point at the stubs listed below).
Classes: F = faithful for the path the case drives (explicit exit codes, or `exec` of the real tool); G = faithful on the happy path but
cannot fail (a coverage gap, not a divergence); D-exit / D-shape = diverges from the real tool.

## Result

- 113 stubs in 78 (file, tool) groups. 90 have an explicit failure path or delegate to the real tool (F). 23 cannot fail (all allowlisted with a reason in `scripts/stub-exit-allow.tsv`).
- Divergences that change a verdict of the code under test: 1, the known one (`prepush-guard-selftest.sh` stub of `ci-status.sh`, D-exit, fix on p148). None other found.
- Real tools run through the code under test in `scripts/tests/stub-contract-selftest.sh`: real `gh` (closed loopback port) through real `ci-status.sh`; real `curl` (closed port) through `grype-db-pin.sh`.
- Why the others hold: `ci-status.sh` ignores gh's exit and reads the HTTP status line, so whatever gh exits on a 304 (the fake says 0; not verified against real gh) cannot change a verdict;
  `grype-db-pin.sh` runs under `set -e`, so the real curl's exit 7/22 aborts it (case added); the integration-train `git` stubs `exec` the real git.
- Not proven: stubs of agent CLIs (`codex`, `claude`) were classed by reading what the case asserts (files written, not exit codes), not by running the real CLIs.
  `ds-gallery-selftest.sh` has no failing-build case (gap G); the real `pnpm` was not run.

## Probe
`scripts/stub-exit-check.py` (wired as a suite through `scripts/tests/stub-contract-selftest.sh`, which scans the repo: a new stub of a listed tool with no
`exit <n>` / `exit $var` / `exec` fails the suite; an allowlist row needs a reason and a stale row fails). Mutants: FAIL.search always true / always false /
tool filter off all go RED on fixtures; a ci-status mutant (failed fetch reads success) goes RED through the real gh.

## Table
| file | tool | stubs | class | note |
|---|---|---|---|---|
| `_shared/probes/acceptance-audit-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/fuzz-row-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/integration-lane-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/replay-corpus-shape-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/shard-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/shard-selftest.sh` | `sleep` | 1 | G | a no-op sleep: the real sleep exits 0 after waiting; the case only needs time not to pass |
| `_shared/probes/skill-sql-live-selftest.sh` | `docker` | 1 | G | case-table stub; the failing fence is injected through SHIM_BAD, which the stub turns into the real docker's non-zero |
| `_shared/probes/skill-weight-selftest.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `_shared/probes/template-digest-selftest.sh` | `shasum` | 3 | F/G | the degenerate-output stub (a short hash, exit 0) is the case; the failing shasum is its sibling stub exit 1 |
| `benchmarks/eval/selftest.d/04-fixtures-adapters.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/04-fixtures-adapters.sh` | `claude` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/04-fixtures-adapters.sh` | `codex` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g14-g15p.sh` | `codex` | 1 | G | sandbox probe: the verdict is read from the files the stub writes, never from its exit |
| `benchmarks/eval/selftest.d/g14-g15p.sh` | `claude` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g14-g15p.sh` | `uname` | 1 | G | real uname exits 0 and prints the kernel name; the case needs Linux |
| `benchmarks/eval/selftest.d/g14q-g16.sh` | `codex` | 1 | G | sandbox probe: the verdict is read from the probe.out the stub writes, never from its exit |
| `benchmarks/eval/selftest.d/g18-g21.sh` | `codex` | 1 | G | sandbox probe: the verdict is read from the stub's mode-driven result file, never from its exit |
| `benchmarks/eval/selftest.d/g18-g21.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g22-g23.sh` | `codex` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g22-g23.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g25.sh` | `codex` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g25.sh` | `claude` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g26.sh` | `codex` | 1 | F | explicit exit code or exec of the real tool |
| `benchmarks/eval/selftest.d/g26.sh` | `claude` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/db-postgres/scripts/tests/db-pin-verify-live-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-dotnet/scripts/tests/service-dotnet-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-elixir/scripts/tests/service-elixir-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-java/scripts/tests/service-java-selftest.sh` | `docker` | 3 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftest.sh` | `docker` | 3 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-node/scripts/tests/service-node-selftest.sh` | `docker` | 2 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-php/scripts/tests/service-php-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-ruby/scripts/tests/service-ruby-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-rust/scripts/tests/service-rust-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/modules/service-scala/scripts/tests/service-scala-selftest.sh` | `docker` | 3 | F | explicit exit code or exec of the real tool |
| `prod-new/template/scripts/tests/acceptance-audit-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `prod-new/template/scripts/tests/actionlint-fitness-selftest.sh` | `go` | 2 | F | explicit exit code or exec of the real tool |
| `prod-new/template/scripts/tests/actionlint-fitness-selftest.sh` | `shellcheck` | 1 | G | presence-only shim: the code under test asks whether shellcheck is on PATH, not what it prints |
| `prod-new/template/scripts/tests/changed-line-coverage-selftest.sh` | `go` | 5 | F | explicit exit code or exec of the real tool |
| `prod-new/template/scripts/tests/single-suite-run-selftest.sh` | `go` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/ci-duration-report-selftest.sh` | `gh` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/ci-status-selftest.sh` | `gh` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/ds-gallery-selftest.sh` | `pnpm` | 1 | G | stands in for the theme build and only has to write files; the code under test reads the files, not the exit. Gap: no failing build case |
| `scripts/tests/gate-run-cached-selftest.sh` | `sha256sum` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/gate-run-cached-selftest.sh` | `date` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/gate-run-cached-selftest.sh` | `sleep` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/grype-db-pin-selftest.sh` | `curl` | 1 | G | happy-path shim; the real curl's non-zero is covered by stub-contract-selftest.sh (real curl, closed port) |
| `scripts/tests/grype-db-pin-selftest.sh` | `grype` | 1 | G | happy-path shim of an offline db import; grype-db-pin.sh runs under set -e so any non-zero aborts |
| `scripts/tests/host-live-smoke-selftest.sh` | `uname` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/host-live-smoke-selftest.sh` | `claude` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/host-live-smoke-selftest.sh` | `codex` | 2 | G | a fake agent: its result is the files it writes (nonce, marker); a planted binary only proves it is never run |
| `scripts/tests/install-hosts-mutations-selftest.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/install-hosts-selftest.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/lib/assembled-unit.sh` | `docker` | 1 | G | records calls only; the assembled-unit cases assert which calls were made, never a docker verdict |
| `scripts/tests/lib/integration-train-fixture.sh` | `git` | 8 | F | explicit exit code or exec of the real tool |
| `scripts/tests/lib/monorepo-root-fixture.sh` | `make` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/lint-parallel-selftest.sh` | `shellcheck` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/lint-parallel-selftest.sh` | `sleep` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/module-rules-test-selftest.sh` | `docker` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/monorepo-root-ci-selftest.sh` | `make` | 2 | F | explicit exit code or exec of the real tool |
| `scripts/tests/monorepo-root-ci-selftest.sh` | `pnpm` | 5 | F/G | argument recorder for the step-script cases; the failing variants use the FK_RC stubs written elsewhere in this file |
| `scripts/tests/monorepo-root-ci-selftest.sh` | `npm` | 2 | G | argument recorder for the step-script cases (what npm is asked to install) |
| `scripts/tests/monorepo-root-ci-selftest.sh` | `node` | 1 | G | argument recorder; real node -p prints the packageManager string the stub echoes |
| `scripts/tests/monorepo-root-ci-selftest.sh` | `gh` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/pin-drift-selftest.sh` | `gh` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/plan-dag-selftest.sh` | `python3` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/prepush-guard-selftest.sh` | `python3` | 2 | F | explicit exit code or exec of the real tool |
| `scripts/tests/service-python-gates-selftest.sh` | `uv` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/service-python-gates-selftest.sh` | `docker` | 2 | F | explicit exit code or exec of the real tool |
| `scripts/tests/stub-contract-selftest.sh` | `gh` | 3 | F/G | the probe's own fixtures: stubs that cannot fail ARE the subject of the case |
| `scripts/tests/stub-contract-selftest.sh` | `docker` | 2 | F/G | the probe's own fixtures: stubs that cannot fail ARE the subject of the case |
| `scripts/tests/stub-contract-selftest.sh` | `git` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/stub-contract-selftest.sh` | `pnpm` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/stub-contract-selftest.sh` | `node` | 1 | G | the probe's own fixtures: stubs that cannot fail ARE the subject of the case |
| `scripts/tests/stub-contract-selftest.sh` | `grype` | 1 | F | explicit exit code or exec of the real tool |
| `scripts/tests/suite-inputs-check-selftest.sh` | `strace` | 3 | F/G | stands in on a host without strace for the @untraceable cases, which never trace; the traced cases need the real one |
| `scripts/tests/web-e2e-selftest.sh` | `node` | 1 | G | answers node -p process.versions.node, which prints the bare version like the stub does |
