# Skill routing eval

Question: does each prod-* `description` make the right skill fire for the right request, and not for a
neighbour's? Today `skills-static` only checks frontmatter shape.

| file | role |
|---|---|
| `items.jsonl` | labelled requests: `id`, `request`, `expected` (a skill or `none`), `alternates`, `split` (`dev`/`heldout`), `lang` (`en`/`es`), `confuses` (the sibling whose territory the request resembles) |
| `score.py` | hermetic lexical scorer (BM25 over descriptions, "not for" clauses as negative evidence). A PROXY: no model is called |
| `check.py` + `baseline.json` | regression gate; part of `make eval` and the CI `eval` job (`extras` leg) |
| `compare.py` | paired comparison of two description sets (two git refs, or a ref against the working tree) on the same items; used by `check.py --write-baseline` |
| `live.py` + `live-selftest.sh` | LIVE trigger eval: asks `claude -p` (haiku) which skill each request would invoke, cache by content, `--max-calls`/`--max-usd` caps, held-out sealed behind `--heldout`; first run: `notes/cycles/2026-12-16-live-trigger-eval.md` |
| `selftest.sh` | swallowed-neighbour fixture must fail naming skill and pair; an always-pass mutant must not |

Rules: dev items may be read and tuned against; held-out results print as numbers only. Never add a
held-out item's wording to a description. Add items to both splits (about 70/30) and re-record with
`python3 -I -B benchmarks/routing/check.py --write-baseline` in the same reviewed change as any
description edit that moves the numbers on purpose.

## Comparing two description sets (`compare.py`)

`python3 -I -B benchmarks/routing/compare.py --a <ref> --b <ref|worktree>` scores both sets on the SAME items.
With about 40 held-out items one item moves top-1 by 0.025, so "0.775 became 0.800" can be one lucky item.
What it prints, per split (held-out prints counts only, never item ids or text):

- top-1 of each set and their difference (B minus A);
- a 95% interval for that difference, from 10,000 resamples of the items (fixed seed, so the output never
  changes between runs). Both sets are scored on each resampled item list, which is what makes it paired;
  an interval that excludes 0 means the change is unlikely to be item luck;
- McNemar's exact test on the discordant items (right in one set, wrong in the other). Items both sets get
  right or both get wrong say nothing about which set is better, so they are left out; p is the chance of a
  split at least this lopsided if the two sets were equally good;
- per skill: recall in each set and McNemar p, then Benjamini-Hochberg adjusted p over the skills that have a
  discordant item (testing a dozen skills at once would otherwise flag one by chance). A skill is flagged
  only if the adjusted p is below 0.05.

`check.py --write-baseline` now refuses to record new numbers when the paired held-out interval against the
ref recorded in the previous baseline has its lower end below -0.025 (a significant regression), or when the
old absolute floors fail. The new baseline stores its `ref` (HEAD) and `worktree_dirty`; a baseline without
a ref needs `--prev-ref`.

Limits, read these before trusting a number. The scorer is a lexical proxy, so "significant" means the
proxy's routing changed, not the model's. With 3-4 held-out items per skill no per-skill test can reach
significance (the smallest possible p for 4 discordant items is 0.125): per-skill flags only come from dev,
whose items the descriptions were tuned on, so they show a change happened, not that it generalises. The
interval is wide at n=40 (a gain of one item has an interval touching 0), and the bootstrap treats items as
independent draws although they were written by the same hand.

## Live mode (documented, NOT implemented)

The real question is what the model does, and only a model can answer it: send each `request` to a host
with all eleven skills installed and record which skill it invoked, behind `EVAL_LIVE=1` (paid, refuses
otherwise, like `make eval-live`). The existing harness has no seam for this: `benchmarks/eval/hosts/*.sh`
run ONE task in ONE workdir with one skill and a prompt that names it (`Use the <skill> skill`), which
defeats routing, and `lib/parse_claude.py` returns the answer and usage, not the skill invoked. A live mode
needs (1) an adapter run with every skill installed and an unnamed prompt, (2) a parser for the Skill
tool-use event in the host transcript, (3) the same `items.jsonl` and the same `score` metrics over the
parsed answers. Until then, numbers here are lexical-proxy numbers.
