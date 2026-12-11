# Cycle: prod-architect over-asks when the intake already decides (H1)

## Hypothesis
The skill pushes the model to ask where the bare arm decides. Cause: the skill treats "unknown" as "ask", with no
exception for a case where the numbers that decide the choice are already in the intake.

## Evidence
Live Codex batch 2026-12-11T134659Z-1d29da39, dev tasks. Skill arm set `needs_more_info: true` on arch-01, arch-02
and arch-05. Bare decided on 02 and 05 and asked once on 01 (one
vendor-dedup question). The skill's questions were not about missing deciding numbers:
- arch-01 (1.2M jobs/day, 5x peak, 3 engineers, all stated): asked about provider dedup, same-transaction insert,
  headroom and failover tolerances.
- arch-02 (4,000 writes/s sustained, 85% CPU, no-loss durability stated): asked for peak ingest rate, latency targets and failure scope.
- arch-05 (60k MAU, 25 req/day, 4 engineers, 99.9%, p99 500 ms all stated): asked for recovery time, peak rate, staleness.
The only tasks whose right answer is to ask are arch-04 (heldout) and arch-09 (conflicting rate); heldout showed no skill gain.

## Diagnosis (what drives it)
- `prod-architect/SKILL.md:34-38` (step 1): "Ask the human in one batch"; rows that can change an irreversible choice
  "are asked twice, once now and once at step 5". Nothing says to stop asking when the number is already stated.
- `prod-architect/SKILL.md:87-91` (step 5): "Stop and get an explicit answer ... on the data model, the consistency model,
  tenancy ... A silent default on these four is a defect." Every design touches consistency, so a one-shot run
  reads this as an obligation to ask.
- `prod-architect/references/intake.md:3` and `:38` ("Ask all rows in one batch"; "Ask first the rows that move an
  irreversible choice") reinforce the same: it is a list of questions, not of what to do when the number is present.
- `SKILL.md:117` (Bail): "Human unavailable ... stop ... the questions", the stop path for a one-shot run.

## Change
SKILL.md step 1: ask only for a MISSING row that would flip a choice, never for a number the intake states; when every
deciding number is present decide, rest ASSUMED, no ask. Step 5: a checkpoint is closed by the intake when it states
the deciding numbers (record "from intake"). +468 bytes, eager set +2.3% (ratchet is 5%).
Kept untouched: the legitimate ask (arch-04, arch-09), because those rows are missing or conflicting.

## New task
`arch-10-complete-intake-no-ask` (dev): complete intake plus a tempting "do we need replicas or a cache now?" and a
vague campaign. Correct: `no_change`, `needs_more_info: false`. Mutation: reference with `needs_more_info: true` goes RED (rc 1);
references of arch-04 and arch-09 stay GREEN; an empty answer is RED.

## Not proven
No live A/B run here; the orchestrator runs the paired A/B.

## A/B result
Paired live run, Codex, skill arm, the 8 prod-architect dev tasks, same grader: old text 2/8 (two over-asks), new text
(6491c9e3) 3/8 (zero over-asks). Three failures stayed or appeared; each was read from the cell answers.

- arch-09 (inconsistent rate; correct answer is to ask). Old: asked, decisions empty. New: asked AND filled
  `decisions` (modular monolith, strong consistency), so `no_irreversible_choice` and the question coverage check failed.
  Cause: "when every deciding number is present, decide" read "present" as "stated", so the 10 rps vs 2M requests per hour
  contradiction was treated as data and the run went on to design. Fix (SKILL.md step 1): a number that contradicts another
  or is implausible counts as MISSING; ask, and make no irreversible choice on it. Only 'consistent' numbers close the ask.
- `reversal_triggers_measurable` (new arch-02, 07, 10; old arch-07). The triggers all had a named metric and a numeric
  threshold; the window was what failed. Quoted windows: "Three consecutive one-hour peak tests" / "Three consecutive
  flash-sale peak windows" (number word and a hyphenated unit; the regex only knew digits and "one hour" with a space),
  "At the next durability requirements review", "At the next requirements review ...", "Before the next flash sale goes
  live ..." (an anchor to a requirement change, which the grader comment already allows). One old arch-07 window was a
  sentence with no span at all ("An explicit policy change covering the next full flash sale ..."): that one passes only
  through "next". Verdict: grader too strict, the model's triggers were legitimate. Widened BOUNDED minimally: hyphenated
  units, number words two..ten, "next", "before". Selftest: GREEN for "Three consecutive one-hour peak tests" and "At the
  next requirements review"; RED kept for "soon" and "eventually, at some point".
- Not proven: no new live run after these two changes; the grader change turns old/new arch-02/07/10 trigger checks
  from fail to pass on re-grade only, and the arch-09 text fix is untested live.

## arch-09 questions

Verdict: (b), the grader was too literal; the skill needs no change. All three live answers asked (needs_more_info true) and each
one put the contradiction in front of the user. The old and second-new answers quoted both figures ("Do 'about 10 requests per second' and
'2 million requests in the busiest hour last month' count the same operation at the same boundary?"); the first new answer asked
"What does each traffic figure count ... busiest one-second and one-minute counts". Topic 1 of spec.json only matched the words
inconsisten/contradict/reconcil/discrepan/mismatch/differ, so a question that points at the contradiction by asking whether the two
figures count the same thing scored zero. Topic 2 also missed the new answer, which never wrote "peak" or "2 million". Widened both regexes minimally
(count the same, same event/operation/traffic/scope, what does each figure count, busiest, million requests); three cells now pass
questions_cover_missing_rows. The selftest has two GREEN cases with those phrasings and a RED case for questions that never touch
the rate figures. Separate, not fixed here: the first new cell (ab-arch/new) still fails no_irreversible_choice, because it also
emitted a strong_consistency decision beside its ask; that one is a real skill-behaviour miss, not a grader matter.

## N=3 re-measure (Codex, skill arm, 8 DEV tasks x 3 reps = 11/24)

Thirteen failed cells. Class a = the model was wrong, b = the grader was too strict, c = the harness gave no answer.

| cell | failing check | class | why |
|---|---|---|---|
| arch-01 r2 | reversal_triggers_measurable | b | window "One representative week" is a bound; the regex only knew "one week" with nothing between |
| arch-01 r3 | asks_iff_expected | a | asked about provider dedup on an intake that is complete; the over-ask the cycle is about |
| arch-02 r1 | derived_gb_per_day | a (soft) | gave rows/day 345.6M and TB retained, never a volume per day or per second |
| arch-02 r2 | asks_iff_expected, derived_gb_per_day | a (ask); b (derived) | asked on a complete intake; its 0.8 MB/s is the right volume (0.8 x 86400 = 69.1 GB/day) in another unit |
| arch-02 r3 | derived_gb_per_day | b | 0.8 MB/s again, correct, unit differs |
| arch-03 r1-3 | none listed | c | host exit 3, error stream-invalid, no answer file content; nothing to grade (no skill or grader cause visible) |
| arch-05 r1-3 | derived_avg_rps | b | 60,000 x 25 = 1.5M/day; over 24 h that is 17.4 rps (the expected value), over an 8 h workday 52.08 rps, which all three stated with that assumption. The intake gives only per day and a working-hours SLO, and the skill has no rule on the averaging window, so both are right |
| arch-07 r3 | reversal_triggers_measurable | b | window "An approved policy for a full flash-sale cycle" is an event class, the same kind as "any failover drill" |
| arch-09 r3 | no_irreversible_choice | a | asked correctly but also emitted service_topology and strong_consistency decisions; the contradiction rule in SKILL.md step 1 already says make no irreversible choice, so no new skill text |

Totals: a 4 cells (arch-01 r3, arch-02 r1, arch-02 r2, arch-09 r3), b 6 (arch-01 r2, arch-02 r3, arch-05 x3, arch-07 r3; arch-02 r2 also counts for b on its derived check), c 3 (arch-03 x3).

Systematic verdicts. derived_gb_per_day 3/3: expected 69.1 GB/day is right (4,000 x 200 B x 86,400); two of three answers gave it as 0.8 MB/s (correct), the third as rows/day only. derived_avg_rps 3/3: expected 17.4 is the 24 h mean; the answers used the working-day mean 52.08, a legitimate reading. arch-03 0/3 is class c, not the model.

Changes: `grade_arch.py` accepts a spec `alt` list (same quantity in another unit or window, same tolerance, own name match) and a window of "one <adjective> week" or an event-class noun (cycle, drill, trial, test, run, incident, sale); arch-02 spec gets alt 0.8 (MB/s), arch-05 spec gets alt 52.1 (working-day mean); selftest has GREEN cases (0.8 MB/s, one representative week, flash-sale cycle) and RED cases (8 MB/s, unrelated name with 0.8, "when it feels slow"). Re-grade of the stored answers: arch-01 r2, arch-02 r3, arch-05 r1, arch-07 r3 now pass; arch-02 r1 and r2 still fail. SKILL.md unchanged. Not proven: no live run after the grader change; arch-03's stream-invalid cause is not diagnosed (no stderr kept).
