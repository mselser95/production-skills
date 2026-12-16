# Construct validity of the eval graders (2026-12-16)

Front: SE papers. Trigger: the repo's graders require labels such as `existing-test`, `tcb` and `retry_policy` that only the
skill teaches, so "skill 7/9 against bare 0/9, p=0.016" measured whether an answer used the skill's vocabulary, not whether it
behaved well (construct-validity failure). Two more decision rules measured the wrong contrast: a pressure rule that compared
skill with bare, and an aggregated ADOPT built from rules written for other hypotheses. Marks: **read** = abstract fetched today
from arXiv's API or Crossref; Bean et al. also had its section headings and checklist opened today (arXiv HTML). Nothing else was
read in full, so every claim below is the abstract's.

## Sources (ids in `prod-architect/cards/index.tsv`; each link fetched 2026-12-16)

1. Bean et al., "Measuring what Matters: Construct Validity in Large Language Model Benchmarks", NeurIPS 2025 Datasets and
   Benchmarks Track, https://arxiv.org/abs/2511.04703 (`paper:construct-validity-llm-benchmarks`). 29 reviewers read 445 benchmarks
   and found patterns in the phenomena, tasks and metrics that weaken the claims; eight recommendations, among them "measure the
   phenomenon and only the phenomenon" and "justify construct validity".
2. Zhu et al., "Establishing Best Practices for Building Rigorous Agentic Benchmarks", arXiv 2507.02825
   (`paper:agentic-benchmark-checklist`). Task-setup and reward-design flaws (thin tests, empty answers counted as success) move
   measured performance by up to 100% relative; a checklist cut CVE-Bench's overestimate by 33%.
3. Zheng et al., "Judging LLM-as-a-Judge with MT-Bench and Chatbot Arena", NeurIPS 2023 D&B, https://arxiv.org/abs/2306.05685
   (`paper:llm-as-a-judge-mt-bench`). Judges show position, verbosity and self-enhancement bias; agreement with humans above 80% for
   a strong judge.
4. Sclar et al., "Quantifying Language Models' Sensitivity to Spurious Features in Prompt Design", ICLR 2024,
   https://arxiv.org/abs/2310.11324 (`paper:prompt-formatting-sensitivity`). Meaning-preserving formatting changes moved accuracy by
   up to 76 points (LLaMA-2-13B); sensitivity persists with size and instruction tuning.
5. Nosek et al., "The preregistration revolution", PNAS 2018, https://doi.org/10.1073/pnas.1708274114
   (`paper:preregistration-revolution`). Fixing the question and analysis plan before the outcome separates prediction from
   postdiction; hindsight bias makes the mistake easy.
6. Simmons, Nelson, Simonsohn, "False-Positive Psychology", Psychological Science 2011, https://doi.org/10.1177/0956797611417632
   (`paper:false-positive-psychology`). Flexibility in data collection, analysis and reporting raises actual false-positive rates far
   above the nominal one; disclosure requirements are the fix. This is the forking-paths mechanism, peer reviewed.
7. Golchin, Surdeanu, "Time Travel in LLMs: Tracing Data Contamination", ICLR 2024, https://arxiv.org/abs/2308.08493
   (`paper:time-travel-llm-data-contamination`). A completion probe from the first part of an instance flags test data a model has seen.

## Where each lands in `benchmarks/eval/`

| Source | Implication for us | Files |
|---|---|---|
| Bean | Split every check into behaviour and format; only behaviour decides pass/fail; each task states the one capability it measures | `corpus/*/*/expect.json` (`obligations`, `must`), `report.py` |
| Zhu | Task validity and outcome validity are shown per task before numbers are read; no empty answer passes | `corpus/*/*/task.json`, `promotion-check.sh` (bare-arm DEV probe is its cheap half) |
| Zheng | A model judge must be blind to the arm and to the skill's vocabulary; do not let a rubric echo the treatment | any judge step in `run.sh` / `hosts/` |
| Sclar | Prompt wording changes scores; require a competent bare answer worded differently to pass (positive control) | `lib/variant.py` (the prompt pool), `corpus/*/*/reference/` |
| Nosek | The rule file names hypothesis, contrast, n and cut-offs before the first live call | `README.md` verdict section, `report.py` `verdict`, `power.py` |
| Simmons | Grader edits after a live run are forking paths: log every version and contrast | `corpus/*/*/expect.json` history, `results/` |
| Golchin | Probe that the pattern lists are not recoverable from published skill text; keep the sealed heldout set | `heldout-seen-check.sh`, `heldout-seen.tsv` |

## The three most actionable rules

1. **Behaviour decides, vocabulary is reported.** Every grader check carries a tag, `behaviour` or `format`. Only behaviour checks
   enter pass/fail and the arm contrast; format checks print as their own column. A `must` regex naming a skill-taught label
   (`retry_policy`, `existing-test`, `tcb`) is `format` unless the same check also accepts the plain-words form. (Bean 3.2, Sclar, Zhu.)
2. **No contrast without a positive control.** A task enters the arm contrast only with a recorded competent answer in plain
   engineering words, written without the skill, which its grader passes, and a careless answer it fails, both in one hermetic
   check. A grader edit after a live failure is a new grader: the controls re-run and the cell restarts. (Sclar, Zhu, Zheng.)
3. **Preregister the contrast, and refuse a rule built for another hypothesis.** Before the first live call a dated rule file
   names the hypothesis, the contrast that tests it (a claim about pressure needs the pressure x arm interaction, not skill
   minus bare), n, the exclusion list and the grader digest. The decision script prints its contrast name and refuses when it
   differs from the rule's; any other contrast is labelled exploratory; an ADOPT is never aggregated across rules written for
   different questions. (Nosek, Simmons.)

Not done here: no grader was edited (a separate task owns the tagging), and no check was written for rule 3; the cards
`eval-grader-measures-behaviour-not-vocabulary`, `eval-positive-control-paraphrase-pass`,
`eval-preregistered-contrast-decision-rule` and `eval-forking-paths-in-grader-and-threshold-choices` carry the rules.
