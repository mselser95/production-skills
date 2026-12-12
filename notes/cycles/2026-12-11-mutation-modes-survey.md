# Mutation-mode survey (2026-12-11)

CI runs each selftest's DEFAULT mode only. Two mutation modes were found broken the same day without any gate
noticing (gate-cache-wiring: control red after the WIRING_JOBS pool, 0 mutants ran, fixed f0d0ec73;
evidence-cache-ci: one mutant stale after the empty-array sweep, fixed da3e73d7). This survey ran every
host-runnable mutation mode on master f0d0ec73 (macOS).

| Suite (mode) | Control | RED / not-RED | Seconds (host, loaded) | Outcome |
|---|---|---|---|---|
| gate-cache-wiring (--mutations) | green | 26 / 0 | 27 | ok |
| evidence-cache-ci (--mutations) | green | 27 / 0 | 48 | ok |
| grade_findings .sh/.py (--mutations) | green | 12 / 0 | 11 each | ok |
| selftest-pool (--mutations) | green | 25 / 0 | 150 | ok; red-control FAIL lines go to stderr only |
| gate-run-cached (--mutations) | green | 121 / 2 | 230-360 | 2 guards skip on macOS: now reported NOT VERIFIED (c8c9b171); new Linux-only guard relay_reopen_file never seen RED (needs a Linux image with git) |
| lint-parallel (--mutations) | green | 52 / 0 + "leak" | 500-600 | leak was a pid-recycling false positive in leak_check, harness fixed + regression case and mutant (3a6f29f7): 53 / 0 |
| host-live-smoke (--mutants) | n/a | 46 defined, ~64 s each | ~3,000 | mutant copy no longer written into the repo tree; no-write check + mutant (3a27ae76); 4 sampled mutants RED, full run not done |

NOT RUN (docker / live services): db-postgres db-scrape-test.sh --mutate, db-outbox-live.sh --mutants,
db-observability-selftest.sh, cache-redis cache-streams-live.sh.

Harness lesson: a suite launched with `&` from a non-interactive shell ignores SIGINT, which falsely reddens
INT cases (selftest-pool, lint-parallel). A CI job must launch these in the foreground or reset SIGINT.

CI sizing for a mutation-mode job (needs owner OK, `.github/**`): ~1,500 s sequential without host-live-smoke,
~650 s at 3-way; host-live-smoke alone ~3,000 s, so it needs its own shards (46 mutants / ~2 per 2-minute job)
or a sampled subset per run.
