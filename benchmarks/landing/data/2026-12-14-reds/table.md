| # | first red | commit | failing check | class | ran locally | pushes on red | time to green | fixed by |
|---|---|---|---|---|---|---|---|---|
| 1 | `672adb83` 12-13 01:59 | Merge origin/master into p63/lint-cache-digest | mutation-modes lint-parallel (7 of 13 shards): shellcheck timeout/signal cases under host load (the plain lint-parallel suite was selected; the mutant loop is CI-only) | flake-timing | no | 1 (0 red) | 6 min | `7181730e` Merge origin/master into p68/guard-budget |
| 2 | `16db7004` 12-14 00:10 | heldout-seen: a seen task's promotion record must state skil | selftests shard 12 eval-promotion-selftest: pending-probe allowance expired 2026-12-14 (clock-dependent data) | time-bomb | no | 1 (1 red) | 13 min | `200dc8c2` eval-promotion selftest: pin the clock for the a |
| 3 | `bf3c8b4c` 12-14 00:29 | Merge remote-tracking branch 'origin/master' into p81/pr-yam | eval harness (extras) prod-ops/_lib/grade_ops-selftest.sh | flake-timing | no | 1 (1 red) | 6 min | `cbc1ebc7` Merge remote-tracking branch 'origin/master' int |
| 4 | `e8ff9e6e` 12-14 00:43 | Merge remote-tracking branch 'origin/master' into p82/eval-r | selftests shard 1 prepush-budget-selftest: expected 0 9 actual 0 10 (upstream guard-eval-budget changed the count) | semantic-merge | yes | 3 (0 red) | 12 min | `91b154bb` Merge remote-tracking branch 'origin/master' int |
| 5 | `c9dec0c9` 12-14 01:50 | doctor: shellcheck fixes | attest mutation-trend: executed mutation-baseline NO-COUNT doctor-selftest.sh | gate-not-selected | no | 15 (11 red) | 68 min | `5012fffe` Merge remote-tracking branch 'origin/master' int |
| 6 | `65573f22` 12-14 03:09 | Merge remote-tracking branch 'origin/master' into p101/heavy | suite-inputs trace shard 0: coverage-ratchet-selftest exits 1 under strace | gate-not-selected | no | 0 (0 red) | 5 min | `6c10e54d` Merge remote-tracking branch 'origin/master' int |
| 7 | `49de7b2a` 12-14 03:20 | eval: gitenv: no bytecode from graders, countable selftest s | eval harness (extras+core) gitenv-selftest: race control did not reproduce, proof vacuous | flake-timing | yes | 4 (2 red) | 28 min | `13bfe2a8` Merge remote-tracking branch 'origin/master' int |
| 8 | `cc66d07a` 12-14 05:52 | decision-loop: replace 'from memory' sources with checked ci | fast gates card-coverage: UNCOVERED sources added upstream while card-lint got stricter | semantic-merge | yes | 6 (5 red) | 64 min | `74b22fe6` Merge remote-tracking branch 'origin/master' int |
| 9 | `3d034223` 12-14 07:46 | counts: regenerate | fast gates tool-install-integrity-fitness + ci-workflows-valid, suite-inputs undeclared tools (grype-db-pin) | gate-not-selected | no | 5 (5 red) | 43 min (open) | - |

| class | episodes | red minutes |
|---|---|---|
| gate-not-selected | 3 | 116 |
| flake-timing | 3 | 40 |
| semantic-merge | 2 | 76 |
| time-bomb | 1 | 13 |

episodes 9; red 246 of 1950 min (12.6% of the window); most common class gate-not-selected; pushes landed on a red master (closing run excluded) 36, of which red 25

| fix | reds prevented | how counted |
|---|---|---|
| p148 red-check | 25 red runs (upper bound) | red runs created while master was already red; a declared fix may still pass |
| p138 check-fast selection | 0 of 9 episodes | episodes whose failing check the p138 guard selects and master's does not |
| land-lock | 2 of 9 episodes | episodes classed semantic-merge (each side green alone) |
| stamp carry | 0 of 9 episodes | carry removes re-runs, not reds; it adds the semantic-merge residual |
