# Brief: a new database module in production-skills (recon of 2026-12-07, origin/master 546ffd23)

Model to copy: `prod-new/modules/db-mongo/` (29 files, 66 KB). Read ALL of it first, then `db-postgres` for anything mongo lacks.

## Anatomy (db-mongo)
- `module.json` (not rendered): `{"id":"db-mongo","requires":[],"conflicts":[],"source":".","slots":{},"unit_kind":"database","placement":{"mongo/**":"root","scripts/**":"root"},"units":[{"id":"mongo","kind":"database","language":"mongodb","path":"mongo"}]}`
- `<path>/`: compose.yml, compose.observability.yml, image.lock (images pinned by digest), Makefile (targets check-fast, verify, test), README.md, CLIENT.md, .gitignore, conf/, bootstrap/ (init, roles, migrate, tls-init), migrations/, schemas/, indexes/, queries/, gates/ (plan check), secrets/*.example, observability/{required-metrics.txt, RUNBOOK.md, image.lock, alerts/*.rules.yml + *.rules.test.yml}.
- `scripts/<x>-check.sh`: hermetic static gate (bash + python3, no docker, no network), its rules listed in the header.
- `scripts/<x>-live.sh`: needs Docker; brings the stack up, runs migrations, probes, tears down. Not run in CI.
- `scripts/tests/<x>-selftest.sh`: one mutation per rule of the check, hermetic, a few seconds.

## Contract (scripts/assemble.py docstring, lines 1-250)
- id == directory name; every source file must match a placement glob (first match wins, no catch-all); unknown manifest key = exit 2 (MANIFEST_KEYS at :248).
- `units: [{id, kind, language, path}]`; language regex `[a-z][a-z0-9]*`; for kind database the pair (kind, language) must be in FIXED_PATHS (assemble.py:262-268) — a NEW engine needs a row there AND the same row in `prod-new/modules/monorepo-root/scripts/monorepo_check.py` (KINDS :33-39, FIXED_PATHS :42-46). A selftest asserts both tables are equal and hard-codes their length (`scripts/tests/monorepo-root-ci-selftest.sh:1379`, `len(a) == 10`).
- Other shared edit points (WIRING, done by the orchestrator's wiring task, NOT by a module implementer): monorepo-ci-matrix.py:41, monorepo-ci.yml (:111 path regex, :231 run-step case), docs/repo-schema.md, monorepo-root README, `benchmarks/selftest-weights.tsv` (one row per selftest suite), `_shared/probes/probe-wiring.sh:182-216` (exemption rows for module scripts nothing invokes), `benchmarks/mutation-baseline.md`, `prod-architect/cards/` (a card's `tools:` must name the module id, or a row in coverage-ledger.tsv).

## House rules for the module
- Images pinned by digest in image.lock; licence of the engine stated in README (and it must be an open-source licence).
- Born with probes and metrics: an exporter, required-metrics.txt, alert rules WITH a rules test file, a RUNBOOK.
- Least privilege: separate roles for migration, application read-write, read-only, monitoring; no superuser for the app; TLS on by default where the engine supports it; secrets only as `*.example` placeholders (never a real-looking value: the pinned secret scan must pass).
- Migrations are forward-only files with a checksum/ledger table; a gate that reads query plans for the queries in queries/ (no full scan on the hot paths).
- Every rule of the check has a mutation in the selftest that turns it RED, and the mutation is asserted applied.
- Nothing vendor-branded in prose beyond the engine's own name; no text copied from books or papers.

## Lessons from the first two modules' reviews (2026-12-07) — apply from the start
- The check must PARSE, never grep one spelling. Reviewers bypassed: quoted / schema-qualified / lowercase identifiers, ALTER-added columns, flow-style and long-syntax compose ports, `network_mode: host`, a duplicate config key (the engine takes the LAST), a key under the wrong section, `GRANT ALL` vs `ALL PRIVILEGES`, backtick-quoted accounts, multi-line statements. Prefer introspecting the real result (apply migrations to a throwaway instance and read the catalog) where that is hermetic; otherwise tokenise (strip comments and strings, split statements) and enforce an ALLOWLIST, not a denylist.
- Secrets: no password in env, argv, healthcheck `test:` lines or logs. Scan every string of every service for `*PWD=`, `*PASSWORD=`, `-p<x>`, `--password=`. Never build SQL by shell substitution of a secret; test a password containing `& ' \ $ "` and a space.
- Hardening applies to EVERY service of every compose file (no counting).
- Migration runner: a lock for the whole run; a dirty/started state; refuse transaction-control statements, `USE`, `DROP DATABASE`, GRANT in migration files; state whether DDL is transactional on this engine and what a half-failed migration leaves; test two migrators at once and a migration failing halfway.
- Table rebuilds / destructive migrations need an explicit mode with a row-count guard: a silent cascade delete was reproduced.
- A collector or probe must never create the thing it observes; "up" must be false on a missing target.
- Plan gates: seed data for every table + statistics before EXPLAIN; resolve aliases; walk every table of the plan; the expectation must name an existing index; say that plans on synthetic data can differ.
- Backup/restore: RUN the drill live (backup → restore elsewhere → counts + checksum); a dedicated backup role; a backup-freshness metric and alert; a collector-staleness alert.
- The live script needs its own mutation proof (a manual lane): break TLS / a grant / an index and see it go red.
- Verify version-specific facts LIVE (`SELECT @@var`) and against the vendor's docs; defaults change between versions.
- File modes for secrets: 0400/0600, never world-readable.

## Second lesson (db-mysql round 2) — allowlists that fail closed
- A denylist over a rich config language loses: the server accepts `loose-`, `skip-`, `enable-`, `disable-` prefixes, unambiguous option PREFIXES, and several option groups; compose accepts `include`, `extends`, `env_file`, long-syntax mounts. Write the check as an ALLOWLIST: explicit allowed groups/keys/values for the engine config; explicit allowed top-level and per-service keys for compose; explicit allowed environment variable names; explicit allowed mount sources. Unknown → FAIL.
- One table of required settings, used by BOTH the hermetic check and the live read-back (`SELECT @@var` or the engine's equivalent), so a parse/semantics mismatch shows up live.
- Prefer behaviour checks to text checks: run the function that writes a client option file and parse its OUTPUT.
- No privilege SQL in shell files; only in the bootstrap SQL the role rule parses.
- The migration ledger must not be writable or droppable by migration SQL: its own schema + a privilege boundary, proven live by a denied statement.
- A live script must never discard the orchestrator's stderr; on failure print container state and health logs. A failure that passes on rerun is reproduced (back-to-back runs, teardown overlap), never retried.

## Third lesson (db-mysql round 3) — allowlist what the TOOLS read, not only the files you wrote
- Compose merges `compose.override.yml`, prefers `compose.yaml`, and reads `.env` (which can set COMPOSE_FILE and any interpolated path). The server reads every option file on its default list, including `~/.my.cnf` under the container's HOME. So: allowlist the unit's DIRECTORY LISTING (any unexpected file fails), allowlist bind TARGETS per service, and call the orchestrator through ONE wrapper that passes `-f` explicitly, disables the implicit env file and clears COMPOSE_* from the environment; prove it by behaviour with a hostile `.env`.
- A settings table needs a guard on the whole table (pinned checksum), not on a few rows.
- Schema rules must cover ALTER and CTAS, not only CREATE TABLE with a column list.
- The module manifest rule runs only behind an explicit `--manifest` flag: the assembler never ships module.json, so the shipped `make check-fast` must pass without it. Prove the unit's shipped check in an ASSEMBLED repo, both layouts.
- Old-vs-new statistical comparisons: 2 000 samples per cell minimum; 200 hides a 1 % regression.

## Fourth lesson (PRs #84/#85, 2026-12-07) — what CI demands of a new module beyond its own selftest
- Every new suite under `scripts/tests/` needs a row in `benchmarks/mutation-baseline.md` (count = the number before the suite's last "ok") and the total updated to the sum of rows; the attest job fails on a suite with no row. A module's own selftest under `prod-new/modules/<id>/scripts/tests/` is NOT globbed there, but needs its row in `benchmarks/selftest-weights.tsv`.
- The module selftest prints `manifest cases: run|skipped (...)` and honours `SELFTEST_ANNOUNCE_ONLY=1`; the check takes `--manifest`; the module is added to the table in `scripts/tests/lib/assembled-unit.sh` (a module shipping check-fast and in no list fails `assembled-unit-db-selftest.sh`).
- A test that needs N processes "queued behind a lock" must have each process SIGNAL readiness (ready-file), never sleep: a 0.15 s sleep failed 1 in 8 under load.
- Mutant cases that re-run a whole property/behaviour suite add up: each mutant runs only the cell it must turn red. The eval `core` leg hit its 10-minute CI limit this way.
- Time budget: a suite over 15 s wall is reported as over budget; design the selftest so the check's cases share one fixture copy.

## Fifth lesson (db-clickhouse review, 2026-12-07) — the allowlist rule applies to MIGRATION SQL too
- A migration gate that refuses bad words loses: `ALTER TABLE … MODIFY TTL` passed the check, the migration role held the privilege, and a live run deleted every row. Allow a LIST of statement kinds and ALTER actions; everything else fails closed; destructive changes only through the explicit operator mode with a row-count guard. Give the migration role only what the allowlist needs.
- Schema rules (partition key, sort key, TTL, profile limits) assert the exact allowed FORM and the constraint (min/max/readonly), never mere presence or a value alone.
- The live script's pinned grant set covers EVERY role, with set equality in both directions.
- A probe whose helper query fails must fail, never read as "0 = good" (`A && B || C`).
- A selftest case asserts the failure MESSAGE, not only that some rule went red: disabling one rule must turn at least one case red.
- A rules-test runner must not trust the tool's exit code: `tests: []`, a test pointing at another file, or an alert with no test all exit 0 (PR #86).

## Sixth lesson (db-clickhouse round 2, 2026-12-07) — prove it on a fresh checkout; one parser
- Hermetic proofs run on `git archive` of the staged tree, never on the working copy: git does not keep 0600, so a mode rule on committed `*.example` files was green locally and RED on checkout (control red, selftest 134 ok / 2 failed). The ORCHESTRATOR repeats the selftest on `git archive <commit>` in the container before sending a module to review.
- The hermetic check and the runtime runner share ONE classifier file. Two parsers drift: the runner accepted 15 statements the check refused.
- A guard names the object it protects AND the runner verifies the operation touches exactly that object.
- Derived data has a multiplicity rule: one materialized view per target; a second one double-counts silently.
- "Unchanged after refusal" is proven on an object that HOLDS data.

## Seventh lesson (2026-12-07, second review of db-cassandra): a pin must not sit on ordinary changes

Pinning every infrastructure file closed fourteen bypasses and opened two problems.

- **Pin what a user never touches; parse, with typed and bounded values, what they ordinarily change.** Adding a table, adding a role, changing memory or a port must be green with no repin and no edit of the check. Prove it: those ordinary changes are selftest cases. If ordinary work needs a repin, people repin blindly and the pin stops being a signal.
- **Security-critical values are rules, independent of the pin** (authentication, authorisation, TLS versions and ciphers, who may grant). Weakening one and repinning must still be red.
- **Privilege invariants beat a hashed grants file**: only the admin may grant or alter at keyspace level, nobody writes system keyspaces, a login role has a secret. A hash only says "changed".
- **A reviewed-exception marker excuses exactly one statement**: directly above it and naming its object.
- **A live mutant must reach the probe it claims to test.** One that dies at start-up for an unrelated reason proves nothing.
- The shipped module's pin block has a witness in its selftest, so a repin in a module change shows in two places.
