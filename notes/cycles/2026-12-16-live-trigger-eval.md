# Live trigger eval, first run (dev split only)

Tool: `benchmarks/routing/live.py` (selftest `live-selftest.sh`, fake model). Result: `benchmarks/routing/live-2026-12-16.tsv`.
Idea from Anthropic's skill-creator (`run_loop.py`): measure triggering with a live model, on should-trigger and
should-not-trigger queries, not with a lexical proxy.

## Setup

- Host and model: Claude only, `claude -p --model haiku`, no tools, no slash commands, no settings, no session. Haiku is the
  cheapest Claude model and skill choice is a short classification over a list the model reads. A stronger model may route
  better or worse; this run does not say.
- Presentation: a system-reminder with one `- name: description` line per `prod-*` skill (the shape Claude Code uses), the
  user message, and the instruction to answer with one skill name or `none`.
- Cache key: sha256(prompt version, model, rendered skill list, query). Cap: `--max-calls` and `--max-usd`, refused before any call.
- Split: dev only (97 items: 83 should-trigger, 14 should-not). Held-out stayed sealed (`--heldout` is required, numbers only).
- Spend: 97 calls, USD 0.0435 measured (estimate printed first: 0.1928; the estimate is deliberately high).

## Result (current descriptions, dev)

| skill | n | recall | precision |
|---|---|---|---|
| prod-architect | 8 | 1.000 | 1.000 |
| prod-bootstrap | 7 | 1.000 | 1.000 |
| prod-curate | 6 | 1.000 | 1.000 |
| prod-db-expert | 7 | 0.857 | 1.000 |
| prod-implement | 8 | 0.875 | 1.000 |
| prod-incident | 7 | 1.000 | 0.875 |
| prod-new | 9 | 1.000 | 1.000 |
| prod-ops | 8 | 1.000 | 0.889 |
| prod-review | 6 | 1.000 | 0.857 |
| prod-spec | 9 | 1.000 | 1.000 |
| prod-test-synth | 8 | 0.750 | 1.000 |
| none | 14 | 0.929 | 0.867 |

- Live top-1: 0.948 (92/97). Lexical proxy top-1 on the same items: 0.866 (84/97).
- Under-trigger (should-trigger answered none or another skill): 4/83 = 0.048 (2 answered none, 2 another skill).
- Over-trigger (should-not-trigger answered with a skill): 1/14 = 0.071.
- Lexical vs live: same answer on 81/97 (0.835). Both right 81; lexical right only 3; live right only 11.

## Misses (dev items, so naming them is allowed)

| id | request | expected | live | lexical |
|---|---|---|---|---|
| r056 | check implemented task T3 against its acceptance cases, which gaps remain | prod-implement | prod-review | prod-implement |
| r065 | write more tests so coverage goes up, implementation is done | prod-test-synth | none | prod-test-synth |
| r067 | encode this incident as a test so it never happens again | prod-test-synth | prod-incident | prod-ops |
| r082 | write the migration SQL for a NOT NULL column on a 400M row table without long locks | prod-db-expert | none | prod-db-expert |
| r129 | run a chaos experiment and a load test against the payment path | none | prod-ops | prod-review |

## Reading

1. The restrained "not for" clauses do NOT under-trigger on this corpus with this model: 95% of should-trigger dev
   requests reach a skill, and 79 of 83 reach the right one. The "pushy description" worry is not supported here.
   With 83 requests one item is 0.012, so an under-trigger rate is bounded to roughly 2% to 12% (95%, Wilson), not pinned.
2. The two under-triggers (r065, r082) are both plain requests with no skill vocabulary ("write more tests", "write the
   migration SQL"). That is the shape a pushier description helps: say the plain task first, then the qualifier.
3. The lexical proxy understates the live model (0.866 against 0.948) and disagrees with it on 16 items, so a proxy gain
   is weak evidence of a live gain. The two measures answer the same on only 83.5% of items.
4. r056 is a real overlap (acceptance check of an implemented task: implement or review) and r129 is arguably prod-ops
   territory; both may be label questions, not description bugs.

## Proposed changes (NOT applied; descriptions untouched in this task)

- prod-test-synth: add the plain-language trigger ("write more tests", "encode this incident/bug as a regression test")
  to the positive text. Reason: r065 answered none, r067 went to prod-incident.
- prod-db-expert: add "write the migration SQL / add a column to a large table" to the positive text. Reason: r082 answered none.
- Do not widen prod-ops: r129 over-triggered into it already.
- Test any edit with the held-out A/B (`live.py --split heldout --heldout`, old vs new descriptions, paired), not on dev alone.
  Run it with the same model and also once with the host's main model before trusting a change.

## Limits

One model, one prompt wording, one run, dev only. The list shown to the model has only the 11 `prod-*` skills; a real session
carries many more skills competing, which this does not model.

## A/B of the two proposed edits (p300)

### Preregistered rule (written BEFORE any run of the new text)

Adopt the new `prod-test-synth` and `prod-db-expert` descriptions only if, on the held-out split, run once for current and once
for new with the same model (haiku), prompt v1 and the same items:
1. overall held-out top-1 of new >= top-1 of current (does not drop), AND
2. held-out recall of prod-test-synth and of prod-db-expert, each, of new >= current (does not drop).
Precision is reported (per skill and for none) but is not a gate. Dev is run first only to confirm direction and is not part of
the rule. Held-out is run once per variant; no re-run, no tuning after seeing it. If the rule fails, the descriptions are
reverted and only the results and this note land. Budget: USD 1 total.

### Result (haiku, prompt v1; files `benchmarks/routing/live-ab-2026-12-16-{dev,ho}-{old,new}.tsv`)

| split | variant | top-1 | test-synth recall/prec | db-expert recall/prec | under / over-trigger |
|---|---|---|---|---|---|
| dev (97) | current | 0.918 | 0.625 / 1.000 | 0.857 / 1.000 | 6/83, 2/14 |
| dev (97) | new | 0.938 | 0.750 / 1.000 | 0.857 / 1.000 | 4/83, 2/14 |
| held-out (40) | current | 1.000 | 1.000 / 1.000 | 1.000 / 1.000 | 0/34, 0/6 |
| held-out (40) | new | 0.975 | 1.000 / 1.000 | 1.000 / 0.750 | 1/34, 0/6 |

Spend: USD 0.1244 measured (four runs, 274 calls). Note the current descriptions scored 0.918 on dev here against 0.948 in
the first run: the same model on the same text varies by about 3 items between runs, so a dev difference of 2 items
(0.918 to 0.938) is inside that noise.

### Decision: REJECTED by the preregistered rule

Held-out top-1 dropped 1.000 to 0.975 (one prod-review item went to prod-db-expert, whose precision fell to 0.750).
Condition 1 fails, so the descriptions are reverted; only this note and the results land. The recall condition would have
passed (both skills held at 1.000), and dev moved the intended way for prod-test-synth only (+1 item). Held-out is now spent
for this edit pair: a rewritten variant needs a fresh held-out or a fresh preregistration, not a re-run.
`benchmarks/skill-impact.tsv` is absent on master, so the row is this section.
