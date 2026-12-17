# Citation check (2026-12-16)

`scripts/citation-check.py` range-checks every `path:line` / `path:a-b` citation in `notes/**/*.md`, `docs/**/*.md`,
`prod-architect/cards/**` and `*/SKILL.md` (pipeline-lint covers only `_shared/pipeline.yaml`). Classes: MISSING-FILE, OUT-OF-RANGE,
DRIFTED (a double-quoted snippet of 12+ chars on the citation's line is absent from the cited lines +-2).

Policy: SKILL.md, docs and cards FAIL on MISSING-FILE / OUT-OF-RANGE (live guidance; DRIFTED only WARNs). A note is dated by its filename:
newer than 7 days is WARN, older or undated is INFO. Exit 1 on any FAIL (or any WARN with `--strict`). A bare basename several files carry
(`SKILL.md`) is skipped, never guessed. The selftest is `scripts/tests/citation-check-selftest.sh` (fixture per class, mutation per class).

## Counts on master (origin/master at the time of the run)

| class | FAIL | WARN | INFO |
|---|---|---|---|
| MISSING-FILE | 0 | 1 | 0 |
| OUT-OF-RANGE | 0 | 2 | 0 |
| DRIFTED | 0 | 6 | 0 |

Every note in the repo is under 7 days old, so every finding is a WARN and none is INFO yet.

## FAILs

None. Nothing in SKILL.md, docs or cards cites a missing file or a line past the end.

## WARNs (notes under 7 days old; historical records, not edited here)

- 2026-12-16-pipeline-graph note, line 22: cites prod-new/SKILL.md lines 396-401 (the file has 283 lines now). The trigger of this task.
- 2026-12-12-prod-new-grader-fixes note, line 15: cites production.yaml line 217 (148 lines).
- 2026-12-12-flaky-under-load paper, line 33: cites scripts/tests/install-hosts-selftest.sh lines 136-140 (file gone).
- DRIFTED: the pipeline-graph note (lines 17 twice, 35), the prod-new-crud-stop note (line 8), the flaky-under-load paper (line 87), the
  mutant-real-fault-coupling paper (line 37).

## Wiring

Master has 0 FAIL, so the check is in `make lint` (after `skill-frontmatter-lint`, output discarded, exit code gates).
