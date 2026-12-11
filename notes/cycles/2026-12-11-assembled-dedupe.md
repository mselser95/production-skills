# Assembled-unit verify suites: drop the duplicated selftest CPU (2026-12-11)

Open Stage-2 item "assembled-suite duplication decision". Decision: the assembled layer proves the assembled module
is the SAME bytes as the module tree and exercises only what the assembled layout can break; it no longer re-runs
the module's full mutation selftest. Implemented once, in `scripts/tests/lib/assembled-unit.sh` (`au_verify_body`),
so every `assembled-unit-*-verify` suite and `assembled-unit-broker-cache` benefits.

## What the removed run guaranteed, and where that now lives

- Full selftest on the assembled copy (every mutation case, plus the module's own layout cases). It re-ran the
  same cases on a copy that assemble.py produces from the same files. Now: the copy is proved byte-identical to
  the tree (new case, root-level module files -- module.json, README.md, .gitignore -- excluded: assemble.py does not place them as such), so the tree verdict from the
  module's own suite (e.g. `cassandra-selftest.sh`) carries over. A copy that differs, or a file lost in assembly, goes RED.
- "Count-only hook equals the real assembled run" (rows with a hook). Dropped as a pure duplicate of the module
  suite where that suite checks its hook against its own run (nats, rabbitmq, sqs, kafka, pulsar, memcached, sqlserver, oracle,
  cassandra lint count). LOST for modules whose own suite does not assert hook == run (mysql, mongo, sqlite, opensearch, clickhouse, dynamodb, redis):
  a wrong `would run: N` hook there is now seen only by the tree-vs-assembled guard (tree > assembled count), not by an equality check.
  Accepted: the count is informational; the cases themselves still run in the module suite.

## What stays real in the assembled layout

Assembly placement (assemble.py), the unit Makefile wiring and relative paths (`make -C <asm>/<unit> verify` runs
check-fast and the lint for real, then reaches the selftest, which runs with SELFTEST_COUNT_ONLY=1: path resolution,
the manifest-skipped announcement and the case count, no case executed), the docker-shimmed promtool calls on the pinned
image, the module.json-less announcement guard. Per-layout check-fast with its mutations stays in
`assembled-unit-<module>-selftest.sh` (untouched).

## Lost

Execution, in the assembled root, of the module selftest's mutation and layout cases (e.g. cassandra's `--root "$T/asm"` cases).
They build their own assembled trees from the module's files inside the tree run, and the assembled copy is
byte-identical, so a divergence would need a bug in how the selftest resolves ITS OWN location from an assembled root
(only the count-only path now exercises that).

New cases per suite: byte-identity, drift mutation, dropped-file mutation (3); removed: the hook-equals-real case (rows with cnt=1).
