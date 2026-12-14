# Held-out contamination and the seen ledger (2026-12-12)

Question: on 2026-12-12 a heldout prod-new task (`ledger-invariants-ratified`) had a failing cell diagnosed and the diagnosis became a
SKILL.md rule (71b24f0a). From then on that task is no longer clean evidence that the rule generalises, and nothing in the repo said so.
What does the leakage literature say, and what is the smallest mechanism that stops us citing a seen task?

## Sources (titles and identifiers checked 2026-12-12 against Crossref / arXiv; the findings are summarised in my own words)

1. Dwork, Feldman, Hardt, Pitassi, Reingold, Roth, "The reusable holdout: Preserving validity in adaptive data analysis", Science 349(6248),
   2015. https://doi.org/10.1126/science.aaa9375. Every time an analyst looks at holdout results and then changes the model, the holdout
   leaks a little; after enough rounds the holdout number is no longer an unbiased estimate. The paper bounds the leak and adds noise to answers.
   Lesson here: a held-out result that drives an edit is a round of adaptivity, and the number must be counted as spent.
2. Blum, Hardt, "The Ladder: A Reliable Leaderboard for Machine Learning Competitions", ICML 2015. https://arxiv.org/abs/1502.04585.
   Leaderboard overfitting comes from reporting every small gain on a reused test set; only reporting a gain when it clears a margin keeps the
   score honest. Lesson: do not read a held-out delta as evidence after the task has shaped the rule.
3. Feldman, Frostig, Hardt, "The advantages of multiple classes for reducing overfitting from test set reuse", ICML 2019.
   https://arxiv.org/abs/1905.10360. Test-set reuse on Kaggle-style competitions overfit less than feared, but the safe margin depends on how
   many times the set was consulted. Lesson: we need the count and the date of each consultation, i.e. a ledger.
4. Recht, Roelofs, Schmidt, Shankar, "Do ImageNet Classifiers Generalize to ImageNet?", ICML 2019. https://arxiv.org/abs/1902.10811.
   A fresh test set rebuilt by the original recipe gave lower accuracy for every model, so years of reuse of the old one had biased the
   ranking. Lesson: the cure is a task that was never consulted, which is exactly what "unseen" counts.
5. Xu, Guan, Greene, Kechadi, "Benchmark Data Contamination of Large Language Models: A Survey", 2024. https://arxiv.org/abs/2406.04244.
   Surveys how benchmark items reach training data and the mitigations: dynamic or refreshed benchmarks, private test sets, detection, and
   disclosure. Lesson: disclosure (what was seen, when) is the cheap mitigation that works for an in-house corpus.
6. Golchin, Surdeanu, "Time Travel in LLMs: Tracing Data Contamination in Large Language Models", 2023. https://arxiv.org/abs/2308.08493.
   and Oren, Meister, Chatterji, Ladhak, Hashimoto, "Proving Test Set Contamination in Black Box Language Models", 2023.
   https://arxiv.org/abs/2310.17623. Detection from outside the model: prompt the model to reproduce benchmark items, or test whether it prefers the
   benchmark's item order. Lesson: model-side contamination is a separate hazard (the agent may have seen our corpus); the ledger covers only OUR
   adaptive reuse, which is the part we control.
7. Jimenez et al., "SWE-bench: Can Language Models Resolve Real-World GitHub Issues?", ICLR 2024. https://arxiv.org/abs/2310.06770, and
   Aleithan et al., "SWE-Bench+: Enhanced Coding Benchmark for LLMs", 2024. https://arxiv.org/abs/2410.06992. The follow-up audited SWE-bench
   resolved instances and found some had the fix in the issue text or comments (solution leakage) and some passed with weak tests. Lesson:
   an item can leak through its own text; our prompt-names-the-skill lint is the same class, and a seen task is the adaptive version.

## What this means for the repo

- Seeing is not training data leakage, it is adaptive reuse (sources 1-4): the damage grows with the number of consultations and is invisible in the score.
- The remedy that needs no statistics is bookkeeping: record which heldout tasks drove which edit (`benchmarks/eval/heldout-seen.tsv`: task, date,
  commit that used it, what was learned) and refuse to cite a seen task as evidence for a skill tree that already contains the lesson.
- "Before" is decided by git ancestry when both commits resolve (the seen commit is the tree or an ancestor of it), else by date with the same day
  counted as before: the conservative reading, because a same-day order cannot be recovered from a date.
- Not done (not proven): no noise/threshold mechanism as in source 1 (our cells are too few for it to help), no model-side contamination probe
  (source 6), and the ledger is honest only if a row is added when a cell drives an edit; nothing detects a forgotten row. A promotion record
  of a task that HAS a ledger row must state its `skill_tree` (2026-12-13: otherwise a silent record never bites); the grandfathered "legacy" string and a task with no row are exempt.

Implementation: `benchmarks/eval/heldout-seen-check.sh` (called by `lint.sh` on the default corpus; prints unseen heldout per skill),
selftest `scripts/tests/eval-heldout-seen-selftest.sh`.
