# Gap audit against the owner's goal (read-only, origin/master 44bc6c6d, 2026-12-08 night)

Supersedes `gap-audit-2026-12-08.md`. Counts by file-name greps are indicative. Since the audit: db-oracle is in PR #238.

## What exists
- Backends: all ten most used (Python, Node/TS, Java, C#, Go, PHP, Ruby, Rust, Kotlin, C++) plus Scala, Elixir.
- Databases: postgres (deepest), mysql, sqlserver, sqlite, mongo, cassandra, dynamodb, clickhouse, opensearch; redis as cache-redis; oracle in PR.
- Brokers: kafka, nats, rabbitmq, sqs; redis streams inside cache-redis; postgres outbox. Caches: redis, memcached, patterns.
- Web: react, vue. Mobile: react-native, swift, flutter. Infra: terraform, kubernetes, ansible, monorepo-root.
- Architect: 208 cards, cite index 205 rows. DB-expert: references for 8 engines; eval corpus 6 tasks (3 postgres, 3 mongo).

## Top 15 gaps (audit's order)
1. service-rust parity: no check script, selftest, workflow, dependency audit, image lock. S-M, rust image.
2. Per-module workflows missing for web-react, web-vue, mobile-react-native, brokers, caches, dbs. M.
3. Live lane only for node and ruby among services. L, heavy images.
4. DB-expert eval corpus: only postgres and mongo; none for views/analytics. M, db images.
5. New db modules: MariaDB lane, redis-as-database, cloud warehouse, graph, Db2. L each.
6. Queues: Pulsar, Kinesis, Pub/Sub, Temporal, a job-queue class (Celery/Sidekiq/BullMQ). M each.
7. Migration lint with forbidden-feature fixtures for mysql, sqlserver, clickhouse, cassandra, mongo, opensearch (postgres has 23). M, static.
8. Restore drills / DynamoDB backup for every db module (only sqlite has a named drill). M.
9. Caches: redis cluster/sentinel lane, CDN module, mutants for memcached and brokers. M.
10. Architect cards absent: CAP/PACELC, circuit breaker/bulkhead, DR/backup RPO-RTO policy, lambda/kappa, API gateway/mesh, queueing theory, webhooks, data contracts. M, static.
11. DB-expert: DynamoDB reference, upgrade and replication-lag playbooks, FDW, matview depth per engine. S-M.
12. Mobile parity: UI/e2e tests, accessibility, navigation rules, RN workflow, release pipeline. L.
13. Web parity: bundle budget, audit, CSP/security headers for web-react; module selftest. S-M.
14. Cross-cutting templates: incident/postmortem, SLO (non-Go), load test, backup/DR policy, gateway, auth/OIDC, object storage, secrets manager, feature flags, data pipeline, ML serving. L total.
15. Skill auditing/papers: routing evals, eval corpora for the other skills, stale `.skill-optimizer` configs, paper notes beyond the cite index. M.

## Dispatched from this list (2026-12-08 night)
1 (rust parity), 7 (migration lint: mysql + mongo first), 10 (eight cards), 11 (db-expert references).
