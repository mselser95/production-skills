## Expansion plan: batches 9a–9c in detail, then batches 10–19 as template instances

I read origin/master, the b8/* branches, STATE "NEW GOAL", the orchestration note, `batch-8-ci.json`, the `plan-dag.py` schema, every module's manifest and files, `assemble.py`, `probe-wiring.sh`, `skills-static.sh` and `install.sh`. I did not run `plan-dag.py`: a here-string or temp file would break read-only mode. I checked by hand that no two tasks in the same wave share a file. Before the train, `python3 -I -B scripts/plan-dag.py` should be run on both JSON blocks.

### What already exists, and what changes the scope
- **Batch 8 already landed on its branches:**
  - `b8/cache-ci-mode`: in CI, a cache hit is recorded as "attested", not executed.
  - `b8/inputs-trace`: `suite-inputs.tsv` plus a strace checker.
  - `b8/ci-tools`: `ci/tools.lock`.
  - Also the budget ledger, the eval legs and the `selftest-weights.d` fragments.
  - `T-wire-ci` and `T-proof-run` are still open (`batch-8-ci.json:101,114`).
- **What is missing for (A):**
  1. 86 of the 94 rows in `suite-inputs.tsv` are `.` (the whole repo), so they can never hit the cache. The cause is that python3 started from the repo root lists the root directory, which the checker counts as an input.
  2. On master, `CACHED_SUITES` holds one suite (`evidence-record.sh:84`).
  3. Nothing stores the cache between CI runs.
  4. No per-module key exists that includes the module's declared shared inputs.
- **`cache-redis` already runs Valkey** (`redis/image.lock`), so "Valkey" becomes a docs/alias task, not a new module.
- **The template already derives the outbox**, so the Postgres outbox becomes a module extracted from it.
- **Module ids are hard-coded in two places that a wiring task must update:** `FIXED_PATHS` in `scripts/assemble.py:262` and in `monorepo-root/scripts/monorepo_check.py:42`. The skill list is hard-coded in `install.sh:83` and `skills-static.sh:45`.

### (1) Batch 9 plan, in plan-dag schema (extra keys are ignored by the validator)
```json
{"batch":9,"base":"master after b8 PR (T-wire-ci+T-proof-run landed)","notes":"3 trains/PRs: 9a=wave1, 9b=wave2, 9c=wave3+wire. Contracts: benchmarks/suite-inputs.d/*.tsv (same row format, a duplicate row refuses); module.json key ci_inputs:[pathspec]; selection.json schema in _shared/formats.",
"tasks":[
{"id":"T9-inputs-cwd","estimate":1,"files":["scripts/suite-inputs-check.sh","scripts/tests/suite-inputs-check-selftest.sh"],
 "check":"bash scripts/tests/suite-inputs-check-selftest.sh (fixture mode, no strace) <=15s","mutant":"count a getdents/stat of the repo root as a read -> narrowed fixture row must go red; treat open() of a root FILE as listing -> must stay red","risk":"M"},
{"id":"T9-cache-fragments","estimate":2,"files":["scripts/evidence-record.sh","scripts/gate-run-cached.sh","scripts/tests/evidence-cache-ci-selftest.sh","scripts/tests/gate-run-cached-selftest.sh"],
 "check":"both selftests, PART=a <=15s","mutant":"key omits one pathspec of a row -> changed module still served 'attested' -> red; duplicate row across .d fragments accepted -> red; tool version dropped from key -> red","risk":"H (soundness)"},
{"id":"T9-gap-matrix","estimate":2,"files":["scripts/capability-matrix.py","scripts/tests/capability-matrix-selftest.sh","benchmarks/capability-rules.tsv","benchmarks/capability-gaps.tsv","benchmarks/capability-matrix.tsv"],
 "check":"python3 -I -B scripts/capability-matrix.py --check; selftest <=10s","mutant":"fixture copy without db-mongo required-metrics.txt -> red; ledger row for a satisfied cell -> red (stale); expired ledger row -> red; committed matrix != regenerated -> red","risk":"M"},
{"id":"T9-skill-audit","estimate":1,"files":["scripts/skill-audit.py","scripts/tests/skill-audit-selftest.sh","benchmarks/skill-audit-ledger.tsv"],
 "check":"selftest <=5s","mutant":"SKILL.md links a missing references/x.md -> red; two skills share a trigger phrase -> red; agents/*.md without name/description -> red; a skill dir missing from install.sh skills=() -> red","risk":"L"},
{"id":"T9-card-schema","estimate":1,"files":["prod-architect/cards/SCHEMA.md","scripts/card-lint.py","scripts/tests/card-lint-selftest.sh"],
 "check":"selftest <=5s","mutant":"rule without chapter/section cite -> red; tool names a module id not in prod-new/modules -> red; quoted span >25 words -> red; missing 'when/choose/avoid' fields -> red","risk":"L"},
{"id":"T9-module-inputs","estimate":2,"depends_on":["T9-inputs-cwd","T9-cache-fragments"],"files":["scripts/module-inputs.py","scripts/tests/module-inputs-selftest.sh","benchmarks/suite-inputs.d/modules.tsv","prod-new/modules/"],
 "check":"module-inputs.py --check (rows == generated; no '.' for a module suite) <=5s","mutant":"ci_inputs entry dropped while the strace fixture shows the read -> red; module.json itself not in key -> red","registers":"ci_inputs in each module.json (shared libs, _shared/probes it calls)","risk":"H"},
{"id":"T9-arch-skill","estimate":2,"depends_on":["T9-card-schema"],"files":["prod-architect/SKILL.md","prod-architect/references/"],
 "check":"bash _shared/probes/skills-static.sh --root prod-architect; skill-weight.py on it","mutant":"empty description -> red (existing probe)","risk":"M (scope creep into prod-spec)"},
{"id":"T9-selection","estimate":1,"files":["scripts/selection-to-assemble.py","scripts/tests/selection-to-assemble-selftest.sh","_shared/formats/module-selection.schema.json"],
 "check":"selftest <=5s (dry-run assemble into tmp)","mutant":"selection with a conflicts pair accepted -> red; unknown module id -> red; missing requires not added/refused -> red","risk":"L"},
{"id":"T9-card-coverage","estimate":1,"depends_on":["T9-card-schema"],"files":["scripts/card-coverage.sh","scripts/tests/card-coverage-selftest.sh","prod-architect/cards/coverage-ledger.tsv"],
 "check":"selftest <=5s","mutant":"index row without card -> red unless ledgered; expired ledger row -> red; a module used as a tool by zero cards -> red; DDIA chapter without card -> red","risk":"L"},
{"id":"T9-ddia-cards","estimate":3,"depends_on":["T9-card-schema","T9-arch-skill"],"files":["prod-architect/cards/ddia/"],
 "check":"card-lint.py prod-architect/cards/ddia","mutant":"n/a (content); Opus checks summaries are own words","risk":"H (copyright)"},
{"id":"T9-papers-1","estimate":3,"depends_on":["T9-card-schema"],"files":["prod-architect/cards/papers/"],
 "check":"card-lint.py prod-architect/cards/papers","mutant":"n/a; index.tsv: 100 rows id,title,authors,year,venue,doi,area(monolith|distributed); 25 cards, rest ledgered","risk":"M"},
{"id":"T9-arch-eval","estimate":2,"depends_on":["T9-arch-skill"],"files":["benchmarks/eval/corpus/prod-architect/","benchmarks/eval/heldout.sha256"],
 "check":"bash benchmarks/eval/lint.sh corpus/prod-architect <=5s","mutant":"rubric item without scoring criterion -> red; heldout question text grep-found under prod-architect/ -> red (leak); hash drift -> red","risk":"M"},
{"id":"T9-wire","estimate":3,"depends_on":["T9-module-inputs","T9-gap-matrix","T9-skill-audit","T9-selection","T9-card-coverage","T9-ddia-cards","T9-papers-1","T9-arch-eval"],
 "files":[".github/workflows/pr.yaml","Makefile","install.sh","_shared/probes/skills-static.sh","_shared/probes/probe-wiring.sh","benchmarks/selftest-weights.d/b9.tsv","benchmarks/suite-inputs.d/b9.tsv","benchmarks/mutation-baseline.md","benchmarks/skill-weight-baseline.md","benchmarks/eval/legs.tsv","scripts/tests/fixtures/install.base.sh.txt","scripts/tests/pr-cache-policy-selftest.sh","prod-new/SKILL.md","README.md","notes/ci-profile-batch-9.md"],
 "check":"actionlint + pr-cache-policy-selftest <=10s; full suite once in train","mutant":"cache save step allowed on pull_request -> pr-cache-policy red; skill list derived from prod-*/ dirs, a dir removed -> skills-static red",
 "registers":"actions/cache restore of GATE_CACHE_DIR (save only on a green master push); fast job runs capability-matrix --check, skill-audit, card-lint, card-coverage; prod-architect in install.sh/skills-static (list derived, not 'nine'); prod-new Phase 0 accepts selection.json; weights/inputs/mutation rows","risk":"H"}]}
```

### (2) Batches 10 and later: one template task per module kind, plus the instance list
```json
{"templates":[
{"id":"T-db-<e>","files":["prod-new/modules/db-<e>/","benchmarks/selftest-weights.d/db-<e>.tsv","benchmarks/suite-inputs.d/db-<e>.tsv"],
 "shape":"copy db-mongo: <e>/{compose.yml,compose.observability.yml,image.lock,Makefile,README.md,CLIENT.md,conf/,bootstrap/(roles least-priv, tls-init),secrets/*.example,migrations/,queries/,indexes/,gates/explain-check,observability/{required-metrics.txt,RUNBOOK.md,image.lock,alerts/*.rules.yml+.test.yml}}, scripts/{<e>-check.sh,<e>-live.sh}, scripts/tests/<e>-selftest.sh, module.json with ci_inputs",
 "check":"bash prod-new/modules/db-<e>/scripts/tests/<e>-selftest.sh (bash+python3, no docker) <=15s","mutants":"one per rule: MODULE-JSON, IMAGE-PIN (tag w/o digest), SECRETS (password in env), TLS off, ROLE (app gets admin), METRICS (required metric absent from exporter allowlist), ALERT-TEST (rule w/o test), MIGRATION (gap/out-of-order), EXPLAIN (query w/o index)","live":"<e>-live.sh = containerised demo with a negative control, Opus/train only"},
{"id":"T-dbx-<e>","files":["prod-db-expert/engines/<e>/","benchmarks/db-expert/<e>/"],
 "shape":"one skill prod-db-expert + agents/prod-db-expert.md (made by the first instance); per engine: plan-reading, index design, plan regressions, views/matviews, analytics (windows, partitioning, columnar). Eval case = schema + deterministic seed generator + slow query + target.json: plan predicates (no full scan on T, examined/returned <= k, no in-memory sort) + latency RATIO slow/fixed >= X (median of 5) + a min-rows guard",
 "check":"hermetic: case lint + predicate checker over the stored expected plans <=10s; live eval in container","mutants":"a fix that leaves the plan unchanged -> red; a seed shrunk below the guard -> red; predicate inverted -> red"},
{"id":"T-svc-<l>","files":["prod-new/modules/service-<l>/","scripts/tests/service-<l>-gates-selftest.sh","benchmarks/selftest-weights.d/service-<l>.tsv","benchmarks/suite-inputs.d/service-<l>.tsv"],
 "shape":"copy service-python: template/{src domain/app/adapters/platform, tests unit/contract/architecture, gates/audit, observability/{spans,emitted-metrics}.yaml, unit.mk, Makefile, production.yaml, .github/workflows/<l>-unit.yml, lockfile}; SERVICE slot; in-process cache adapter in platform/",
 "check":"hermetic gates selftest <=15s; toolchain build+test = live lane","mutants":"domain imports adapter -> architecture test red; metric emitted but not declared -> contract red; unpinned dependency -> lock verify red; unbounded request body -> hardening red"},
{"id":"T-q-<b>","files":["prod-new/modules/broker-<b>/","benchmarks/selftest-weights.d/broker-<b>.tsv","benchmarks/suite-inputs.d/broker-<b>.tsv"],
 "shape":"copy broker-kafka: topology lock (topics/queues .yaml + .lock), schemas/, DLQ, ACL/users, exporter + required-metrics, alerts+tests",
 "mutants":"topology drift vs lock; queue without DLQ; consumer without idempotency key; unacked redelivery limit removed; image unpinned"},
{"id":"T-cache-<c>","files":["prod-new/modules/cache-<c>/","benchmarks/selftest-weights.d/cache-<c>.tsv","benchmarks/suite-inputs.d/cache-<c>.tsv"],
 "shape":"copy cache-redis; the patterns library is a package with property tests",
 "mutants":"TTL jitter = 0; no single-flight under a concurrent miss (stampede property); negative entry with no TTL; invalidation not emitted on write; eviction policy off"},
{"id":"T-web-vue","files":["prod-new/modules/web-vue/"],"shape":"copy web-react (requires monorepo-root, design-system; api-client package shared)","mutants":"same set as web-react"},
{"id":"T-mob-<m>","files":["prod-new/modules/mobile-<m>/"],"shape":"app unit kind; RN imports design-system tokens; unit tests in container; emulator E2E = live nightly only","mutants":"token not from design-system -> red; unpinned SDK -> red; network call without timeout -> red"},
{"id":"T-wire-b<N>","files":["scripts/assemble.py","prod-new/modules/monorepo-root/scripts/monorepo_check.py","_shared/probes/probe-wiring.sh","benchmarks/mutation-baseline.md","benchmarks/capability-gaps.tsv","prod-architect/cards/tools.tsv","install.sh"],
 "registers":"FIXED_PATHS (db/cache/broker kinds) in both copies; probe-wiring entry per check/live script; mutation-baseline rows; remove the gap rows now filled (the gate forces this); module -> cards tool map; install.sh only when a skill is new"}],
"batches":[
"10: dbx-postgres, dbx-mongo, db-mysql, db-sqlite (+papers-2)",
"11: db-clickhouse, db-opensearch, dbx-mysql, dbx-sqlite (+papers-3)",
"12: db-cassandra, db-dynamodb-local, db-cockroach, db-sqlserver (+papers-4)",
"13: dbx-clickhouse, dbx-opensearch, dbx-cassandra, dbx-cockroach",
"14: svc-java-spring, svc-kotlin-ktor, svc-scala, svc-csharp",
"15: svc-php-laravel, svc-ruby-rails, svc-elixir-phoenix, svc-cpp",
"16: q-rabbitmq, q-redis-streams (Valkey image), q-pulsar, q-pubsub-emulator",
"17: q-pg-outbox (extracted from the template), q-temporal, cache-patterns, cache-http",
"18: web-vue, db-pg-matviews (overlay like compose.timescale), cache-valkey docs/alias, dbx-dynamodb + dbx-sqlserver",
"19: mob-react-native, mob-flutter, mob-android-kotlin, in-process cache for languages still missing it"]}
```
Each batch is 4 instances plus its `T-wire-b<N>`. Batch size grows by 1 after a green batch, and papers fill the extra slot.

### Why it is built this way
- **(A) PR time under one minute.**
  - Each module suite's cache key is the module directory, its `ci_inputs`, the tool versions and the image digest. On a hit the suite is attested, not executed.
  - A PR that does not touch a module runs none of that module's suites. A PR that touches one module runs its 1–3 suites, each 15 s or less, spread across the 8 shards.
  - Measured hermetic weights today are 2–8 s per module (kafka 4, nats 5, sqs 2, mongo 4, node 8+6). Python gates at 25 s is over budget and must be split.
  - Toolchain and live lanes run only when the module's content changes: on a master push, nightly, or with a `live:<module>` label. Their attestation is keyed by content, so they stay off the PR path. Expected costs: JVM or .NET warm 30–60 s and cold 2–4 min; Cassandra, Pulsar and SQL Server live runs 30–90 s; Android and Flutter 5–10 min.
  - A nightly `GATE_CACHE=verify` full run catches stale hits.
- **(B) prod-architect.** The output is an ADR plus a `selection.json`, and `selection-to-assemble.py` turns it into assemble.py arguments. That is how "every module is a tool" for prod-new.
- **(C) gap auditor.** It reuses `skills-static.sh` for frontmatter and adds trigger and dead-reference checks. Gaps live in a ledger with an expiry date, and the ledger may only shrink.
- **(E) DB experts.** One skill, `prod-db-expert`, with per-engine packs. Twelve separate skills would cost description tokens in every session. Latency is gated only as a ratio between the slow and fixed query, as `explain-check.js` already does ("Time is never gated").

### Base images, toolchains and how each is pinned
- **Pinning:** every image is tag + sha256 in `image.lock` with `verified_utc`. Toolchains go in `ci/tools.lock`. Each language commits its lockfile:
  - Gradle: `gradle.lockfile` + `verification-metadata.xml`
  - .NET: `packages.lock.json`
  - PHP: `composer.lock`
  - Ruby: `Gemfile.lock`
  - Elixir: `mix.lock`
  - C++: a vcpkg baseline or `conan.lock`
  - Scala: an sbt lock
  - Mobile: `pubspec.lock`, `package-lock`
- **Databases:** mysql:8.4 LTS, sqlite via the language library (no container), mssql/server Developer, clickhouse-server, OpenSearch 2/3 as the default (Elasticsearch only as a variant), cassandra:5, amazon/dynamodb-local, cockroachdb single-node.
- **Backends:** eclipse-temurin 25 + Gradle for Java and Kotlin, sbt + Scala 3, dotnet/sdk 10, php 8.4-fpm, ruby 3.4, elixir 1.18/OTP 27, gcc or clang + CMake.
- **Queues and workflow:** rabbitmq 4-management, apachepulsar standalone, the google-cloud-cli emulators image, the Temporal dev server.
- **Mobile:** the cirruslabs flutter and android-sdk images.

### What cannot run in a Linux container
- iOS and native iOS (excluded).
- The Android emulator needs `/dev/kvm`. GitHub Ubuntu runners have it; Docker Desktop on a Mac does not. Emulator tests are nightly only.
- SQL Server has no arm64 image, so on a Mac it runs under emulation.

### Licence limits
- **SQL Server:** the Developer image is free but not for production use and needs `ACCEPT_EULA=Y`.
- **Oracle:** excluded.
- **Elasticsearch:** ELv2/SSPL/AGPL, which is why OpenSearch (Apache-2.0) is the default.
- **CockroachDB:** the Enterprise licence is free only under a revenue cap and requires telemetry. The owner should decide this before batch 12.
- **MySQL Connector/J:** GPL; the MariaDB connector (LGPL) is the alternative.
- **Android SDK:** its licence must be accepted at build time, and the SDK is never baked into images we publish.
- **DynamoDB Local:** for development only.

### The 5 biggest risks
1. **A false "attested" result from an undeclared input.** Mitigated by strace-checked inputs, tools and image digest in the key, and the nightly verify run.
2. **Copyright on the DDIA and paper cards.** The quote-length lint cannot prove the text is original, so Opus spot-checks it, and no book or paper text is ever stored. The DDIA edition must be pinned, because the 1st and 2nd editions number their chapters differently.
3. **Toolchain and image weight on the 2-CPU train container and on disk** (JVM, .NET, Android, Pulsar, Cassandra).
4. **The gap ledger turning into a dumping ground** (about 37 modules × 9 capabilities). Mitigated by expiry dates, owners and the rule that the ledger may only shrink.
5. **Weak evals.** Held-out questions can leak and rubric judging is noisy. Absolute latency is flaky, which is why only plan predicates, ratios and a minimum-row guard are gated.

### Critical Files for Implementation
- /Users/matiasselser/dev/personal/production-skills/scripts/evidence-record.sh
- /Users/matiasselser/dev/personal/production-skills/scripts/suite-inputs-check.sh (on origin/b8/inputs-trace)
- /Users/matiasselser/dev/personal/production-skills/scripts/assemble.py
- /Users/matiasselser/dev/personal/production-skills/prod-new/modules/db-mongo/scripts/tests/mongo-selftest.sh
- /Users/matiasselser/dev/personal/production-skills/_shared/probes/skills-static.sh
