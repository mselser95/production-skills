# Rules this repository enforces about itself

Every rule below is about THIS repo (its skills, probes, template, CI and baselines), not about the repos it
scaffolds. A rule is listed with its reason and with the exact thing that goes red when it is broken. A rule
nobody enforces is not hidden: it sits in "Unenforced" and that list is the work still to do.

`scripts/rules-check.py` (gate `rules-current`) keeps this file honest in two directions: every enforcer a rule
names must exist (`gate:<id>` is an id of `GATES` in `scripts/evidence-record.sh`, `ci:<job>` a job of
`.github/workflows/pr.yaml`, anything else a path, optionally `path:word` where the word occurs in the file), and every
gate of `GATES` must appear in some rule. Add a gate and the check fails until it has a row here.

Exit contract, the common one: `0` the rule holds, `1` the rule is broken (a finding), `2` the enforcer could not
answer (a tool or input is missing, bad usage; nothing was checked, which is never a pass). Each row says which
variant its enforcer follows. Every enforcer script named in an R row is scanned for `exit <n>` and `sys.exit(<n>)` literals: a
code outside `0`, `1`, `2` fails `rules-current` unless the script is listed under "Exit exceptions" with that code.

## Enforced rules

| id | rule | why | enforcer | exit contract |
|---|---|---|---|---|
| R01 | Every CI workflow file is valid for the workflow linter. | A malformed workflow silently runs nothing. | `gate:ci-workflows-valid` | 0 clean, 1 findings (actionlint), 2 actionlint missing (`Makefile` target `actionlint`) |
| R02 | Every shell file is clean at shellcheck severity warning. | Shell is the language of the gates, and a gate that mis-parses its own input passes by accident. | `gate:shell-correctness`, `scripts/lint-parallel.sh` | 0 clean, 1 findings, 2 shellcheck missing or not in a work tree; 129, 130 or 143 on an interrupt (see Exit exceptions) |
| R03 | Every skill has valid frontmatter, a name equal to its directory, a description of at most 400 characters, and no dangling symlink. | A skill that does not parse or whose description is bloated is loaded wrong or paid for on every run. | `gate:skills-structural`, `_shared/probes/skills-static.sh:DESC_MAX` | 0 pass, 1 a check failed, 2 nothing checked |
| R04 | Every skill description says WHEN to use it (a "use when" cue), its links resolve, and a finding is either fixed or carried in the ledger with an expiry. | A description with no trigger is never selected, and an undated exception becomes permanent. | `gate:skill-audit`, `scripts/skill-audit.py:WHEN_RE`, `benchmarks/skill-audit-ledger.tsv` | 0 clean, 1 findings or a stale ledger row, 2 usage or crash |
| R05 | Each pinned agent keeps a restricted tool list and its budget rules. | An agent with no `tools:` starts every run with the whole tool roster in context. | `gate:agents-token-budget` | 0 pass, 1 a check failed, 2 nothing checked |
| R06 | The context a skill loads (eager and reachable sets) does not grow more than 5 percent over the recorded baseline without a reviewed baseline diff. | Skill context is paid on every invocation, and nothing else bounds its growth. | `gate:skill-weight`, `benchmarks/skill-weight-baseline.md` | 0 pass, 1 a check failed, 2 nothing checked |
| R07 | Core text uses the neutral vocabulary, never a host-specific tool name, unless an allowlist entry exempts it. | Skills must travel to another host without a rewrite. | `gate:host-vocabulary`, `_shared/hosts.md` | 0 clean, 1 findings, 2 usage |
| R08 | Every tier-policy key is scored by the verification probe. | A requirement declared in policy and executed by nothing reads as covered. | `gate:policy-coverage` | 0 pass, 1 an unscored key, 2 refused |
| R09 | No presence check of the verification probe is satisfied only by a comment. | A row that prose can satisfy gives a green with nothing behind it. | `gate:row-vacuity` | 0 none, 1 at least one prose-only pattern, 2 refused |
| R10 | Every row id the verification probe can emit is catalogued, and every catalogue line is still emitted. | A catalogue nobody ties to the probe decays at the first new row. | `gate:row-catalogue` | 0 agree, 1 disagree, 2 nothing checked |
| R11 | No entry of the liability registries (waivers, flags, quarantine, migration debt) is past its `expires:` date. | A waiver nobody revisits becomes a permanent silent exemption. | `gate:liability-registries` | 0 none expired (also under `--warn`), 1 an expired entry, 2 not a unit root |
| R12 | No shell gate uses a shape that reports success while doing nothing. | An extractor that stops matching yields an empty measurement, not a red row. | `gate:gate-hygiene`, `prod-new/template/scripts/gate-hygiene-fitness.sh` | 0 clean, 1 findings, 2 usage |
| R13 | Every probe and script is invoked by something (Makefile, workflow, recorder or a glob); a probe that must not run here needs a declared exception. | A gate nothing invokes is a document that looks like a gate. | `gate:gates-are-driven`, `gate:gates-are-driven-template`, `gate:gates-are-driven-scripts`, `gate:gates-are-driven-modules`, `gate:gates-are-driven-ratified`, `_shared/probes/probe-wiring.sh` | 0 all invoked, 1 an orphan, 2 refused |
| R14 | The database module's images are pinned by digest in its lock and the compose files agree with the lock. | A tag moves; a digest is the content that was tested. | `gate:db-image-pin`, `prod-new/modules/db-postgres/scripts/db-pin-check.sh` | 0 ok, 1 failed, 2 nothing checked |
| R15 | The CI job that runs the database test runs exactly `make db-test`, with no escape hatch. | A step that cannot fail is not a test. | `gate:db-test-ci-wired`, `ci:db` | 0 wired, 1 not wired, 2 python3 or PyYAML missing or file unreadable |
| R16 | The database module's configuration passes its configuration check. | A settings file nobody reads drifts from what the module promises. | `gate:db-conf-check` | 0 ok, 1 a finding, 2 unreadable input |
| R17 | The database module's migrations pass the migration lint. | A migration that locks a table or cannot be rolled back is found in production otherwise. | `gate:db-migration-lint` | 0 clean, 1 findings or nothing scanned, 2 usage or unreadable file |
| R18 | Every architecture card parses, its cites resolve, and the index agrees with the cards. | A card citing nothing real teaches the architect agent a rule with no evidence. | `gate:card-lint` | 0 only with no finding, 1 findings, 2 refused (usage, no index, no cards, an internal error) |
| R19 | Every cite-index row and every module is covered by enough live cards, and the coverage ratchets (thin sources, ledger rows) never rise without a reasoned line. | The architect must not be silent about a decision the repo scaffolds. | `gate:card-coverage`, `scripts/card-coverage.sh` | 0 only when clean, 1 uncovered or ratchet raised, 2 refused (usage, no modules, no index, a refusing lint) |
| R20 | No selftest calls a shell function that nothing defines. | Bash prints "command not found", the cases behind it never run, and the suite ends green. | `gate:undefined-helper` | 0 none, 1 a finding, 2 unreadable file or bad usage |
| R21 | Every number the README quotes from the tree sits in a generated region and equals the tree. | A typed count drifts from the set it summarises. | `gate:counts-current`, `docs/counts.json` | 0 match, 1 a stale region or JSON named, 2 usage or unreadable file |
| R22 | The template digest moves in the same commit as any vendored template file. | Every repo scaffolded from the old template is now behind, and the author must say so. | `gate:template-version`, `prod-new/TEMPLATE-DIGEST` | 0 in step, 1 the surface moved, 2 refused |
| R23 | The gap report's severity summary agrees with its tables. | A summary of zero over tables holding rows hid an open item. | `gate:gap-report-consistent` | 0 agree, 1 disagree, 2 refused |
| R24 | No template workflow runs a remote script fetched from a mutable ref, and its fetched tools are checksummed. | A branch script runs whatever the branch holds that day. | `gate:template-workflow-pins` | 0 clean, 1 findings, 2 no workflow found or an internal error (nothing was checked) |
| R25 | The number of mutation cases of each selftest never falls, and the set of suites equals the recorded set. | Cases vanish silently (a deleted fixture, an early-stopping loop) while the suite stays green. | `gate:mutation-trend`, `benchmarks/mutation-baseline.md` | 0 no regression, 1 a count fell or the sets differ, 2 refused |
| R26 | Every ratified invariant holds, and finding none to run is a refusal, not a pass. | An empty set must not report green. | `gate:ratified-invariants`, `verification/ratified` | 0 all hold, 1 one failed, 2 zero invariants found |
| R27 | Every selftest suite passes, and the aggregate is derived from the suite lines, not typed. | A verifier of verifiers that is not run verifies nothing. | `gate:probe-selftests`, `ci:selftests` | 0 all passed, 1 a suite failed, 2 the suite list is broken |
| R28 | The installed trusted set matches its manifest and its read-only guard is in place. | The installed probes are what a session trusts. | `gate:tcb-integrity`, `install.sh:verify_host` | 0 ok, 1 drift, 2 stale install, 3 guard missing (see Exit exceptions) |
| R29 | This document lists every gate of `GATES` and names only enforcers that exist. | A rule list that rots is the failure it describes. | `gate:rules-current`, `scripts/rules-check.py` | 0 ok, 1 a finding named, 2 the doc or GATES unreadable |
| R30 | Every selftest suite has a weight row, or the shard plan refuses to split the suites. | A suite with no weight is silently packed as if it were free and the CI shards skew. | `scripts/evidence-record.sh:shard_plan`, `benchmarks/selftest-weights.tsv`, `ci:selftests` | 0 plan printed, 2 a suite has no row |
| R31 | A suite's declared inputs (the cache key) cover every repo file and tool it actually reads. | A cache hit on an incomplete declaration serves a stale green. | `ci:suite-inputs`, `scripts/suite-inputs-check.sh`, `benchmarks/suite-inputs.tsv` | 0 covered, 1 a failed suite, 2 an undeclared read or tool, 3 the trace could not verify the row, 64 usage or strace missing (see Exit exceptions) |
| R32 | The required job `gates` needs every job and fails when any of them did not succeed. | A job left out of the join is a job whose failure merges. | `scripts/tests/pr-workflow-graph-selftest.sh`, `ci:gates` | 0 graph as declared, 1 a property broke |
| R33 | The evidence record attests every gate as run once on this tree, and a missing or failing gate makes the verdict incomplete. | A count of gates typed by hand disagrees with the run. | `ci:attest`, `scripts/evidence-record.sh` | 0 every gate passed, 1 a gate failed, 2 refused |
| R34 | The mirrored copies of the shared probes are byte-identical to their source, resynced at commit and refused at install. | A copied file that drifted is a stale standard entering the trusted set. | `.githooks/pre-commit`, `install.sh` | hook 0 synced, non-zero blocks the commit; install refuses with a non-zero code |
| R35 | The repository has no secret-shaped literal anywhere in its history (the scanner is pinned to one version). | A leaked credential stays leaked. | `ci:fast` | scanner exits 1 on a leak, the step fails; CI only, never run by `make check-fast` |
| R36 | Skill routing (which skill a task selects) does not regress on the offline corpus. | A reworded description changes which skill runs. | `benchmarks/routing/check.py`, `ci:eval` | 0 no regression, 1 a regression, 2 no baseline or nothing to check |
| R37 | Each check runs within a time budget: a gate within 15 s, a selftest suite within 60 s (weights table), except the rows of `benchmarks/time-budget.tsv`, each with its current number and a reason (visible debt). A new weight over the ceiling needs an exception row; CI fails a gate over twice its ceiling and only warns on a slow suite. | Only `timeout-minutes` bounded time before; a check that grows slowly slows every push. | `gate:time-budget`, `scripts/time-budget-check.py`, `benchmarks/time-budget.tsv`, `ci:attest` | 0 within budget, 1 an over-ceiling gate or suite, a missing exception or a stale one named, 2 no input or unreadable file |
| R38 | Every `uses:` in this repository's own workflows is pinned to a 40-hex commit SHA with a trailing version comment. | A tag moves; a SHA does not. | `gate:template-workflow-pins`, `scripts/template-workflow-pins.sh` | 0 clean, 1 findings, 2 no workflow found or an internal error (nothing was checked) |
| R39 | This repository's own workflows have no `schedule` trigger, in any YAML form. | Scheduled workflows are never added. | `gate:template-workflow-pins`, `scripts/template-workflow-pins.sh` | 0 clean, 1 findings, 2 no workflow found or an internal error (nothing was checked) |
| R40 | An implementer's diff does not touch a path of the task's `do_not_touch` mask (ratified invariants, CI configuration, registries), and does not modify, delete or rename-away an existing test; a new test is allowed. | The agent hard rules were prompts: a diff that broke them failed nothing. | `_shared/probes/write-mask-check.sh` (run by the prod-review validator, Phase 5, and by the implementer before handback), `_shared/probes/write-mask-check-selftest.sh` | 0 no protected path changed, 1 violated (each path named), 2 no mask, unfilled slot, empty diff or bad override; the only waiver is `WRITE_MASK_OVERRIDE` + `WRITE_MASK_APPROVER` in the checker's environment, and it prints a NOTICE |
| R41 | Every pinned tool version (gitleaks, actionlint, pnpm, grype, syft, grype DB, uv, PyYAML, Go) is in `benchmarks/tool-pins.tsv` and every row of it is in the code; a pin older than 90 days WARNs and older than 180 days FAILs unless its row carries an unexpired dated waiver with a reason. | An exact pin is good for integrity and rots: a scanner or linter half a year old misses the advisories and rules published since, and nothing said so. | `gate:tool-pins-fresh`, `scripts/tool-pins-check.py`, `scripts/tests/tool-pins-check-selftest.sh` | 0 clean (WARNs allowed), 1 a drift, an over-age pin or a bad waiver, 2 unreadable registry or bad --today |

## Unenforced

Nothing goes red when these are broken. Each is a rule the repo's own text states or implies.

| id | rule | what would be needed |
|---|---|---|
| U04 | The forge refuses a merge unless a check passed (RUNBOOK: no required status check on master). | A branch rule on the forge; this is the owner's call. |
| U05 | The agent hard rule of AGENTS.md that every completion ends with an evidence summary. (Protected paths and existing tests are enforced: R40.) | A check of the completion message; the dispatch guard in `_shared/hooks/` covers agent dispatch only. |
| U06 | The template digest is regenerated only after reading what moved, never to silence the gate (RUNBOOK). | A human practice; the gate cannot tell a read from an unread regeneration. |
| U07 | Both Claude config directories are reinstalled after a change (RUNBOOK). | A session-start check that compares each installed manifest with the source. |
| U08 | The `.prod/evidence/` records stay out of git. | A check that no path under it is tracked. |
| U09 | A new selftest also gets a row in `benchmarks/mutation-baseline.md` (R25 notices it only on the next full run, and reports it as a failure there, not at authoring time). | A hint at author time; today a full selftest pass is needed to see it. |

## Exit exceptions

The only enforcers whose exit codes go beyond the common `0` / `1` / `2` (the table is read by `scripts/rules-check.py`;
a literal outside this list is a finding). Everything that used to be listed as drift was either aligned or is here.

| script | codes | why it is kept |
|---|---|---|
| `install.sh` | 3 4 5 6 7 | `--verify` (R28) keeps `1` drift, `2` stale install, `3` guard missing: three different works to do (RUNBOOK), asserted by the ratified invariant `inv-002` and the install selftests, and `2` there is a finding, not a refusal. The install itself refuses with `4` symlink, `5` foreign destination, `6` lock busy, `7` write failed; all non-zero. |
| `scripts/suite-inputs-check.sh` | 3 64 | One code per verdict class (R31), so a caller tells a failed suite (`1`) from an undeclared read or tool (`2`) from a row the tracer could not verify (`3`, never a pass) from a bad invocation or missing strace/git (`64`, never a pass); `2` is already the undeclared-read verdict here, so folding `64` into it would blur a cache-declaration finding with an environment fault. Asserted by `scripts/tests/suite-inputs-check-selftest.sh`; any non-zero fails a caller that tests `!= 0`. |
| `scripts/lint-parallel.sh` | 129 130 143 | The signal exit of a lint killed by HUP, INT or TERM is `128 + n`, the shell convention callers and `make` already read as an interruption; it is not a verdict. |
| `_shared/probes/gate-run.sh` | (the wrapped command's own code) | A wrapper returns what the command it ran returned, and `2` for its own bad usage; it has no `exit <n>` literal above `2`. |

Aligned in this pass (b162): `scripts/template-workflow-pins.sh` (R24) internal error `3` became `2`; the `lint-parallel.sh` test-seam
refusal `64` became `2`; `scripts/card-lint.py` (R18) and `scripts/card-coverage.sh` (R19) now exit `2`, not `1`, when
nothing was checked (usage, unreadable or missing index, no cards, no modules, a refusing lint); `policy-coverage.sh` (R08) and
`scripts/selftest-weights.sh` (R30 helper, a generator: `1` only when the written table breaks the time budget, `2` on every other failure) now state their codes in the header.
Gates run by a Makefile target (R01, R02, R26) get their `2` from the recipe after a missing tool; that is the common contract.
