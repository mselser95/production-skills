# Skill routing eval

Question: does each prod-* `description` make the right skill fire for the right request, and not for a
neighbour's? Today `skills-static` only checks frontmatter shape.

| file | role |
|---|---|
| `items.jsonl` | labelled requests: `id`, `request`, `expected` (a skill or `none`), `alternates`, `split` (`dev`/`heldout`), `lang` (`en`/`es`), `confuses` (the sibling whose territory the request resembles) |
| `score.py` | hermetic lexical scorer (BM25 over descriptions, "not for" clauses as negative evidence). A PROXY: no model is called |
| `check.py` + `baseline.json` | regression gate; part of `make eval` and the CI `eval` job (`extras` leg) |
| `selftest.sh` | swallowed-neighbour fixture must fail naming skill and pair; an always-pass mutant must not |

Rules: dev items may be read and tuned against; held-out results print as numbers only. Never add a
held-out item's wording to a description. Add items to both splits (about 70/30) and re-record with
`python3 -I -B benchmarks/routing/check.py --write-baseline` in the same reviewed change as any
description edit that moves the numbers on purpose.

## Live mode (documented, NOT implemented)

The real question is what the model does, and only a model can answer it: send each `request` to a host
with all eleven skills installed and record which skill it invoked, behind `EVAL_LIVE=1` (paid, refuses
otherwise, like `make eval-live`). The existing harness has no seam for this: `benchmarks/eval/hosts/*.sh`
run ONE task in ONE workdir with one skill and a prompt that names it (`Use the <skill> skill`), which
defeats routing, and `lib/parse_claude.py` returns the answer and usage, not the skill invoked. A live mode
needs (1) an adapter run with every skill installed and an unnamed prompt, (2) a parser for the Skill
tool-use event in the host transcript, (3) the same `items.jsonl` and the same `score` metrics over the
parsed answers. Until then, numbers here are lexical-proxy numbers.
