# 2026-12-17 -- static input closure for suite-inputs rows (p390)

## Finding (scout, last 60 master commits)
188 of 217 suites in `benchmarks/suite-inputs.tsv` carry a `.` column (not yet measured), weight 4193 of ~4700 CPU-s. The content
gate therefore selects about 87% of the CPU on every commit and saves about 13%. The 29 narrow rows cost a median of 19 CPU-s per commit.

## What landed
`scripts/suite-input-closure.py` is an ADVISORY static over-approximation. It never edits a registry: only strace in CI
(`suite-inputs-check.sh`) may narrow a row. For each suite it follows, transitively, `source`/`.`, invoked repo scripts
(`bash X`, `python3 X`, `./X`, `$here/..`, `${VAR:-$here/..}`), fixture paths named literally, python imports of repo modules.
A path outside `scripts/` and `_shared/` is widened to its directory (two levels, a module to its root) because a suite also
lists and stats its data directories. A script path that does not exist today is kept (a failed stat is an input). `make` adds
`Makefile`; any `git` adds `.gitignore` and `@git`. A sibling selftest it names is an input but is not followed (a list or a message is
not a run; `--follow-selftests` turns that off). It stays `.` with a printed reason on: a glob over the repo root, find/grep -r/ls over
the root, `git ls-files|grep`, `git -C <root var>`, `--show-toplevel`, a closure wider than 120 scripts.
`scripts/tests/suite-input-closure-selftest.sh` (13 cases: source chain, invoke, fixture dir, python import, three dynamic
cases, sibling, check-measured, a mutation that drops the transitive step -> RED).

Run: `python3 -I -B scripts/suite-input-closure.py --check-measured --summary > proposals.tsv` (about 35 s, no strace).

## Numbers (master 388940f0, 60 first-parent commits, changed files = `git diff <c>^1 <c>`, weights from selftest-weights.tsv)
- Current figures (tool output at 2800b793, 219 suites): 190 unmeasured (a `.` column, weight 4199 of 4693 CPU-s), 23 narrowable; per-commit
  CPU-s over the last 60 commits: registry now 4275.8, if the 23 proposals held 3477.9 (about -19%). The first run said 49 narrowable and 3294;
  the number fell because two fixes made the tool stricter: a path word with a variable it cannot bind (632ee3c0) and a non-literal argument
  to a positional-reading script (2800b793) now force `.` instead of a path closure that missed reads.
- SAFETY: 29 suites already have a measured narrow row, 94 measured paths. Static misses (a measured path the proposal does not
  cover): 0 of 29 suites, 0 of 94 paths (re-run at 2800b793: still 0). Only 7 of the 29 get a non-`.` proposal, so that check alone is weak; the stricter
  `--check-measured --force-paths` (print the path closure even where a reason says `.`) is also 0 of 94. One miss showed up on the
  way (a failed stat of `scripts/check-registries.sh`, which does not exist in this tree) and the missing-script rule fixed it.
  The bar "zero misses" holds, but 29 rows is a small sample and the registry's narrow rows are the easy suites: the confirmation
  below is what makes a proposal usable.

## Next step (human only: `.github/**`)
A CI job that straces the PROPOSED suites to confirm. Per shard, for each suite with a proposal: write the proposed row to a scratch
tsv (path columns + the shared `@tools` row), run `scripts/suite-inputs-check.sh --tsv <scratch> <suite>` in the trace-shard plan; the
verdicts are `ok` (the proposal covers every read: it may be committed as the row), `UNDECLARED-READ` (the proposal is too narrow, the
output names the missing paths: widen it, and count it as a static miss in the next version of this script), `UNTRACED`/`TRACE-FAULT`
(no verdict). Commit only rows with `ok`; copy the TOOL columns from that CI trace output, never from the local run. Order the job by
`weight x (rate of selection)` so the heaviest suites are confirmed first.

## Confirmation tool (operator steps)
`scripts/suite-inputs-confirm.sh [--root DIR] [--tsv FILE] [<suite>...]` automates the step above: it runs the proposer, writes a scratch
tsv (each proposal plus the `tool:*` / `@git` / `@plain-strace` / `@warm-go` columns of the current real row, and the shared `@tools`
row), refuses a proposal that is `.`, calls `suite-inputs-check.sh --tsv <scratch>`, and prints per suite `CONFIRMED` with the
ready-to-paste tsv line, `KEEP-DOT` with the undeclared reads, or `UNVERIFIED` (no verdict). Without strace it exits 64: this Mac cannot run it.
It never writes `benchmarks/suite-inputs.tsv`; pasting a CONFIRMED line is a human step.
Operator steps: (1) run it on a Linux host with strace, no suite named (every unmeasured row), or (2) let CI trace the proposed rows one
at a time after master is green. Paste only CONFIRMED lines; copy the TOOL columns from the CI trace, not the local run.
One clean trace is weaker than proof for a suite that branches on env or data: it covers the path that run took. Prefer
confirming such a suite under both of its branches (or keep its row `.`) before narrowing.
Selftest: `scripts/tests/suite-inputs-confirm-selftest.sh` (stub proposer and tracer; two mutations -> RED).
