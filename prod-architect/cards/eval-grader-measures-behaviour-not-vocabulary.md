---
id: eval-grader-measures-behaviour-not-vocabulary
cite: paper:construct-validity-llm-benchmarks
evidence: moderate
thresholds: derived
decision: which checks a grader may use to score an agent answer, so that a pass reflects the intended capability and not the use of a label only the treatment teaches
tools: none
alternatives: none
related: eval-positive-control-paraphrase-pass, eval-preregistered-contrast-decision-rule
---
## When
Preconditions: a graded task compares an arm that has a skill installed against an arm that has none, and some grader checks (an `expect.json` obligation, `must` regex or invariant id) look for a fixed token the skill text introduces.
Scale: the corpus under `benchmarks/eval/corpus/` holds dozens of tasks with such token checks, and the 2026-12-16 finding was a 7 of 9 against 0 of 9 split that these checks produced. [own: counts taken from this repository's own eval record, not an indexed source]
## Choose
- Write down the one capability each task measures, and split the grader's checks into behaviour (the answer does the thing: a retry is bounded, an external effect is guarded) and format (the answer uses a given name for it). [cite: paper:construct-validity-llm-benchmarks]
- Let only behaviour checks decide pass or fail, and report format checks as a separate column that never enters the arm contrast. [cite: paper:construct-validity-llm-benchmarks]
- Review each task for whether a correct answer is possible without the treatment, and whether an incorrect one can pass, before any live number is read. [cite: paper:agentic-benchmark-checklist]
- Give each behaviour check a wording-free form: a pattern set that accepts the synonyms a competent engineer writes, or a check on the effect in the fixture. [cite: paper:prompt-formatting-sensitivity]
- If a model judge scores an answer, hide which arm produced it, vary the order of the candidates and keep the answer length out of the score. [cite: paper:llm-as-a-judge-mt-bench]
## Avoid
- Treating a format token as proof of behaviour: the arm that was taught the token passes and the arm that did the same thing in other words fails. [cite: paper:construct-validity-llm-benchmarks]
- Counting an empty or off-topic answer as a pass because no check rejects it. [cite: paper:agentic-benchmark-checklist]
- Letting a judge model see a skill's own vocabulary list as the rubric, since a judge prefers answers of its own or the rubric's style. [cite: paper:llm-as-a-judge-mt-bench]
## Trade-offs
Behaviour checks cost more to write than a regex on a label and some behaviours can only be seen in a fixture run. A task whose behaviour has no checkable form is recorded as a format-only task and kept out of the arm contrast.

Reversal trigger: When the bare arm fails 3 or more paired tasks on a format-only check while a behaviour check passes the same answers, move that task's check to the format column. [own: 3 tasks is an assumed bound for a pattern, not a measured value]
## Failure modes
- A check tagged behaviour is really a label match. Detect by running the competent paraphrase answer of the sibling card through it and requiring a pass.
- The format column is read as the result anyway. Detect by a report line that prints the arm contrast from the behaviour column only and fails when the two columns are mixed.
## Alternatives
- No module in the tree grades agent answers or tags a check as behaviour or format, and the eval harness under benchmarks/eval holds its own graders.
