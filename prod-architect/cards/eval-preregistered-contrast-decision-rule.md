---
id: eval-preregistered-contrast-decision-rule
cite: paper:preregistration-revolution
evidence: moderate
thresholds: derived
decision: how an eval's decision rule is fixed before the data, and which contrast it tests, so that the rule answers the stated hypothesis
tools: none
alternatives: none
related: eval-grader-measures-behaviour-not-vocabulary, eval-positive-control-paraphrase-pass, eval-forking-paths-in-grader-and-threshold-choices
---
## When
Preconditions: an eval run is meant to answer a named hypothesis (for example that pressure changes how an arm behaves), and the analysis script can print more than one contrast between arms.
Scale: on 2026-12-16 two decisions were taken from rules built for another hypothesis: a pressure rule that measured skill against bare, and an aggregated ADOPT over rules written for other questions. [own: counts from this repository's own eval record, not an indexed source]
## Choose
- Write the hypothesis, the contrast that tests it, the pass rule and the sample size in a dated file before the first live call. [cite: paper:preregistration-revolution]
- Make the contrast follow the hypothesis: a claim that pressure changes behaviour needs the pressure by arm interaction, not the skill against bare difference. [cite: paper:preregistration-revolution]
- Label every other contrast as exploratory, since a result found after the data are seen generates a hypothesis and does not test one. [cite: paper:preregistration-revolution]
- Refuse a decision whose rule file names a different hypothesis than the question being asked. [cite: paper:false-positive-psychology]
- State, for each claimed lift, which checks are behaviour and which are format, and which tasks have a positive control. [cite: paper:agentic-benchmark-checklist]
## Avoid
- An aggregated verdict over rules that were each written for a different question. [cite: paper:preregistration-revolution]
- Changing the contrast, the exclusion list or the stopping point after the first live cell is read. [cite: paper:false-positive-psychology]
## Trade-offs
A fixed rule can miss a real effect the author did not foresee; the answer is a second, labelled exploratory pass, not a quiet change.

Reversal trigger: When 2 decisions in a quarter are reversed because the rule tested another contrast, make a rule-to-hypothesis check a gate on the promotion script. [own: 2 reversals is an assumed bound]
## Failure modes
- The rule file is written after the run. Detect by comparing its commit time with the first result file and failing when it is later.
- The hypothesis names an interaction but the script prints only a main effect. Detect by a check that the printed contrast name equals the one in the rule.
## Alternatives
- No module in the tree checks a decision rule against its stated hypothesis, and the eval promotion script holds the only rule today.
