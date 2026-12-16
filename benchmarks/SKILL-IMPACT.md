# Skill-impact ledger

`benchmarks/skill-impact.tsv` records every A/B decision about a skill (or a change to one): who won, on which task set,
with what counts and Wilson 95 % intervals, at what cost, and what was decided. It exists because the verdicts were
scattered through `STATE.md` (branch `goal/state`) and `notes/cycles/*`, and a skill with no measurable benefit (prod-review:
seeded recall bare 100 % = skill 100 %) had no keep/cut decision on record. Prior art: addyosmani/agent-skills
`evals/skill-impact.md` (an append-only ledger of rejected changes) and gstack `docs/cut-skills.md`.

## Rows

One row per decision, tab-separated, header in the file: `date skill change host taskset test_arm test_k test_n test_lo test_hi
base_arm base_k base_n base_lo base_hi cost_usd decision source`.

- `skill` is a `prod-*` skill, or `ALL` for a pooled run over several skills (kept as evidence, never counted by the CUT rule).
- `taskset` is `dev` or `held-out`. Only a held-out row can protect a skill from the CUT rule.
- Counts are task-cells passed over cells run, per arm; `test_*` is the arm under test (skill, or NEW text), `base_*` the
  reference (bare, or OLD text). The interval is the Wilson 95 % interval (z = 1.96) of k/n, 3 decimals; never copied from a
  source that does not state counts. A comparison with no counts in any source gets no row.
- `cost_usd` is the total spend of the compared arms when the source reports it, else `n/a`.
- `decision`: `KEEP` (the evidence supports the skill or change), `REJECT` (it does not, or it hurts), `INCONCLUSIVE`
  (too few tasks or cells to separate the arms), `CUT-CANDIDATE` (the rule below fired and the owner was asked).
- `source` is a file in the repo (optionally `#anchor`). Evidence that lives only on the `goal/state` branch is quoted
  verbatim into a note under `notes/cycles/` first, and the row cites that note.

## Append-only

Rows are only ever added at the end. A wrong row is corrected by a new row that cites it, never by an edit. The checker
compares the file with its merge-base with `origin/master` and refuses an edited, reordered or removed line.

## The CUT rule

A skill with at least two `INCONCLUSIVE` or `REJECT` rows and no `KEEP` row on `held-out` tasks becomes a CUT-CANDIDATE, and the
owner is asked (`python3 -I -B scripts/skill-impact-check.py --candidates` lists them). Nothing is ever deleted automatically: the
candidate list is a question, and the answer, `KEEP`-ing the skill with new held-out evidence or cutting it, is a new row.
Most candidates today are only under-measured (N = 1 per task, 2 to 3 tasks per skill), which is a call for more held-out
tasks, not proof of no value; the rule keeps the question on the table until a held-out KEEP exists.

## Checks

`scripts/skill-impact-check.py` (gate `skill-impact`, selftest `scripts/tests/skill-impact-selftest.sh`) checks the schema,
the Wilson math within 0.002, that every source path exists, and append-only against the merge-base.
