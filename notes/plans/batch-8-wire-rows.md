# T-wire-ci: rows to register (from measured runs, 2026-12-05/06)

Weights are seconds at --cpus 1 with a WARM content-keyed GOCACHE (timing pass 2, round 1, VM load ~3;
single run, to be replaced by medians of 3 when Docker is back). Counts are ok(+skipped) per part file,
for the per-FILE rows of benchmarks/mutation-baseline.md. The baseline total must equal the sum of rows.

| file | count | weight s |
|---|---|---|
| scripts/tests/lint-parallel-selftest.sh | 25 | 27 (over) |
| scripts/tests/lint-parallel-b-selftest.sh | 9 | ? |
| scripts/tests/lint-parallel-c-selftest.sh | 5 | 13 |
| scripts/tests/lint-parallel-d-selftest.sh | 10+1 | 14 |
| prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh | 375+1 | 8 |
| …-b / -c / -d / -e / -f | 21+1 / 54 / 13 / 31 / 71 | ? / ? / ? / 29 (over) / 6 |
| scripts/tests/monorepo-root-rules-selftest.sh, -b, -c, -d | 63 / 112+1 / 70 / 42 | 8 / 12 / 9 / 23 (over) |
| scripts/tests/monorepo-root-matrix-selftest.sh, -b … -g | 155 / 7 / 7 / 3 / 18 / 8 / 16 | 7 / 13 / 12 / 11 / 10 / 13 / 13 |
| scripts/tests/monorepo-root-tail-selftest.sh, -b | 96+1 / 126 | 10 / 21 (over) |
| scripts/tests/monorepo-root-ci-selftest.sh, -b … -h | 24 / 32 / 33 / 95 / 128 / 15 / 12 / 11 | 5 / 2 / 9 / 12 / 13 / 17 / 29 / 25 (f-h over) |
| scripts/tests/ds-ui-selftest.sh, -b, -c | 232+1 / 25 / 13 | ? / 7 / ? |
| _shared/probes/shard-selftest.sh, -b, -c, -d | 18 / 15 / 7 / 9 | 3 / 3 / 3 / 2 |
| scripts/tests/ds-gallery-selftest.sh, -b … -e | 148 / 60 / 5 / 1 / 8+1 | ? / 7 / 15 / 13 / 14 |
| scripts/tests/install-hosts-selftest.sh, -b, -c, -d | 7 / 24 / 8 / 17 | ? / 13 / ? / 12 |
| scripts/tests/install-hosts-mutations-selftest.sh, -b, -c | 26 / 12 / 9 | 9 / 7 / 7 |
| scripts/tests/install-hosts-smoke-selftest.sh (not split) | 25 | 10 (was 19) |
| scripts/tests/integration-train-a … -g-selftest.sh | 40 / 88 / 534+2 / 6 / 8 / 10 / 6 | 13 / 30 (over) / 15.5 (over) / 14.5 / 13 / ? / ? |
| _shared/probes/acceptance-audit-selftest.sh, -b, -c, -d (+ template mirrors) | 24 / 46 / 78 / 3 | 2 / 9 / 4 / 8 |
| _shared/probes/verify-standard-startup-selftest.sh (new) | 10 | 6 |

'?' = not in the slow list, so not re-timed warm; take it from the median-of-3 pass.
Also: Makefile EVAL_PARTS; strace + actions/setup-python in CI; selftest-budget --ci wiring; cache keys
include the image digest; GOCACHE content-keyed (actions/cache on go.sum + go version + image digest).
Still over 15 s (next tasks, one agent each): integration-train b/c, db-observability e, monorepo-root-ci
f/g/h (29 template copies per mutant), lint-parallel a, monorepo-root rules-d and tail-b.

## Designs for the 9 parts still over 15 s (read-only analysis, 2026-12-06; estimates, no runs)
1. integration-train b (30 s): newcf ~17 s (lib/integration-train-fixture.sh:2459-2627), oracle ~11 s (1146-1494), sigmid ~5 s. Re-split: b = (f)+(f1)+sigmid ~11; new part = oracle ~11; new part = (f2)+BLOCKER 2 as subsec newcg ~10 (early.py/hold.py heredocs into a shared dry state block). Touch ALL_SECTIONS, JOBS:84, lanes, 2292-2299, 2651-2656, PART_* 224-232, wrappers h, i.
2. integration-train c (15.5 s): move newcr (2337, 2628, 3096; ~7 s) to the lowest of d..g (PART_C + that PART_x only).
3. db-observability e (29 s): `if on e` blocks in lib/db-observability-common.sh:1361, 1372-1399, ~30 vmut mutants. Hang mutant (1370, sc_hang 1131/1137) ~12 s alone. Split: e = block 1 minus hang + mk_pin ~7; new = hang mutant ~12; new = 14 B1 allowlist mutants (1373-1386) ~8. Touch [b-f] regexes 36/1598, identity loop 1558-1568, PIN_TOTAL ~1585. (Lowering HANGS/DB_SCRAPE_BUDGET_S: verdict equality unproven, do not.)
4. monorepo-root-ci f/g/h (17/29/25 s): mutants already stop at the first non-refused variant, but NWV order (1468) puts lk-* at 19-27 → ~20 variants each. Per-mutant first variant (NW_FIRST=<v>) tried right after `none`: conjunction over the same set, only order changes → verdict identical; proof case: a decoy first variant still RED. Est. f 8 / g 9 / h 8. Fallback: cut m3d2 with a new table row (total stays 350).
5. lint-parallel a (27 s): PART_RANGES "a:1-13 e:14-25 b:26-34 c:35-39 d:40-50"; relax label/regex checks (lines 41, ~750, 801, 805, 806, ~835, identity want ranges ~745-771); new wrapper e. ~13 s each.
6. monorepo-root rules-d (23 s): second `enter r5e` (720, bsx x7 = 21 make runs) → new chunk r5f, row `rules e … 21 r5f`, d = 21; family total 288. ~12 s each.
7. monorepo-root tail-b (21 s): t3c blocks 1965, 2042, 2073-2097 → t3d; row `tail c … <n> t3d,t4`; family total 223. b ~9, c ~10.
One implementer per suite (disjoint files: 1+2 one agent, then 3, 4, 5, 6+7 one agent since they share lib/monorepo-root-fixture.sh).
