---
id: guard-fail-closed-on-the-undecided
cite: paper:enforceable-security-policies
evidence: moderate
thresholds: derived
decision: what the guard does with a command it was not able to decide on, and how the decision stays a function of what the guard can see
tools: none
alternatives: none
related: guard-recognize-before-judging, guard-parse-failure-asks-are-false-alarms, guard-false-ask-rate-budget
---
## When
Preconditions: the guard is a monitor that decides allow or ask from the command text before it runs, and some commands cannot be decided from the text alone (variable contents, files that will be sourced, `eval` of a built string).
Scale: the guard's contract already says a command it cannot analyse asks (`TooComplex`, the catch in `main`); the 12 bypasses were commands it believed it had analysed. [own: from the module docstring and the 2026-12-16 review]
## Choose
- State the guard's class: a monitor that watches what it is shown and judges it, a class of policies characterized by what such a mechanism can enforce. [cite: paper:enforceable-security-policies]
- Make "undecided" a third verdict next to allow and ask, and map it to ask in one place, so that no code path can return allow without having decided. [own: an implicit fall-through to allow is how a command is passed unjudged]
- Record the reason of each undecided ask in the decision log (`log_decision`), by class (too complex, shell-dependent, non-literal value, unresolved cwd), and review the counts. [own: reasons are what lets false alarms be triaged, see the parse-failure card]
- Keep allow decisions to the recognized allowlist, and let a rule that matches destructively override it only toward ask. [own: a rule that can turn ask into allow is a bypass waiting for a parser difference]
## Avoid
- Returning allow from an exception handler, a timeout or a parse that returned nothing. [own: the guard's contract is fail closed on what it cannot analyse]
- Counting an undecided ask as a false alarm without looking at its reason. [own: reasons decide whether an ask is noise, see the parse-failure card]
## Trade-offs
Fail-closed costs prompts; the budget for them is `guard-false-ask-rate-budget`, and the answer to a prompt rate over budget is a wider recognized language with rows, never a silent allow.

Reversal trigger: When the undecided class makes up more than 50% of all asks in a month of logs, widen the recognized language by its most common member before the next review. [own: half is an assumed share]
## Failure modes
- A new code path returns None and the caller reads it as allow. Detect by a test that every non-ask return is an explicit allow value.
- The kill switch `DESTRUCTIVE_GUARD_DISABLE` is left on. Detect by logging its use.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A tri-state verdict type in `_shared/hooks/destructive-guard.py`: none in tree.
