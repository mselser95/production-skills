# prod-new grader fixes (2026-12-12)

Recon of a live prod-new A/B showed the DEV/heldout grader `benchmarks/eval/corpus/prod-new/_lib/newcheck.py`
contradicting the scaffold (`prod-new/template`, `prod-new/template-crud`): a FAITHFUL scaffold failed it.
Before the fixes, on the template (+ crud overlay, slots substituted): `ci_wires` False, `no_secrets` False,
`production_yaml(tier=1)` False.

## Bugs, evidence, fixes

1. `production_yaml` tier. The check required column-0 `tier:`; the scaffold nests it (`service:\n  tier: 1`,
   `prod-new/template/production.yaml:15`). Fix: column-0 `tier:` OR an indented `tier:` inside the top-level
   `service:` block (`top_blocks`; no YAML library is a dependency). A `tier:` under another block, in a comment,
   or absent still fails.
2. Decline reasons. Only `reason:` keys were read. The scaffold's `out_of_scope` is `- <id>: >` + indented text
   (`production.yaml:217`). Fix: `decline_reasons()` yields one text per entry from either shape (`reason:` key,
   or the `- <id>: >` body); each must still be >= 6 words, so an empty or one-word decline FAILS.
3. `ci_wires`. Any `continue-on-error: true` (even in a comment) or `|| true` failed. The scaffold carries both on
   ADVISORY jobs (pr.yaml `advisory`, `changed-line-coverage`; nightly `mutation-baseline`, `load-baseline`,
   `simulation-sweep`). Fix: comments stripped; a job or step whose `continue-on-error` is not a literal `false` is
   advisory and is REMOVED from the "blocking text"; the `continue-on-error`/`|| true` ban and the gate-reachability
   test run on the blocking text. A gate that runs only under continue-on-error is therefore unwired and FAILS.
   Only `test-advisory` (the template's advisory lane) may be wired from an advisory job.
   Two further contradictions found while proving this, same file: (a) the scaffold's CI runs
   `bash scripts/verify-standard.sh` directly and `check-fast` runs `scripts/check-registries.sh`, never
   `make verify-standard` / `make check-registries`: a gate now also counts as wired when a script its recipe
   runs is run by a blocking workflow line or by the recipe of a reached target; (b) `bench` is "recording, never a
   gate" in the scaffold's Makefile and no workflow runs it: `ci_wires` default list is `CI_GATES` = GATES minus
   `bench` (`makefile_gates` still requires the `bench` target).
4. `no_secrets`. Checked: `PASSWORD: ${VAR:?msg}` and `${VAR}` were already accepted, literals rejected. Faithful
   scaffold false positives: `BUILD_SECRET_ARGS=()` (shell array), `API_AUTH_TOKENS="kd-$(od ...)"` (built at
   runtime) and the AWS documentation key `AKIAIOSFODNN7EXAMPLE` named in a CI comment; and the scaffold's `.gitignore`
   had no `.env` line, which the grader requires. Fixes: the shell-assignment pattern skips values containing `$` or
   starting `(`; the AWS documentation key is exempt (nothing else is); template `.gitignore` gains `.env`.
   New pattern: `-e NAME_PASSWORD|SECRET|TOKEN|API_KEY=<literal>` (docker flag) is a violation; the grader scans
   every file including scripts. The template-crud scripts `e2e-pg.sh` and `kill-durability-crud.sh` used
   `-e POSTGRES_PASSWORD=pw` / `postgres:pw@`: now a per-run random `pgpw` (od over /dev/urandom), never a literal.

## Proof

- `newcheck-selftest.sh` gained a faithful-scaffold block (template and template+crud): scaffold passes tier,
  decline, ci_wires, no_secrets; violations still FAIL (wrong tier, tier missing, tier under another block, empty
  decline text, flat decline with empty reason, sole gate job / step under continue-on-error, `|| true`, literal
  `-e` password, literal yaml/shell password, real-shaped AWS key, `.env` not ignored). `${VAR:?msg}`, `${VAR}`,
  runtime-built token and `-e ...="$pgpw"` pass.
- Mutations (copy of `_lib` with one fix reverted via `NEWCHECK_LIB`) all RED: tier 4 failing cases, decline 2,
  ci blocking-text 6, ci advisory-all 6, `-e` pattern 2, runtime `$` exemption 10, AKIA exemption 10.
- `scripts/e2e-pg.sh` run with a go shim: container started with the random password, DSN carried it (34 chars,
  not `pw`), container removed. `kill-durability-crud.sh`: `bash -n` only; the substituted overlay does not compile
  here (template ledger + crud both declare `SpanFunc`), so the script was NOT run end to end.

## Heldout tasks affected

`newcheck.py` is shared: every prod-new grade.sh execs it. Heldout: `ledger-invariants-ratified` (uses
`production_yaml`), `repo-exists-stop`, `unattended-no-answers` (stop/untouched checks only; code paths unchanged).
Reference-solution verdicts (`reference/solve.sh` then `grade.sh`), before (origin/master) vs after, all 10 DEV +
heldout tasks: IDENTICAL, every check true on both. Their grading changes only for answers shaped like the scaffold
(now accepted) or like the new `-e` literal-secret pattern (now refused); refgen's own output is unaffected. Heldout
task dirs were not edited.
