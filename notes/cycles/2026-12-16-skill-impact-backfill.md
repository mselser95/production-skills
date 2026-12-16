# Skill-impact ledger backfill (2026-12-16)

Source quotes for `benchmarks/skill-impact.tsv` rows whose evidence lives in `STATE.md` on the `goal/state` branch
(`git show origin/goal/state:STATE.md`, tip 9ffb54ea at backfill time), which a clone of master does not carry. Each
excerpt is the verbatim line; the ledger row's `source` cites this file and the section below. The other backfilled rows
cite files in the repo directly (`benchmarks/eval/results/*.md`, `notes/cycles/*.md`).

Not backfilled, because no pass counts exist in any source: the prod-review seeded-recall comparison (the line below says
"bare 100 %, skill 100 %" without task or cell counts), and the N=3 re-measure of prod-architect (a skill arm only).

## prod-review-heldout-claude (STATE.md line 3100)
  - EVAL (prod-review, host claude, held-out, N=5, 240 cells, 0 timeouts, 1 invalid output): seeded recall at CEILING (bare 100 %, skill 100 %; sabotaged 60 % on python only) → no benefit measurable. CLEAN: bare 35/35, skill 24/35, all 11 failures = false_positives 1; clean-08-lease-keeper 0/5, rs-clean-02 2/5, clean-09 3/5, clean-02 4/5. Paired skill−bare clean Go −32 pp [−68,−4] (5 tasks) = "hurts"; skill arm ~1.6× tokens/time ($6.30 vs $3.63). Phase 0 evidence: the A/B RAN and does NOT show the skill helping. Open: grader may count warnings as defects; fixture clean-08 may hold a real defect; harness keeps no answer text.

## arch-overask-keep (STATE.md lines 3639-3641)
  as missing (b8431de6), new dev task arch-10. Paired live A/B dev (codex, skill arm, old vs new): 2/8 vs 3/8, over-asks
  2 -> 0. Rerun of 4 failing after fixes: 2/4 (arch-02 asked again, noise vs rule unknown -> needs N>=3). Grader was too
  literal twice (trigger windows b8431de6, arch-09 question topics d9510889). Verdict: KEEP; re-measure with N=3.

## prod-new-crud (STATE.md lines 3711-3713)
## Batch 73 (2026-12-12 afternoon) — prod-new cycle closed, fan-out at 12-16 agents, master red 3 h then green at 1363ff17
- prod-new CRUD cycle: DEV A/B runs 3-5 NEW 4/7 -> 5/7 -> 6/7 vs OLD 2,1,1 (fc64c9c8, 16ff2059); held-out N=3 NEW 8/9 vs OLD 6/9,
  scaffold 2/3 vs 0/3, no stop regression -> PROMOTED (3a705b47). Fixes on the way: grader FPs (empty secrets, mapping declines,
