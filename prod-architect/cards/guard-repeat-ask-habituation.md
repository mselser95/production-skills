---
id: guard-repeat-ask-habituation
cite: paper:polymorphic-warnings-habituation-fmri
evidence: moderate
thresholds: derived
decision: how repeated asks of the guard are shaped so that the second and later asks of one kind are still read
tools: none
alternatives: none
related: guard-false-ask-rate-budget, guard-measure-overrefusal-on-real-commands, guard-parse-failure-asks-are-false-alarms, guard-heldout-corpus-hygiene
---
## When
Preconditions: the same ask text from `_shared/hooks/destructive-guard.py` (for example `too complex: unknown operator`) is shown many times in one session, and the user's answer is a single keypress.
Scale: one pass over 1,420 real commands gave 385 asks, 27% of the corpus, and 115 of them carried one reason, the `((` construct. [own: counts measured by the held-out run recorded in `notes/cycles/2026-12-16-guard-heldout.md`]
## Choose
- Plan on attention to an ask falling after the second sighting of the same text, and treat the second ask of one reason in a session as the last that is read. [cite: paper:polymorphic-warnings-habituation-fmri]
- Make an ask carry the command's own destructive word and target (the path or the branch) in its first line, so that the text differs when the danger differs. [cite: paper:polymorphic-warnings-habituation-fmri]
- Prefer to remove a repeated false ask by a rule fix over varying its look, since the cause of habituation is the repeat itself. [own: a varied false ask is still false and still costs the user time]
- Log the count of asks per reason per session and report the reason that repeats most. [own: the repeat count is the only input that shows habituation risk]
## Avoid
- A fixed generic text such as `could not be parsed` shown for several unrelated causes. [cite: paper:polymorphic-warnings-habituation-fmri]
- A session-wide allow after one approval of a kind, since it silences the true ask that follows. [own: the destructive command often follows a harmless one of the same shape]
## Trade-offs
A message that varies with the command is harder to test than a fixed one and costs more code; it keeps the true asks distinguishable from the false ones.

Reversal trigger: When one reason string accounts for more than 25% of asks in a session, fix or split that reason before adding any new rule. [own: 25% is an assumed share above which one text dominates and is no longer read]
## Failure modes
- The varied text hides the stable reason code used in triage. Detect by keeping a reason code in the log that does not change with the text.
- The first line is long and the target is cut off in the UI. Detect by a test that the target appears within the first 80 characters.
- One ask design is judged by its average continue rate and a worse kind is hidden. Detect by the continue rate per reason code. [cite: paper:alice-in-warningland]
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no warning design tool. [tools: monorepo-root]
- A per-session ask counter in the guard: none in tree.
