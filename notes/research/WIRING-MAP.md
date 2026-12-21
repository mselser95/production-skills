# Registry wiring map for the 10 new modules (scout, 2026-12-04, origin/master)
Every shared edit belongs to the ONE wiring task (Wave W); the module implementers never touch these files.
- Kinds: monorepo_check.py:33-36 KINDS (kind → top dir, languages), :167-180 path rule (top None ⇒ path == "db"),
  :77-78 MANDATORY[kind] (KeyError if missing; also monorepo-ci-matrix.py:55), :84 TS_KINDS.
- "Ask make" branches keyed on kind in (service, database): monorepo_check.py:644, :1359; monorepo-run.sh:96;
  monorepo-ci-matrix.py:21. Every other kind falls into pnpm. New make-driven kinds (cache, broker, infra) go here.
- VERIFY_RUNS_CHECK_FAST monorepo-ci-matrix.py:41 (service languages; add node if its Makefile verify runs check-fast).
- CI: monorepo-ci.yml setup steps per language (:95-136) and the run-step case (~:161-169; `*)` FAILS unknown
  languages); the allowed `if: matrix.language == '(go|rust|python|ts)'` regex in monorepo-root-ci-selftest.sh:418.
- Assembler: scripts/assemble.py:258 UNIT_DIRS (kind → dir), :692-696 path must equal the kind dir, :1091-1093
  one-database rule (== "database"). The language is not validated.
- Docs: monorepo-root docs/repo-schema.md:11,:16-21,:35; monorepo-root README toolchain table ~:221-280.
- Selftests with enumerations: monorepo-root-ci-selftest.sh:1202,:1220 (go/python/rust cases);
  monorepo-assembly-selftest.sh:46-57 (named modules); assemble-multi-unit-selftest.sh:317 (service list);
  the assemble-parity golden lists only the 3 services.
- Discovery: module-local selftests prod-new/modules/<m>/scripts/tests/*-selftest.sh are globbed
  (evidence-record.sh:287), BUT each suite needs a row in benchmarks/selftest-weights.tsv
  (evidence-shard-selftest.sh:42 refuses otherwise) → the wiring task adds rows with measured seconds.
- probe-wiring only covers _shared/probes: module scripts need no entry.
Decisions for the wiring (Wave W):
- database kind: path is per language (sql → db, mongodb → mongo); the one-database rule becomes one per language.
- New make-driven kinds: cache (redis|memcached), broker (kafka|nats|sqs), infra (terraform|ansible|kubernetes);
  their paths follow the BRIEF table. service gains node; decide pnpm vs make for it from the service-node research.

## Found in reviews (add to the wiring task)
- monorepo-root/scripts/monorepo-ci-matrix.py:41 VERIFY_RUNS_CHECK_FAST: add `node` (service-node verify already runs check-fast; without it a Node unit runs check-fast twice). Check the same for every new language.
- CODEOWNERS (or an equivalent required review) on pinned-content blocks in module checkers (kafka_conf.py PINNED, nats generator): a re-pin is otherwise only a visible diff (Opus, kafka final review).
