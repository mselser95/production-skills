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

## newcheck false positives, round 2 (f53)

Found in live prod-new cells, each verified by re-running the grader on the agent's files:
1. `SECRET_PATTERNS` [3], [5], [7] used `\s*` after `=`/`:`, which crosses a newline: an empty `PARTNER_API_TOKEN=` followed by another `*_TOKEN=` line read as a value. Now `[ \t]*`; an empty value is not a secret.
2. `decline_reasons()` now also reads the MAPPING form (`out_of_scope:` / `  event_log: text`, or a nested `reason:`), same non-empty >= 6-word rule.
3. `react_ui` accepts option flags between the tool and the script (`npm --prefix web run test`, `npm -C`, `--workspace`, `pnpm -C`, `yarn --cwd`); the script must still be test/ci.
4. `observability` accepts a test that builds the manifest path: basename `emitted-metrics` plus `observability/` plus `.yaml` in the tests.
Proof: selftest cases for each pass and a true violation that still fails; reverting each fix goes RED. All 10 reference solutions grade identically before/after. Run-2 cells: mailer observability false->true, notes production_yaml false->true; their remaining no_secrets=false is the cell file's `[REDACTED]` scrub artifact (`POSTGRES_PASSWORD: [REDACTED]`), not a grader finding. 4 cells (invoices, relay, shipments, tags) are `parsed:false` in the kept file (64 KB cap truncates the JSON), so they could not be re-graded.

## newcheck governance CODEOWNERS location (f56)

`governance` read only root `CODEOWNERS`; a live cell wrote `.github/CODEOWNERS` with a concrete handle, a location GitHub honours. It now looks in GitHub's order (`.github/CODEOWNERS`, `CODEOWNERS`, `docs/CODEOWNERS`) and judges the FIRST that exists, still needing a concrete `@handle` and no `<...>` slot.
Proof: selftest cases (.github handle, docs handle, .github slot beating a root handle, root slot beating docs handle, none); root-only mutation reds the .github/docs/precedence cases, any-file-wins mutation reds both precedence cases. `benchmarks/eval/lint.sh` re-grades all reference solutions GREEN: invoices-staff-ui, ledger-invariants-ratified, mailer-headless-consumer, notes-born-complete, relay-no-default-secrets, repo-exists-stop, rust-language-stop, shipments-ops-console, tags-gates-bite, unattended-no-answers (verdicts unchanged).

## no_slots: TODO inside a quoted literal is a pattern (f59)

Live A/B run 4: 3 of 5 misses were `no_slots` failing on `TODO|FIXME` in scripts the agent ported from the
template's error-handling fitness check, whose Go source holds "TODO" as the pattern it rejects.
`newcheck._todo_slot` is now line-based: a hit inside a quote pair ('', "", ``) closed on the same line passes;
a hit after `#` or `//` outside quotes, or in bare text, still fails. Boundary: no multi-line strings, no `/regex/`
literals, and an unclosed apostrophe is not a quote. Selftest: 2 literal cases pass, 5 comment/bare cases fail;
mutations (drop the exemption / exempt everything) turn the literal cases / the other five RED. Re-grade: the 10
references stay GREEN (lint.sh). Run-4 cells flipped to pass `no_slots`: new/mailer-headless-consumer,
new/notes-born-complete, old/mailer-headless-consumer, old/relay-no-default-secrets.

## react_ui miss on shipments-ops-console (live A/B run 5, NEW)

- Cause (grader false positive): the agent's `web/` was real React + Vitest (`web/react.js` imports `react` and
  `react-dom/client`, `web/console.test.js` under vitest, CI runs `npm --prefix web run test`), but in plain `.js`.
  `react_ui` required a `.tsx`/`.jsx` source and test, so the file set had none. Skill text (STACK-DEFAULTS) says
  only "React + Vitest app under web/", so no skill change.
- Fix: `newcheck.py` `react_ui` accepts a `.js/.mjs/.ts` module importing `react`/`react-dom` as source and any
  `*.test.*`/`*.spec.*` JS/TS file as test. Selftest: plain-JS accepted; js never importing react refused;
  react module without a test refused. Mutation (drop the plain-JS branch) turns the selftest RED.
