# Eval validity for a small agent-skill benchmark (2026-12-11)

Question: our heldout tasks each ship a hand-written "plausible generic answer" the grader refuses, yet live only 1 of 6
separated skill from bare (`benchmarks/eval/results/2026-12-11-heldout2-incident-curate.md`); graders were widened after
live failures (one widening accepted almost anything, fixed in 697cbcd0); per-skill comparisons have < 5 paired tasks, N=1-3.

## Sources (all accessed 2026-12-11)

1. Zhu et al., "Establishing Best Practices for Building Rigorous Agentic Benchmarks" (the Agentic Benchmark Checklist, ABC),
   https://arxiv.org/abs/2507.02825. Audits existing agent benchmarks and finds task-setup and reward-design flaws that move
   measured performance by large relative amounts (thin test suites in SWE-bench Verified, empty answers scored as success in
   TAU-bench). Offers a checklist covering task validity (does success require the capability?) and outcome validity (does the
   grader reject what it should?). Applies: our grader-widening episode is exactly an outcome-validity defect found late; the
   checklist's point is that validity must be shown per task BEFORE the numbers are read.
2. OpenAI, "Introducing SWE-bench Verified", https://openai.com/index/introducing-swe-bench-verified/. 93 developers screened
   every sample for under-specified issues and unfair tests; 500 survivors. Applies: validity was established by an
   independent look at each task, not by the author's own check. Our analogue of an independent look that is cheap and
   mechanical is an observed bare-arm result, which does not depend on the task author's imagination.
3. Zhang et al., "SWE-Bench+", https://arxiv.org/abs/2410.06992. Manual screening of solved instances found a large share
   "solved" because the answer leaked into the issue or comments, and weak tests. Applies: a task solvable without the
   treatment is a leakage/weak-test case; our bare-arm-passes tasks are the same pathology in a different place.
4. Miller, "Adding Error Bars to Evals", https://arxiv.org/abs/2411.00640. Treat questions as draws from a population;
   report standard errors; paired comparisons (same task, two arms) cut variance because task difficulty cancels; plan sample
   size from the expected effect. Applies: with < 5 paired tasks and N=1-3 a per-skill difference is noise; tasks that every
   arm passes contribute no paired information, so removing them before promotion raises power per paid cell.
5. Zheng et al., "Judging LLM-as-a-Judge", https://arxiv.org/abs/2306.05685. Judges show position, verbosity and self-enhancement
   bias; agreement with humans is measured, not assumed. Applies mildly: our graders are programmatic, which avoids these
   biases but has the opposite failure (over-narrow or over-wide patterns), so the agreement check that matters is grader
   verdict vs an independent validator, which we only have ad hoc.

## What applies here

The hand-written generic answer is one author's guess at what a model would write; the bare arm is the observation. The sources
agree validity needs evidence independent of the task author. We cannot afford large samples (source 4), so the evidence
should be spent where it prunes most: tasks that cannot discriminate.

## Falsifiable hypothesis

H: on a DEV-split live probe of the bare arm (N=3, one host), tasks whose bare arm passes >= 2/3 will NOT separate skill from
bare on heldout (paired difference <= 0 over N>=3), while tasks with bare < 2/3 separate more often than the 1-in-6 base rate
of today's hand-written check. Falsified if a bare >= 2/3 task separates on heldout, or bare < 2/3 tasks separate no more
often than 1/6. Not proven: no live data was collected for this note; the 48 existing heldout tasks are grandfathered.

## PoC

`benchmarks/eval/promotion-check.sh`, called from `lint.sh` on the default corpus: a heldout task needs `promotion`
(`"legacy"` or a probe record) and a bare rate < 2/3. Selftest `scripts/tests/eval-promotion-selftest.sh`.
