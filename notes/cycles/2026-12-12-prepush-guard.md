# 2026-12-12 -- the pre-push guard

## The six incidents (master red four times in one day)
All were agents pushing straight to master (`git push origin HEAD:refs/heads/master`) from commits made with `--no-verify`, so the pre-commit
hook (`make check-fast`) never ran, and no cheap local check stood in its place:
1. a selftest's mutant anchored text another commit had changed (gate-hygiene-fitness: "the patch target is not in the gate");
2. the assemble golden not regenerated after template edits;
3. a parser reading another script's text broke when that text was ported (registration-parity reading probe-wiring.sh's EXCEPT table);
4. new shell code with an unguarded empty array under `set -u` (bash-portability EMPTYARR);
5. a new selftest without its `selftest-weights.tsv` / `suite-inputs.tsv` rows: every selftests shard died in evidence-record;
6. a shellcheck warning pushed before lint.

## Design
`.githooks/pre-push` (thin: reads the pushed refs, picks BASE = the remote sha, else the merge-base with `refs/remotes/<remote>/master`) calls
`scripts/prepush-guard.sh --base B --head H`. `git commit --no-verify` does not skip a pre-push hook; only `git push --no-verify` does.
The guard judges the PUSHED commit: when HEAD is not that sha, or tracked files are dirty, it checks the sha out in a throwaway worktree.
It runs, in parallel and content-scoped (`git diff BASE HEAD`), each with its time:
- registry (`scripts/prepush-registry.sh`): weights row for every resolved suite, the baseline row for the three mutation-baseline globs, a
  suite-inputs row for every ADDED selftest, the baseline **total** = its rows, `counts.py --check`. Measured on master first: 11 older suites have
  no suite-inputs row and CI is green, so that row is demanded only of a suite the push adds.
- bash-portability selftest when a `*.sh` under `_shared/` or `prod-*/` changed (19 s: the long pole);
- shellcheck `-x -S warning` on every changed `*.sh` / `.githooks/*`;
- `template-digest.sh` when `prod-new/template/**` changed, the assemble golden (`assemble-multi-unit-selftest.sh`) when `prod-new/**` changed;
- every selftest that READS a changed file: rows of `benchmarks/suite-inputs.tsv`, plus `benchmarks/prepush-extra-inputs.tsv` for suites whose
  row is the unmeasured `.` (registration-parity <- probe-wiring.sh), plus every changed selftest. Run when their summed weight is <=
  `PREPUSH_SUITE_BUDGET` (120 s CPU, 4 in parallel); otherwise listed and the push is refused until `PREPUSH_HEAVY=ok` (then skipped, said so).
A failure prints the failing lines and the exact `reproduce:` command and blocks the push. Not found / cannot run = exit 2 = blocked.

Install: `make hooks` (`git config core.hooksPath .githooks`, shared by every worktree). `make check-fast` runs
`scripts/hooks-installed-check.sh` FIRST and fails when `core.hooksPath` is not this clone's `.githooks` or a hook is not executable
(skipped under CI). `make prepush` runs the guard by hand. Test: `scripts/tests/prepush-guard-selftest.sh` (fixture repo + local bare remote).

## Measured (this host, 2026-12-12; real repo, scratch branches pushed to a LOCAL bare remote)
| push | result | time |
|---|---|---|
| class 1: gate-hygiene-fitness.sh anchored text changed | BLOCKED (suite FAIL + reproduce) | 20 s |
| class 2: template Makefile edited, golden stale | BLOCKED (assemble-golden) | 10 s |
| class 3: probe-wiring.sh EXCEPT marker renamed | BLOCKED (registration-parity) | 20 s |
| class 4: new probe with unguarded `"${items[@]}"` | BLOCKED (bash-portability EMPTYARR) | 19 s |
| class 5: new selftest, no registry rows | BLOCKED (3 MISSING rows + counts) | 3 s |
| class 6: `cd "$d"` without `|| exit` | BLOCKED (SC2164) | 1 s |
| clean notes file / one-line script edit | allowed | 0-1 s |
| template edit | digest 1 s + golden 9-10 s | 10 s |
The 19-20 s is the bash-portability sweep, run whenever shell under `_shared/` or `prod-*/` changes.

## Not proven
Only the checks above; the hook does not run the full selftests (CI does). A `.` row in suite-inputs.tsv cannot be mapped to a file, so such a
suite is caught only through prepush-extra-inputs.tsv or when it is itself changed. `git push --no-verify` still bypasses it, by design.

## Found while landing (the guard's first real push)
The hook runs with `GIT_DIR` exported; the guard's own selftest (which builds a fixture repo) then re-initialised and COMMITTED its fixture into the
branch being pushed. The guard now scrubs `GIT_*` before running anything (selftest case: a suite that fails on `GIT_DIR`, pushed with `GIT_DIR`
exported; RED when the scrub is removed), and the selftest scrubs its own environment.

## Follow-up the same day: master red from the guard itself
scripts/prepush-guard.sh:91 had `grep -E ... | grep -q .` under pipefail: CI (GNU grep) flagged GREPQ-UNDER-PIPEFAIL. The local gate-hygiene-fitness.sh is BLIND to that rule on macOS: its candidate scan uses `grep -aHnZE`, and -Z means decompress on BSD grep/ugrep, so it finds nothing (a Mac reports `0 findings` over a file it flags on Linux). Not fixed in the gate (vendored template file); the guard now also runs scripts/prepush-hygiene.sh, the same rule in portable awk (RED on the old line 91), plus gate-hygiene itself for the rules that do fire on a Mac.
