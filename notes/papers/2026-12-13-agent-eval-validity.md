# Agent-eval validity: variance, prompt sensitivity, graders, reporting (2026-12-13)

Trigger: the prod-new promotion rested on N=1-3 Codex cells; `benchmarks/eval/power.py` showed N=1 / N=3 false-promote
17-25 % per task. Sources are cited from memory with arXiv ids; nothing was fetched (offline, disk-light), so open each
link before quoting a number from it. Summaries are in my own words and carry no figures except where marked.

## Findings and where they land in `benchmarks/eval/`

| # | Finding | Paper | This repo |
|---|---------|-------|-----------|
| 1 | One agent run is a draw, not a score: repeated trials of the same agent on the same task disagree, and reliability (all-k pass, "pass^k") falls well below single-run pass rate. | Yao et al., tau-bench, [2406.12045](https://arxiv.org/abs/2406.12045); Madaan et al., Quantifying Variance in Evaluation Benchmarks, [2406.10229](https://arxiv.org/abs/2406.10229) | `power.py` already estimates the within-cell variance s2 and the false-promotion closed form. GAP (closed here): the cell summary showed k/n and p with no uncertainty. |
| 2 | Report uncertainty, and use paired differences between systems on the same questions. | Miller, Adding Error Bars to Evals, [2411.00640](https://arxiv.org/abs/2411.00640) | `power.py` sizes a paired McNemar test; cells are per (task, arm, skill_sha) so reps are exchangeable. Per-cell interval added now (below). |
| 3 | At small N the CLT interval is wrong (can leave [0,1], collapses at p=0 or 1); use exact or Bayesian intervals. | Bowyer, Aitchison, Ivanova, Don't use the CLT in LLM evals with fewer than a few hundred datapoints, [2503.01747](https://arxiv.org/abs/2503.01747) | Repo uses exact tests only (no normal approximation); the new interval is Clopper-Pearson exact for the same reason. Wilson would also be acceptable. |
| 4 | Prompt wording and format alone move scores a lot; a single prompt measures the prompt as much as the model. Evaluate over several phrasings. | Sclar et al., [2310.11324](https://arxiv.org/abs/2310.11324); Mizrahi et al., State of What Art?, [2401.00595](https://arxiv.org/abs/2401.00595) | Corpus tasks have one fixed prompt per task; the arm contrast (skill vs bare) is paired on the SAME prompt, which cancels the shared sensitivity but does not show it generalises. NOT covered: no prompt-paraphrase axis. |
| 5 | LLM judges carry position, verbosity and self-preference bias and agree with humans only up to a point. | Zheng et al., Judging LLM-as-a-Judge, [2306.05685](https://arxiv.org/abs/2306.05685) | Graders are executable (exit code on a produced artefact), so this class of bias is absent by construction. Residual risk is finding 6. |
| 6 | Executable graders are not automatically valid: weak or leaky tests accept wrong patches and reject right ones; benchmark task/grader flaws inflate or deflate scores. | Aleithan et al., SWE-Bench+, [2410.06992](https://arxiv.org/abs/2410.06992); Zhu et al., Establishing Best Practices for Building Rigorous Agentic Benchmarks (ABC), [2507.02825](https://arxiv.org/abs/2507.02825) | `benchmarks/eval/sabotage/` (known-bad submissions must fail) is the repo's answer; keep every grader paired with a sabotage case. |
| 7 | Cost and holdouts belong in agent reporting: accuracy-only leaderboards reward expensive, overfit agents; hold-out tasks guard against shortcuts. | Kapoor et al., AI Agents That Matter, [2407.01502](https://arxiv.org/abs/2407.01502) | `report_cost.py` (cost per arm), `corpus` dev/held-out split, `heldout-seen.tsv` ledger (see 2026-12-12 contamination note). |
| 8 | Contamination must be measured per benchmark, not assumed away. | Sainz et al., [2310.18018](https://arxiv.org/abs/2310.18018) | `heldout-seen-check.sh` + ledger; a seen held-out task stops being held-out. |
| 9 | Reproducibility reporting: model/host version, seeds or N, the harness commit, and what was held fixed. | ABC checklist above; Kapoor et al. | Rows carry host, skill_sha, split, rep. GAP: harness commit is not in the row. |

## Improvement made (smallest one the literature supports)

Finding 2/3: `power.py` now computes, for every cell, an exact Clopper-Pearson 95 % interval (`ci95`, in JSON and in the
rendered summary beside n, k and p). A single-rep cell now prints `n=1 k=1 p=1.00 ci95=[0.03,1.00]`, which says in the
output itself what the 2026-12-12 promotion rested on. Selftest `scripts/tests/eval-interval-selftest.sh`: textbook
values (5/10 -> 0.187-0.813), the k=0 and k=n edges, containment of p_hat, N and interval printed on every cell; two
mutations (summary drops the interval; interval collapses to p_hat) are RED.

## Not done / open

- Per-ARM pooled interval and a refusal to print a pass rate without N in `report.py` / `report_cost.py` (same helper can serve).
- Prompt-paraphrase axis (finding 4) and harness commit in rows (finding 9).
- Not validated: the arXiv ids and the characterisations above come from memory; none was opened this session.
