# s18 — selftest runtime: measurements + recon (2026-12-02; verify line numbers before use)

MEASURED (ps-ci container, 2 CPUs, quiet): whole `evidence-record.sh --run selftests` 608-717 s; sum of per-suite
durations 663 s = wall (suites run SEQUENTIALLY). CI PR #54: gate probe-selftests 1055 s; job gates 1381 s.
Per suite (s): monorepo-root 114, integration-train 75, single-suite-run 67, db-observability 59, ds-gallery 46,
lint-parallel 35, shard 34, fuzz-row 29, acceptance-audit 28, monorepo-root-ci 23, install-hosts 21,
assemble-parity 11, ds-ui 11, install-hosts-mutations 9, gate-run-cached 9; the other 52 suites ≈ 90 s.

RECON (prod-scout, static):
- Loop: evidence-record.sh:362 `for t in "${SUITES[@]}"`; per suite `run-once.sh --quiet --count "selftest:$t" --
  bash "$t"` (:384/:396); name printed BEFORE the run; FAIL returns at once (:400); summary :403.
- run-once: one `printf … >>"$RESULTS"` per record (:499-500), no lock; temp = unique mktemp; TWO `git status
  --porcelain --untracked-files=normal` per suite (tree before/after), which may take index.lock opportunistically;
  `+unstable` if the tree changed. Attest needs one trusted line per suite; duplicates with equal exit codes are
  NOT flagged (no "exactly once" guard).
- Existing pools: scripts/lint-parallel.sh (LINT_JOBS = min(4, cores) capped by cgroup cpu.max; per-file watchdog;
  ordered output; reaps its process group) — shellcheck-specific. verify-standard --group/--merge = shard
  machinery for DOWNSTREAM repos, not wired here. No generic "N things, P workers, fail closed" helper.
- Hazards for running suites concurrently: no bound fixed port; docker only faked; kills are scoped by unique
  markers/temp dirs; no writes into the real checkout FOUND (not proven for all 67); several suites read the real
  repo (`git ls-files`, `cp -R prod-new/template`, acceptance-audit copies the WHOLE checkout :457). Many suites
  use sleeps/time margins (monorepo-root, integration-train, ds-gallery, lint-parallel, acceptance-audit) →
  expect timing flakes under CPU contention: prove with repeated runs.
- CI: job gates on ubuntu-latest, no matrix, no timeout-minutes; suites run ONCE (step "make selftests + make
  check-fast"), `make evidence` attests from those lines.
- Suite list pinned by SUITE_GLOBS / SUITE_REQUIRED / resolve_suites (refuses zero), attest_selftests (a missing
  suite fails), mutation-baseline check mode (dropped suite / changed count fails). Duplicates unnoticed.
- Budget: "under a minute" only in gate-run-cached.sh's header; "≤ 15 s per check" written nowhere in the repo;
  NO gate enforces a duration; benchmarks/gate-runtime.md is stale (says selftests 17.9 s).

PLAN (mine): (1) parallel suite execution in the recorder (SELFTEST_JOBS, default min(4, cores) with the cgroup
cap; ordered output; every suite still gets its own run-once line; exactly-once guard; fail closed) → expect
~2x on 2 CPUs, ~3x on a 4-core runner. (2) CI matrix shards by measured weight, merged by the existing attest
(every suite needs its line). (3) cheapen the top four (monorepo-root 114, integration-train 75,
single-suite-run 67, db-observability 59): sleeps → handshakes, fewer template copies. (4) a duration SIGNAL
that is honest (re-record gate-runtime.md), then a budget gate once the set is near it.
