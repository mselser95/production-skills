---
id: eval-positive-control-paraphrase-pass
cite: paper:prompt-formatting-sensitivity
evidence: moderate
thresholds: derived
decision: what a task must show before its arm contrast is read, so that a bare answer which is competent but worded differently is known to pass
tools: none
alternatives: none
related: eval-grader-measures-behaviour-not-vocabulary, eval-preregistered-contrast-decision-rule
---
## When
Preconditions: a task has a hidden grader and a reference answer written in the skill's own words, and no recorded answer in other words that the grader accepts.
Scale: the 2026-12-16 case had 9 tasks where the skill arm passed 7 and the bare arm 0; each task had one reference and no differently worded positive control. [own: counts from this repository's own eval record, not an indexed source]
## Choose
- Ship each task with a positive control: a competent answer in plain engineering words, written without opening the skill, which the grader must pass. [cite: paper:prompt-formatting-sensitivity]
- Ship the matching negative control, the careless answer, which the grader must fail, and require both in the same hermetic check. [cite: paper:agentic-benchmark-checklist]
- Run the task on several prompt wordings and report the spread; one wording measures the wording as much as the arm. [cite: paper:prompt-formatting-sensitivity]
- Check that the grader's patterns do not come from text a model may have seen, such as the skill's published files, by asking a model to complete the pattern list from its first part. [cite: paper:time-travel-llm-data-contamination]
- Write the positive control before the grader is tuned, and keep it fixed after a live failure; a failure is a finding, and a widened grader is a new grader. [cite: paper:construct-validity-llm-benchmarks]
- Score a judge model's verdict against a second judge or a human on a sample of the controls to see how far it follows the format. [cite: paper:llm-as-a-judge-mt-bench]
## Avoid
- A task whose only recorded passing answer uses the skill's vocabulary; its pass proves the label was read. [cite: paper:prompt-formatting-sensitivity]
- Fixing a failing control by editing the control until it matches the grader. [own: the control is the independent evidence and loses it when fitted]
## Trade-offs
Writing a control per task costs author time and needs an author who has not read the skill. The control also binds the grader, so a grader change must re-run it.

Reversal trigger: When 3 consecutive controls written by an independent author fail the grader, treat the grader as invalid and stop reading the arm contrast for that task. [own: 3 in a row is an assumed bound]
## Failure modes
- The control was written after seeing the grader, so it copies its patterns. Detect by comparing control text with the pattern list and flagging an overlap above a stated share.
- The pattern list is memorised from public skill text. Detect by the completion probe above returning the next pattern.
## Alternatives
- No module in the tree stores or runs a competent paraphrase answer per task, so the controls would live beside each task fixture.
