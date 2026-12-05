# s16 — integration points for the gate cache (prod-scout recon, 2026-12-03; verify line numbers before use)

- run-once.sh: `[--quiet] [--count] <id> -- <cmd>`; pass/fail = exit code only; record only when EVIDENCE_RUN_ID
  is set; `.evidence/results.tsv`, 14 TSV cols `v3|id|command|exit|duration_ms|output_sha256|utc|epoch|tree|run|
  count|evidence|env|runner` (:495). NO status other than exit code: a cache HIT has no representation
  (AWK_WF requires v3, NF==14). Command runs under `env -i` + ALLOW (:126-150; includes HOME, XDG_CACHE_HOME,
  TMPDIR; NOT GATE_CACHE*). Adding a name to ALLOW changes the `env` column and voids earlier lines.
- evidence-record.sh: GATES `"id|command"` (:133-157); suites via SUITE_GLOBS (scripts/tests/*-selftest.sh etc.),
  run as `run-once.sh --quiet --count "selftest:$t" -- bash "$t"` (:273). `--attest` already distinguishes
  `source: executed|attested` (+ `attested_from`), totals {pass, fail, executed, attested}; a line is attested
  only if id+command+tree+run id match within MAX_AGE; `probe-selftests` attested only if every suite has its own
  trusted line (:327-335). RUNNER_HELPERS (:166-170) = scripts counted as driven through the runner.
- Makefile: check-fast (:49-50) and selftests (:183-184) both go through evidence-record --run; invariants loop
  runs `bash "$t"` directly (no ids). Makefile :62 "NO CACHE. An earlier version cached clean verdicts" (lint) —
  READ THAT COMMENT before wiring: a previous verdict cache was removed on purpose.
- CI pr.yaml: pull_request + push master; job env EVIDENCE_RUN_ID; step "make selftests + make check-fast"
  (:201-218), then `make evidence` (:304-310). No actions/cache anywhere → on a fresh runner the cache is always
  cold: a CI payoff needs actions/cache (restore on PR, save only on master) or there is none.
- probe-wiring (`gates-are-driven-scripts`): a script is driven by a non-comment mention in Makefile / workflow /
  .githooks, a GATES entry, a RUNNER_HELPERS line, or the excuse table. New suites are globbed automatically;
  mutation-baseline.md is generated (`--write`), check mode fails on dropped suites / fewer cases.
- pre-commit hook: `out=$(make check-fast 2>&1)`; stdin not redirected; no EVIDENCE_RUN_ID → nothing recorded
  there. So the LOCAL payoff of the cache = pre-commit / local `make selftests` (no evidence written anyway).
- Smallest suites: template-vendored-list (55 lines), mutation-baseline (112), token-report (127; its subject
  reads $HOME), go-unit-root (184; has an `nc ` match), run-once-fail-lines (188). No per-suite timings on disk
  (benchmarks/gate-runtime.md is whole-target, 2026-08-29).
- Opus's musts: wrapper invoked with </dev/null; `^gate-cache: HIT ` recorded as attested-not-executed, never an
  executed line; 117/118/119 = did not run → fail closed; GATE_CACHE=verify on the default branch.
- Design sketch (mine, to validate): the wrapper goes OUTSIDE run-once (evidence-record's suite loop): on MISS it
  runs `run-once … -- bash suite` as the gate, so the executed line is written normally; on HIT no executed line
  is written and the per-commit JSON gets `source: attested` with `attested_from: cache:<key>`. With
  EVIDENCE_RUN_ID set in CI and no restored cache, CI behaviour is unchanged (always MISS) — honest first step.

## Precedent read 2026-12-03 (Makefile ~:62-78, lint)
"NO CACHE. An earlier version cached clean verdicts. A sound cache could cover only the files that provably
source nothing, a small minority … a warm run cost about as much as a cold one; it was also the part that failed
review twice." and "four review rounds failed on predicting what shellcheck follows". SAME failure pattern as the
argv feature here (predicting what a tool reads). Consequence for wiring: the `--inputs` of a wrapped suite are a
PREDICTION of what the suite reads; a wrong prediction is a silent false pass. So: wire only a suite whose inputs
can be stated conservatively (its own file + its subject script(s) + its fixtures dir — or simply broad
directories), keep GATE_CACHE=verify on master to catch a missed input as CACHE LIE, and MEASURE the warm/cold
saving before claiming a payoff. If the conservative inputs are "most of the repo", the saving is docs-only
changes — say so and stop there.
