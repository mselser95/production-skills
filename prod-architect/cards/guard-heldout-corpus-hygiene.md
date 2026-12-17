---
id: guard-heldout-corpus-hygiene
cite: paper:code-duplication-ml-models-of-code
evidence: moderate
thresholds: derived
decision: how the corpus that grades the guard is built so that it is not the corpus the rules were written against, and not full of near duplicates
tools: none
alternatives: none
related: guard-measure-overrefusal-on-real-commands, guard-false-ask-rate-budget, guard-repeat-ask-habituation, guard-parse-failure-asks-are-false-alarms, guard-differential-test-against-real-shells
---
## When
Preconditions: a rule of `_shared/hooks/destructive-guard.py` is tuned on one corpus and the result is reported on another, and the second corpus is extracted from this repository's own workflows, Makefiles and scripts.
Scale: the tuned corpus of `_shared/hooks/tests/commands.tsv` gave 8% false asks and the extracted corpus 34%, and a corpus mined from one repository repeats the same call many times. [own: figures measured by the held-out run recorded in `notes/cycles/2026-12-16-guard-heldout.md`]
## Choose
- Remove duplicate and near-duplicate commands from the held-out set before reporting a rate, and report the count removed, since duplicates inflate a metric measured on them. [cite: paper:code-duplication-ml-models-of-code]
- Keep tuning data and grading data apart by source, and never tune a rule on a command that is in the graded set. [cite: paper:code-duplication-ml-models-of-code]
- Collect real commands from sources the author did not write, such as agent session logs, and keep this repository's extraction as a second held-out set. [own: the extraction reads only files written by the same maintainers]
- Re-extract on a fixed commit and store the hash of the output with each reported rate. [own: the corpus went from 1,420 to 1,421 when the repository moved]
## Avoid
- Grading a narrowing rule on the commands it was derived from. [cite: paper:code-duplication-ml-models-of-code]
- Reading a recall figure from three destructive commands in the extracted set; the sample is too small to bound the miss rate. [own: rule of three puts the upper 95% bound near 63% for n=3]
## Trade-offs
Deduplicating shrinks the set and widens the interval; a smaller honest corpus is preferred, and the true recall needs a separate generated set.

Reversal trigger: When the rate on session-log commands differs from the rate on the extracted set by more than 10 points, stop using the extracted set as the headline. [own: 10 points is an assumed gap showing the two sources differ in kind]
## Failure modes
- Near duplicates survive because only exact text is compared. Detect by normalising paths and variable names before the comparison.
- Session logs hold secrets. Detect by running the repository's secret scan on the set before it is stored.
- The benign set holds only obvious commands, so over-refusal never shows. Detect by seeding it with harmless commands that contain a destructive-looking word. [cite: paper:over-refusal-benchmark-llm]
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no corpus tool. [tools: monorepo-root]
- A deduplicating held-out generator for the guard: none in tree.
