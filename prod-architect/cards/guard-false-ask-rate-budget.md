---
id: guard-false-ask-rate-budget
cite: paper:alice-in-warningland
evidence: moderate
thresholds: derived
decision: what false-ask rate the guard may have before its asks stop being read, and which share of asks must be real
tools: none
alternatives: none
related: guard-measure-overrefusal-on-real-commands, guard-repeat-ask-habituation, guard-parse-failure-asks-are-false-alarms, guard-heldout-corpus-hygiene, guard-fail-closed-on-the-undecided
---
## When
Preconditions: a human answers each ask of `_shared/hooks/destructive-guard.py` in a coding session, and the guard's rate of asks on harmless commands is measured by `_shared/hooks/tests/heldout-run.py`.
Scale: the plain-command stratum had 11.8% false asks and the whole corpus 27% after narrowing, and no source below fixes a tolerable rate. [own: figures measured by the held-out run recorded in `notes/cycles/2026-12-16-guard-heldout.md`]
## Choose
- Set a stated false-ask budget for plain commands, record it as an assumption, and fail the held-out run when the measured Wilson upper bound exceeds it. [own: the field studies give no tolerable rate, so the budget is an assumption]
- Judge a warning by whether users act on it in the field, using the share of asks answered with continue as the signal, since a warning that is always continued is no longer read. [cite: paper:alice-in-warningland]
- Compare asks of different kinds separately, because the same user continued through very different shares of different warnings, so one pooled rate hides a kind that fails. [cite: paper:alice-in-warningland]
- Treat the design of the ask as part of the rate: a clearer ask changes behaviour with the same number of asks. [cite: paper:alice-in-warningland]
## Avoid
- Setting the budget at the measured rate and calling it met. [own: a budget equal to today's 27% would never fail]
- Using an ask rate measured in a browser as a target for the guard; it shows how to measure behaviour, not what to tolerate. [cite: paper:alice-in-warningland]
## Trade-offs
A tight budget forces more parsing work and risks letting a destructive command pass; a loose one trains the user to approve without reading.

Reversal trigger: When the share of asks that the user answers with continue and that were labelled harmless exceeds 90% over 100 asks, the budget is too loose; tighten it. [own: 90% over 100 asks is an assumed signal of a warning no longer read]
## Failure modes
- The user answers all asks the same way in a long session. Detect by logging the answer to each ask and its position in the session.
- The budget is checked on the self-written corpus. Detect by naming the corpus file in the gate output.
- Users learn to skip the asks after meeting false positives, and then skip the true one too. Detect by sampling the answers given to labelled-harmless asks. [cite: paper:why-developers-dont-use-static-analysis]
- The attention to a repeated ask falls after the second sighting. Detect by comparing the answer time of the first and the third ask of one text. [cite: paper:polymorphic-warnings-habituation-fmri]
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no ask-rate gate. [tools: monorepo-root]
- An ask-rate gate over the held-out run: none in tree.
