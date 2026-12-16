---
id: eval-forking-paths-in-grader-and-threshold-choices
cite: paper:false-positive-psychology
evidence: moderate
thresholds: derived
decision: how many analysis and grader choices may be left open after the data are seen, and how each one is disclosed
tools: none
alternatives: none
related: eval-preregistered-contrast-decision-rule
---
## When
Preconditions: a grader or report can be widened, a task excluded, a threshold moved or a metric added after a live run, and each such change was made by a person who had already seen the arms' results.
Scale: graders were widened after live failures more than once in 2026-12, and one widening accepted almost any answer. [own: counts from this repository's own eval record, not an indexed source]
## Choose
- Decide the number of runs, the exclusion rules and the grader before the run and state them; stop the run on the stated rule only. [cite: paper:false-positive-psychology]
- Report every grader version, every contrast and every metric tried, and name the one the rule chose. [cite: paper:false-positive-psychology]
- Keep a sealed set of tasks whose grader is not changed after a live run, so a lift can be read there without a forking path. [cite: paper:preregistration-revolution]
- Hold out items and run a contamination test on the grader's inputs before a headline number is quoted. [cite: paper:time-travel-llm-data-contamination]
- Treat a grader edit after a live failure as a new grader and re-run both controls and the arm contrast. [cite: paper:construct-validity-llm-benchmarks]
## Avoid
- Reading a lift from the one grader version that gave a lift. [cite: paper:false-positive-psychology]
- Dropping tasks for being noisy after the arms are known. [cite: paper:preregistration-revolution]
## Trade-offs
Disclosure costs a longer report. Each extra grader version multiplies the comparisons, so the false-positive rate rises with every untold choice.

Reversal trigger: When the grader changes more than 2 times for one task after its first live run, retire the task from the headline set. [own: 2 edits is an assumed bound]
## Failure modes
- A grader edit is hidden in a later commit. Detect by the grader digest recorded in each result row differing from the digest in the rule file.
- A headline cites one of many variants. Detect by counting variants in the results folder against the report's count.
## Alternatives
- No module in the tree counts grader versions or variants per task, so the count would be read from the results folder by hand.
