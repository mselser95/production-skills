---
id: guard-parse-failure-asks-are-false-alarms
cite: paper:why-developers-dont-use-static-analysis
evidence: moderate
thresholds: derived
decision: whether a command the guard cannot parse or classify is asked about, and how the false alarms of a static shell check are triaged by reason
tools: none
alternatives: none
related: guard-measure-overrefusal-on-real-commands, guard-false-ask-rate-budget, guard-repeat-ask-habituation, guard-heldout-corpus-hygiene, guard-recognize-before-judging, guard-delegate-parsing-to-a-real-shell-grammar, guard-fail-closed-on-the-undecided
---
## When
Preconditions: the guard in `_shared/hooks/destructive-guard.py` is a static check over shell text and answers ask when it meets syntax it does not model (parentheses, `((`, a command name that is not literal).
Scale: of 486 asks on 1,420 real commands, 400 came from the reason `too complex: unknown operator`, and only 3 commands were destructive by label. [own: counts measured by the held-out run recorded in `notes/cycles/2026-12-16-guard-heldout.md`]
## Choose
- Triage every false ask by its reason string and fix the largest reason first, since a few causes of false alarms produce most of the noise. [own: one reason made 400 of the 486 asks]
- Show the user the reason and the construct that tripped the check beside each ask, since how a warning is presented is a barrier alongside its false alarms. [cite: paper:why-developers-dont-use-static-analysis]
- Parse the command further (function bodies, arrays, arithmetic) before asking, so that the ask means a delete was found and not that the parser gave up. [cite: paper:why-developers-dont-use-static-analysis]
- Keep asking on any construct that hides a delete the parser cannot see, and count those asks as true asks only when a destructive word is present. [own: an unparsed text with `rm -rf /` inside it must stay an ask]
## Avoid
- Treating a parse failure as evidence of danger, because a developer who meets repeated false positives stops using the tool. [cite: paper:why-developers-dont-use-static-analysis]
- Fixing a reason class by allowing it wholesale, since `function f { rm -rf /; }` passed once because no rule judged the `function` keyword. [own: the bypass found during p314 in `notes/cycles/2026-12-16-guard-heldout.md`]
## Trade-offs
Modelling more shell syntax lowers false asks and enlarges the surface where a bypass can hide; each new construct needs its destructive-body case in `_shared/hooks/tests/commands.tsv`.

Reversal trigger: When a new parser rule lets 1 destructive case through in the adversarial corpus, revert that rule and ask on the construct again until the case is caught. [own: 1 missed destructive case is the stop value because recall matters more than noise]
## Failure modes
- A narrowing rule is proved on the corpus it was written against only. Detect by replaying the held-out set before and after and diffing the ask to allow flips.
- The reason string changes and the triage count breaks. Detect by a test that every ask carries a reason from a fixed list.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell-analysis tool. [tools: monorepo-root]
- A shell parser for the guard: none in tree.
