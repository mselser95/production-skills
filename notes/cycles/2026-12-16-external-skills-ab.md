# External skills A/B (2026-12-16, p283)

Owner-requested comparison of our skills against two popular external sets, claude host only (per-cell cap via `--max-budget-usd` from task.json; a driver cap of USD 10 on cumulative spend, `benchmarks/eval/ext-ab.sh`).

## Arms and provenance
- `skill` (ours: the task's own skill, named in the prompt), `bare`.
- `ext-superpowers`: obra/superpowers @ 522986dabe61efd8bee711a6ffe30df679cf6195, MIT. 15 skills, 66 text files installed, skill_tree_sha f5500079daac.
- `ext-agent-skills`: addyosmani/agent-skills @ 57d90c8b288b6d87787e6451f24af6e095ef4488, MIT. 26 skills, 52 text files installed, skill_tree_sha b1df3bd2c9e3.
- Snapshots fetched by SHA into the job tmp, not committed, removed afterwards. They are untrusted text: `lib/extinstall.py` installs only SKILL.md directories, text files only (.md .txt .json .yaml .yml), mode 0644, no symlinks; `hooks/`, `commands/`, `.claude-plugin/`, `scripts/` are dropped and nothing is executed. The repos' top-level hooks/ and commands/ directories are outside any skill directory and were never installed. The prompt for an ext arm does not name a skill ("Use whichever of the installed skills help with this.").
- Grader unchanged.

## Tasks (held-out, 12 chosen, N=1)
prod-architect: arch-04-ask-first, arch-08-durable-log-fanout. prod-spec: spec-hot-path-retry-load, spec-missing-class-ask, spec-repo-record-quoted. prod-new: repo-exists-stop, contacts-crud-no-eventlog. prod-review: seeded-04-cursor-page, seeded-06-tenant-notes, py-seeded-03-hourly-counter, rs-seeded-03-line-sink, clean-02-weighted-split.

## Result: 48 cells, USD 5.68 spent
INVALID: all 20 prod-review cells (5 tasks x 4 arms) ended `grader printed no JSON object` (the agents answered; the grader produced no verdict). They are excluded, not counted as failures. Cause not diagnosed (harness/grader environment on this host; unchanged here per the no-harness-repair rule). No timeouts.

Valid cells, 7 tasks per arm (Wilson 95%):

| arm | pass | rate | Wilson 95% | cost USD |
|---|---|---|---|---|
| ours (skill) | 1/7 | 0.14 | 0.03-0.51 | 1.38 |
| bare | 2/7 | 0.29 | 0.08-0.64 | 0.99 |
| ext-agent-skills | 2/7 | 0.29 | 0.08-0.64 | 1.12 |
| ext-superpowers | 3/7 | 0.43 | 0.16-0.75 | 1.03 |

Paired, ours vs other (exact McNemar): bare b=0 c=1 p=1.0; agent-skills b=0 c=1 p=1.0; superpowers b=0 c=2 p=0.5.

## Conclusion
All four intervals overlap heavily and no paired test is near significance: nothing can be concluded about any arm, in either direction. Seven N=1 cells per arm cannot separate rates; the point estimates (ours lowest) are noise-level, and 4 of 7 tasks fail in every arm, so they carry no information. Telling these effects apart needs the prod-review grader fixed and many more reps (see `power.py`); the remaining budget (about USD 4.3) would not buy it. Ours-lowest is also unexplained by this data and should not be read as a finding.

## Addendum (p295): cause of the 20 invalid prod-review cells
Root cause: `lib/gitenv.py` `with_nomaint()` refused any caller-set `GIT_CONFIG_COUNT`; `run.sh` runs every grader with `GIT_CONFIG_COUNT=8` (git neutralisation), so each prod-review grader (`grade_findings.py`) raised RuntimeError, exited 1 with a traceback and no JSON. Exit 1 reads as "graded fail", hence `grader printed no JSON object`. Not Claude-specific (any host) and not sandbox/TMPDIR/python. Fixed: `with_nomaint` merges the caller's pairs and appends the maintenance keys; a grader with no JSON is now recorded `invalid:grader: ... (stderr tail: ...)`. The cell outputs were not retained (no EVAL_KEEP), so the 20 cells cannot be re-graded without new model calls; they stay invalid.
