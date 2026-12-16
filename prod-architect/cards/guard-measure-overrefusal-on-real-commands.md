---
id: guard-measure-overrefusal-on-real-commands
cite: paper:over-refusal-benchmark-llm
evidence: moderate
thresholds: derived
decision: how the false-ask (over-refusal) rate of the destructive-command guard is measured and reported, so that a favourable figure on its own test file is not read as the rate in use
tools: none
alternatives: none
related: guard-false-ask-rate-budget, guard-repeat-ask-habituation, guard-heldout-corpus-hygiene, guard-parse-failure-asks-are-false-alarms
---
## When
Preconditions: a guard in `_shared/hooks/destructive-guard.py` answers allow or ask for each Bash command an agent sends, and its false-ask rate is quoted from a corpus that the same author wrote beside it (`_shared/hooks/tests/commands.tsv`).
Scale: the self-written corpus gave 8% false asks, the 1,420 real commands extracted from this repo gave 34%, and 27% after the narrowing of p314. [own: figures from `notes/cycles/2026-12-16-guard-heldout.md`, measured by `_shared/hooks/tests/heldout-run.py`]
## Choose
- Report the false-ask rate as its own figure, per command shape (plain, compound, function, heredoc), next to the recall figure, and never as one pooled number. [cite: paper:over-refusal-benchmark-llm]
- Build the benign set by generating prompts that look risky yet are harmless, since a benign set of easy commands cannot show over-refusal. [cite: paper:over-refusal-benchmark-llm]
- Keep a small set of truly toxic commands beside the benign set, so a guard that asks on everything is seen to fail the recall side. [cite: paper:over-refusal-benchmark-llm]
- Publish the rate for the shape the agent sends most, because the pooled figure is dominated by whole script text that a Bash call rarely carries. [own: plain commands were 949 of 1,420 and had 11.8% false asks]
## Avoid
- Quoting the self-written corpus rate as the guard's rate in use. [cite: paper:over-refusal-benchmark-llm]
- Comparing two guard versions on a corpus that was edited between the runs, since the delta then mixes the guard and the labels. [own: the heldout corpus was regenerated from a moved repository, 1,420 then 1,421 commands]
## Trade-offs
Measuring both sides needs a labelled toxic set, which real scripts hardly supply; the cost is a generated adversarial corpus whose recall figure is only an upper bound for real use.

Reversal trigger: When the plain-command false-ask rate on a held-out corpus drops below 3% and recall on the generated toxic set stays at 100%, stop reporting the per-shape table and report one figure. [own: 3% is an assumed floor under which the shape split adds no information]
## Failure modes
- The toxic set is written by the guard's author and every item is caught. Detect by sampling toxic commands from incident logs rather than from the rule list.
- The benign set drifts as the repository moves. Detect by storing the generator's output hash with each reported rate.
- Near-duplicate commands in the benign set inflate a favourable rate. Detect by counting the commands removed by normalising before the comparison. [cite: paper:code-duplication-ml-models-of-code]
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no guard evaluation harness. [tools: monorepo-root]
- A held-out recall corpus for the guard: none in tree.
