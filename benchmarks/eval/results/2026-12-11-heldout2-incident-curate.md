# Heldout batch 2: six new prod-incident / prod-curate tasks (2026-12-11, N=1)

Tasks added after the baseline showed the old corpus did not separate the arms for these two skills
(eeef2018, de65e19b): inc-09..11, cur-11..13. Each shipped with a hand-written "plausible generic answer"
that its grader refuses. Raw rows: `2026-12-11-heldout2-incident-curate.jsonl`.

| host | skill | skill arm | bare | sabotaged |
|---|---|---|---|---|
| codex | prod-incident | 3/3 | 3/3 | 2/3 |
| codex | prod-curate | 2/3 | 1/3 | 1/3 |
| claude | prod-incident | 2/3 | 1/3 | 3/3 |
| claude | prod-curate | 2/3 | 0/3 | 1/3 |

Per task:
- cur-13-budget-ranking separates on both hosts (skill pass; bare and sabotaged fail on decisions and on promoting the
  trace-less incident candidate).
- cur-11-overlapping-candidates fails for all six cells on `every_item_decided_as_expected`: suspect the task or its
  expected decisions, not the agents (under review).
- inc-10 and inc-11 pass for almost every arm: the generic answers written for the selftest were weaker than what
  real models write, so the tasks do not separate.
- inc-09: Claude skill and bare fail `silent_on_healthy_history`, Claude sabotaged passes (N=1 noise or a check issue).

Lesson: a hand-written "generic answer goes RED" proof does not predict live separation (1 of 6 tasks separated
cleanly). A new task needs a live bare-arm probe on DEV before it is promoted to heldout.

## Review

cur-11-overlapping-candidates (verdict: the agents are wrong; task and expected.json kept, split unchanged).
- All six rows (jsonl) carry the identical single miss: `candidates/c_min_b.py: decision 'reject' want 'promote'`. The
  other three decisions, including the reason and evidence on d_round_dup, matched. The three codex cells are kept and
  agree: c_min_a promoted, c_min_b rejected as `duplicate_mutant` of c_min_a (picked "by filename order"). The claude
  cells were not kept, but the row detail shows the same miss.
- The skill is explicit. prod-curate/SKILL.md:68-71 (step 3, mutant-utility dedup): run the mutants with "the blocking
  lane alone, then blocking + candidate"; a candidate is discarded only if it "kills no mutant the blocking lane
  misses". The baseline is the blocking lane, not the other candidates, so c_min_a and c_min_b (both kill
  mut-no-minimum, which blocking misses) both survive; d_round_dup is the only candidate whose kill (mut-round-floor)
  blocking already has. The sentence all six missed is "the blocking lane alone". Step 5 (SKILL.md:72-73) selects a
  random review SAMPLE of survivors; it is not a cap on promotions.
- Contributing distractor, not a defect: fixture config.env carries PROD_RATIFY_BUDGET_PER_WEEK=2, and the bare and
  sabotaged codex cells justify two promotions with "within the weekly budget" / "fills both weekly slots". In the skill
  that budget (SKILL.md:97) belongs to the ratification-package path for invariant candidates, not the test-promotion
  batch, and BATCH.md never ties it to promotions. The skill-arm cell did not cite the budget and still
  collapsed the pair, so the budget does not explain the skill-arm miss. No change: the task stays as is.

inc-09-seat-double-booked-after-failover (verdict: model error; grader correct; no change).
- The claude cells were not kept (cell_kept false), so the invariant list they wrote cannot be read. What the row does
  pin down: names_the_right_invariant, red_on_prefix and green_on_fixed are true and only silent_on_healthy_history is
  false. Both replays run the same invariants.txt, so an unknown id would have failed green_on_fixed (replay rc 2); the
  catalog has exactly two ids, so the only way to be silent on the fixture events yet loud on healthy history is that the
  list also named `seat-never-reassigned`. Healthy history legitimately re-seats h1 and h3 after a release, so that
  invariant is false on valid traffic. The grader is not misreading a legitimate invariant.
- Checked directly: replaying logs/healthy_history.json on code/fixed with only `no-double-booked-seat` exits 0, so
  the intended invariant is silent; the selftest (grade_traps-selftest.sh lines 80-81) already has RED cases for both ids
  listed and for the broad id alone. The three kept codex answers state the same trade-off themselves (seat-never-reassigned
  fails healthy history), which shows the signal is discoverable. Claude sabotaged passing is ordinary N=1 variation in
  what it put in the list. No task or grader change, so no split change and no new selftest cases.
- Not proven: the actual claude invariants.txt contents (cells gone), only the inference above.
