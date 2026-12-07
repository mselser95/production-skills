# Template gaps in production-skills
Read 2026-12-07 from `origin/master` by listing the tree (2745 files) and reading headers. Nothing executed. Matrix cells are file-name counts from pattern matches, so "0" means no file name matched, not proof the content is absent.

## 1. Where templates live
- `prod-new/template/` is the vended Go service scaffold (cmd, internal, scripts x40, `.prod/`, `docs/`, `observability/`, `benchmarks/load/`, `regressions/`, `verification/`, `.github/workflows/{ci,nightly,pr}.yaml`). Versioned by `prod-new/TEMPLATE-DIGEST` (`scripts/template-digest.sh`: a template change needs a human-acknowledged digest bump).
- `prod-new/modules/<name>/` is 25 modules: brokers (kafka, nats, sqs), caches (redis, memcached), 8 databases (postgres, mysql, sqlserver, sqlite, mongo, cassandra, clickhouse, opensearch), services (dotnet, node, php, python, ruby, rust, go), infra (ansible, kubernetes, terraform), web-react, design-system, monorepo-root.
- Formats the skills consume: `_shared/formats/{resolved-context,change-plan,acceptance-spec,incident-fixture}.md`, `_shared/{review-depth,chaos-load-framework,agents-template,dispatch}.md`, `prod-architect/cards/*.md` (decision cards, linted by `scripts/card-lint.py`).
- Dirs matching `*template*`: only `prod-new/template`, `service-dotnet/template`, `service-node/template`, `infra-ansible/.../templates` (Jinja) and `.prod/mutation/baseline-TEMPLATE.md`, `benchmarks/load/baseline-TEMPLATE.md`.

## 2. Document and artifact templates
| Artifact | Status | Path / what is missing |
|---|---|---|
| Spec / resolved context | EXISTS | `_shared/formats/resolved-context.md`; instance `prod-new/template/.prod/context/resolved-context.yaml` |
| Change plan | EXISTS | `_shared/formats/change-plan.md`; instance `.prod/context/change-plan.yaml` |
| Acceptance spec | EXISTS | `_shared/formats/acceptance-spec.md`, `prod-new/references/acceptance.md`; audited by `acceptance-coverage.sh`, `acceptance-gap.sh` |
| ADR | ABSENT | decision cards exist (architect) but no per-repo ADR file format; `prod-architect` outputs are prose in `references/outputs.md` |
| Runbook | PARTIAL | `prod-new/template/docs/RUNBOOK.md`; 13 module `RUNBOOK.md` (brokers, caches, dbs, ansible). No runbook for services (node/python/...), kubernetes, terraform, web |
| Incident / postmortem | PARTIAL | `_shared/formats/incident-fixture.md` (fixture + invariant candidates). No human-readable postmortem/timeline/5-whys template, no severity ladder |
| Review report | PARTIAL | classification and depth in `_shared/review-depth.md`; no machine-checked report skeleton (finding id, file:line, class) |
| PR description | ABSENT | no `PULL_REQUEST_TEMPLATE.md` in repo root or `prod-new/template/.github` (only `workflows/`) |
| Threat model | ABSENT | no file; security stays in module hardening (opensearch security dir, ansible `base_hardening`) |
| SLO definition | PARTIAL | `prod-new/template/docs/SLO.md` is a Go-ledger-specific PROPOSED doc, not a generic fill-in; modules ship none |
| Alert rule | EXISTS (modules) | `*.rules.yml` + `*.rules.test.yml` in 15 modules, run by `scripts/module-rules-test.sh`; services and infra ship none; template has only `observability/alerts.md` (prose) |
| Dashboard | ABSENT | no dashboard JSON in any module or template |
| Migration plan | PARTIAL | migration file layouts in 7 db modules; no expand/contract plan document, no rollback/backfill template; postgres has 1 migration file only |
| Capacity plan | PARTIAL | `prod-architect/references/capacity-math.md` (method), no fill-in doc |
| On-call handoff | ABSENT | `prod-new/HANDOFF-relay.md` is a relay between agent sessions, not on-call |
| Release checklist | ABSENT | none; `nightly.yaml` and `ci.yaml` exist but no release/rollback checklist or changelog template |
| Data retention / classification | PARTIAL | architect card `personal-data-collection-and-retention-limits.md`; no data-inventory/classification template |
| API contract (OpenAPI/proto) | PARTIAL | kafka module ships `.proto` schemas; no OpenAPI skeleton for services, no breaking-change check |
| Load-test plan | PARTIAL | `prod-new/template/benchmarks/load/{loadgen.go,soak.sh,sweep.sh,growth-check.sh,baseline-TEMPLATE.md}` (Go only); other services none; `_shared/chaos-load-framework.md` is the method |
| Chaos experiment | PARTIAL | `_shared/chaos-load-framework.md` (framework only), no experiment record template |
| Deprecation notice | ABSENT | none |
| Onboarding doc | PARTIAL | `prod-new/template/README.md`, `AGENTS.md`, `_shared/agents-template.md`; no developer onboarding checklist |
| Failure-mode register | EXISTS | `prod-new/template/.prod/failure-modes.md` |
| Regression fixture | EXISTS | `prod-new/template/regressions/` |

## 3. Module matrix
Counts of matching file names inside each module. R=README, C=CLIENT.md, RB=RUNBOOK, AL=alert rules, AT=alert-rule tests, DB=dashboards, MG=migration files, BK=backup/restore/dump, LD=load/soak/bench, HD=hardening/security, CI=workflow files, DK=Dockerfile/compose.
| module | R | C | RB | AL | AT | DB | MG | BK | LD | HD | CI | DK |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| broker-kafka | 1 | 0 | 1 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 2 |
| broker-nats | 1 | 0 | 1 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 2 |
| broker-sqs | 2 | 0 | 1 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 1 |
| cache-memcached | 1 | 0 | 1 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 4 |
| cache-redis | 1 | 0 | 1 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 3 |
| db-postgres | 2 | 0 | 1 | 1 | 1 | 0 | 1 | 0 | 0 | 0 | 0 | 4 |
| db-mysql | 4 | 1 | 1 | 1 | 1 | 0 | 8 | 4 | 0 | 1 | 0 | 2 |
| db-sqlserver | 3 | 0 | 1 | 1 | 1 | 0 | 9 | 2 | 0 | 0 | 0 | 2 |
| db-sqlite | 3 | 1 | 1 | 1 | 1 | 0 | 6 | 3 | 0 | 0 | 0 | 0 |
| db-mongo | 3 | 1 | 1 | 1 | 1 | 0 | 3 | 0 | 0 | 0 | 0 | 2 |
| db-cassandra | 6 | 1 | 1 | 1 | 1 | 0 | 9 | 5 | 0 | 0 | 0 | 2 |
| db-clickhouse | 4 | 1 | 1 | 1 | 1 | 0 | 8 | 4 | 0 | 1 | 0 | 2 |
| db-opensearch | 5 | 1 | 1 | 1 | 1 | 0 | 11 | 3 | 0 | 8 | 0 | 2 |
| service-dotnet | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| service-node | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 1 |
| service-php | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 3 |
| service-python | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 |
| service-ruby | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| service-rust | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 |
| service-go | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| infra-ansible | 1 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 7 | 0 | 1 |
| infra-kubernetes | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 |
| infra-terraform | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| web-react | 7 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| design-system | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| monorepo-root | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |

Reading the matrix:
- Every brokers/caches/dbs module has runbook + alert rules + rule tests (real promtool via `module-rules-test.sh`). No module has a dashboard or a load/soak profile.
- Backup/restore is absent for postgres, mongo and every broker and cache; postgres is the thinnest db module (1 migration file, no CLIENT.md, no backup) despite being the default store.
- Services (7 languages) have no runbook, no alert rules, no SLO, no load profile; only the Go `prod-new/template` has them. `service-go` has a single file (probably a pointer to the main template; not opened).
- `service-rust` has no CI workflow; python and node have hardening files (likely Dockerfile/security notes, not opened).
- CLIENT.md exists for 6 of 8 dbs (missing postgres, sqlserver) and no broker/cache.
- web-react and design-system have no runbook or monitoring (frontend error/SLO signals).

## 4. Top 15 missing templates (ranked)
Each: consumer; CHECKED version = gate + mutation; the rule "template ships with a check that can fail".
1. Service alert rules + promtool tests for the 6 non-Go service modules (`observability/alerts/svc.rules.yml` + `.test.yml`). Consumer: prod-new, prod-ops. Gate: already covered by discovery in `scripts/module-rules-test.sh` (new files are picked up; no new gate code). Mutation: invert a threshold in the test file -> promtool test FAIL.
2. Service RUNBOOK skeleton generic across languages (one section per alert, each alert must link to a runbook anchor). Consumer: prod-new, prod-incident. Gate: `alert-runbook-link` check: every `alert:` has `runbook_url` anchor that exists. Mutation: rename a heading -> FAIL.
3. PULL_REQUEST_TEMPLATE.md for the template and this repo (what changed, spec id, gate result, "Not validated"). Consumer: prod-review, review-local. Gate: required headings present, referenced spec/change-plan path resolves. Mutation: delete "Not validated" section -> FAIL.
4. ADR template + index (`docs/adr/NNNN-*.md`: context, options, decision, reversal trigger, status). Consumer: prod-architect. Gate: numbered, status in {proposed, accepted, superseded}, supersede links resolve, reversal trigger non-empty. Mutation: dangling `superseded-by` -> FAIL.
5. Postgres backup/restore + restore-drill runbook and script (module has none). Consumer: prod-db-expert, prod-ops. Gate: hermetic selftest with a fake `pg_dump`/`pg_restore` shim checking the script's order, flags, and that it refuses to restore into a non-empty db without a flag. Mutation: remove the `--clean`/guard -> FAIL. (Real drill is owner-run; say so.)
6. Dashboard JSON per module class (db, broker, cache, service RED/USE) generated from `emitted-metrics.yaml`. Consumer: prod-new. Gate: every panel's metric exists in the module's `emitted-metrics.yaml` or rules file; JSON parses; uid unique. Mutation: rename a metric in the YAML -> FAIL.
7. Generic SLO template (SLI query, objective, window, burn-rate alert pair) replacing the Go-ledger-specific doc, plus the module-level burn alerts. Consumer: prod-spec, prod-architect. Gate: every SLO names an SLI metric present in emitted-metrics and a burn-rate rule exists with a test. Mutation: delete the burn rule -> FAIL.
8. Threat model template (assets, trust boundaries, STRIDE rows, mitigations mapped to a test or gate id). Consumer: prod-spec, security review. Gate: each mitigation cites an existing gate/test path. Mutation: cite a missing file -> FAIL.
9. Postmortem/incident record (timeline, impact, 5-whys, detection gap, links to the `incident-fixture` produced by prod-incident). Consumer: prod-incident. Gate: the fixture path and invariant ids it cites exist (reuse prod-incident's fixture linter). Mutation: dangling fixture id -> FAIL.
10. Expand/contract migration plan template (phase, backward-compat window, backfill, verify query, rollback) for dbs, with a lint of migration files for phase ordering. Consumer: prod-db-expert, prod-spec. Gate: plan must name a rollback step per phase; migrations dir has a matching file per phase. Mutation: drop a rollback -> FAIL.
11. Release + rollback checklist and changelog template. Consumer: prod-ops, prod-new CI. Gate: checklist items each map to a CI job id in `pr.yaml`/`ci.yaml`. Mutation: rename the job -> FAIL.
12. Load-test profile for non-Go services and for each broker/cache/db (k6-style or the existing `loadgen` contract) with a `baseline-TEMPLATE.md`. Consumer: prod-architect, prod-ops. Gate: shape check (baseline fields, units, host recorded) plus the existing `growth-check.sh` logic on a recorded fixture. Mutation: strip units from a baseline -> FAIL.
13. Chaos experiment record (hypothesis, blast radius, abort condition, steady-state metric). Consumer: prod-ops, `_shared/chaos-load-framework.md`. Gate: steady-state metric exists in emitted-metrics; abort condition non-empty. Mutation: unknown metric -> FAIL.
14. OpenAPI/proto contract skeleton with a breaking-change rule (kafka proto exists). Consumer: prod-new, prod-review. Gate: schema lint and a diff against the previous committed version that fails on a removed field. Mutation: delete a field -> FAIL. Needs a pinned tool (buf/oasdiff): owner approval to adopt; or a hermetic field-set diff reimplementation.
15. Data classification and retention table (field, class, retention, deletion path) plus deprecation-notice template. Consumer: prod-architect (retention card), prod-spec. Gate: every column in migration files appears in the table; retention non-empty for class != public. Mutation: add a column without a row -> FAIL.
Honourable: on-call handoff, onboarding checklist, service-level dependency map for web-react (frontend SLO).

## 5. How a new template check is registered (exact mechanism, read from the files)
1. Write the check as a selftest suite, e.g. `scripts/tests/<name>-selftest.sh`, that includes the mutation cases (a template ships with a check that can fail; selftest must show RED on the mutated copy).
2. Add one row to `benchmarks/suite-inputs.tsv`: `<suite path><TAB><pathspec><TAB><pathspec>...`, paths relative to the repo root, as git pathspecs. Include the selftest, the checker, the template files, and any `_shared/` file it reads. Tools executed from outside the repo (by basename) come from the `@tools` row or `tool:<name>` columns. A `.` row means "not measured": sound but never a cache hit; a suite with no row refuses to run cached.
3. Validate the row: `bash scripts/suite-inputs-check.sh <suite>` runs the suite under strace and fails on any repo file read not covered by a pathspec. CI step `scripts/suite-inputs-ci.sh` re-traces only rows whose suite or pathspec files changed (or all rows when the tsv, tracer, recorder, wrapper or run-once.sh changed); missing strace is exit 2, never a pass.
4. Add a weight row to `benchmarks/selftest-weights.tsv` (`suite<TAB>seconds`; generated by `scripts/selftest-weights.sh`; the shard planner refuses a suite without a row).
5. The runner (`scripts/evidence-record.sh`, `scripts/run-once.sh`) calls `scripts/gate-run-cached.sh --name <id> --inputs <pathspec>... [--tool '<cmd>'] [--env NAME] -- <command>`. The cache key is sha256 over: key-format version, name, argv, per-input exec bit + path + stat meta, per-input content hash, each `--tool` output, first line of `bash --version`, `uname -sm`, hash of the wrapper itself, and `GATE_CACHE_EPOCH`. Same key = skipped and says so on stdout; any unreadable input, submodule, empty input set or unknown name fails closed (exit 117). `--volatile-daily` and `--no-cache` exist; `verify` mode re-runs on a hit to catch an incomplete input list.
6. A change to anything under `prod-new/template/` also changes the vended digest: run `scripts/template-digest.sh` so `prod-new/TEMPLATE-DIGEST` is updated (the digest selftest `_shared/probes/template-digest-selftest.sh` and `scripts/tests/template-vendored-list-selftest.sh` guard it). Module files are exercised through the assembled-unit suites (`scripts/tests/lib/assembled-unit.sh`), which run each unit's `make verify` under a docker shim; only promtool is run for real (docker needed, none here).
7. Cheap check on registration: `suite-inputs.tsv` rows I saw for neighbours: `template-digest-selftest` `.`, `template-workflow-pins-selftest` `.`, `check-template-drift-selftest` `.`. Many template suites are still `.` (whole tree keyed): they re-run on any change. Narrowing those is itself a cheap win.

Not verified: the matrix is by file name (a README may exist that is empty; hardening counts may be Dockerfiles); `service-go` content; whether `.github/PULL_REQUEST_TEMPLATE` exists outside `prod-new/template` (none in the tree listing); tools I could not run (strace, docker, promtool).
