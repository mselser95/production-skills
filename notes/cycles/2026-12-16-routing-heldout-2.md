# Routing held-out batch 2 (2026-12-16)

Why. The live trigger A/B of 2026-12-16 (`2026-12-16-live-trigger-eval.md`) decided an adoption on held-out top-1
1.000 against 0.975: one item of 40. With 3-4 held-out items per skill that set is also spent for that edit pair.
This batch is a fresh, sealed one so the next description A/B has evidence that is not one item.

What. `benchmarks/routing/heldout-2.jsonl`: 136 items, every one `split: heldout`. 10 per skill for each of the 11
`prod-*` skills (110) and 26 `none`. `review-local` and `security-audit` are not skills of this corpus (no
`prod-*/SKILL.md`), so what they would own is written as `none` items (local or staged review, security audit,
live debugging) and the `prod-review` boundary ("not for local or staged changes") is tested from the `prod-review`
side. Collision pairs written near-miss on purpose: prod-architect / prod-spec / prod-db-expert, prod-ops /
prod-incident, prod-review / local review, prod-new / prod-bootstrap, prod-curate / prod-test-synth, prod-implement /
prod-spec. About 30 percent Spanish, several en/es mixes in intent, and indirect requests that never use the
trigger phrase.

Provenance (`heldout-2.provenance.json`). Author: Claude (Sonnet 5.5), dispatch p311. Date 2026-12-16. Written
from the descriptions' "Use when" and "Not for" clauses, never from a failing live output. No live model saw the
items, and the lexical scorer did not either: `score.py`, `check.py` and `compare.py` read only `items.jsonl`, so
`make eval` never touches this file.

Seal. Every item is `split: heldout`, so `live.py --items benchmarks/routing/heldout-2.jsonl --split heldout`
is refused (exit 2, no call, no cache dir) without `--heldout`; the routing selftest proves it, and proves that
removing the refusal turns that case RED. `benchmarks/routing/heldout-lint.py` (in `make eval-extras` and the
selftest) refuses: a skill under 10 items, fewer than 20 `none`, a split that is not heldout, a request copied from
`items.jsonl` or repeated, a live TSV / baseline / cycle note that prints a batch id or request while the batch is
unspent, `no_live_model_saw` not true, and an A/B consumed twice. Results print as numbers only. A live run of the
batch needs `--max-calls 140` (the default 120 refuses it).

Power. Paired items, McNemar exact two-sided at 95%, 136 items. The smallest detectable top-1 difference depends on
how many items the two description sets disagree on (discordant): 6 discordant, all one way: 0.044 (6 items);
10 discordant: 0.059 (9 vs 1); 20 discordant: 0.074 (15 vs 5); 30 discordant: 0.088 (21 vs 9). So a 0.04 to 0.09
top-1 difference is detectable, against 0.025 per single item before, where one item could not be told from luck.
Fewer than 6 discordant items can never be significant. On the 110 skill items alone the floor is 0.055 to 0.11.
Per skill (n=10) only 6 of 6 discordant, a 0.6 difference, reaches significance: per-skill claims stay descriptive,
never a decision. The bootstrap treats items as independent although one hand wrote them, so read the floor as
optimistic.

Rule: each description A/B consumes the batch ONCE. After a run drives an edit, add a row to `consumed` in the
provenance file (`ab`, `date`, `commit`); the lint then stops asserting the batch unseen, and a second row for the
same A/B is refused. A batch with a `consumed` row is dev-grade for that edit pair and for any later one derived
from it: write batch 3 (new file, same lint) before the next A/B. Never add a batch item's wording to a description.
