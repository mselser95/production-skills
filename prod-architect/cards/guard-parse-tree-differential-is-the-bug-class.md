---
id: guard-parse-tree-differential-is-the-bug-class
cite: paper:security-applications-formal-language-theory
evidence: moderate
thresholds: derived
decision: how the guard treats a command that its own parser and the shell that runs it can read as two different parse trees
tools: none
alternatives: none
related: guard-recognize-before-judging, guard-delegate-parsing-to-a-real-shell-grammar, guard-differential-test-against-real-shells
---
## When
Preconditions: `_shared/hooks/destructive-guard.py` re-implements part of a shell grammar (`tokenize`, `find_subshells`, `strip_heredocs`, `analyze`) and judges the result, while bash, dash or zsh executes the same bytes.
Scale: one day of widening the parser met 12 bypasses in a row from an automated security review, each a case where the guard and a shell read one command differently (comment detection, `$'...'`, `[[ ]]` spans, `((` as a nested subshell in dash, arithmetic evaluating variable contents). [own: the count and classes are from the 2026-12-16 review of the guard]
## Choose
- File each finding as one of two weaknesses, insufficient recognition or parser differential, so an audit of the guard counts them under a name. [cite: paper:seven-turrets-of-babel-langsec-errors]
- Expect shells to disagree on edge constructs even when all aim at POSIX, and pick the oracle shells by what runs on the user's machines, not by one reference. [cite: paper:smoosh-posix-shell-semantics]
- Name the defect class by its source: two components that parse one input into different trees, with the exploit the difference between the trees, and file each bypass under it rather than as a one-off. [cite: paper:security-applications-formal-language-theory]
- Add a corpus row for every bypass as a pair (command, shell) so the fix is tested against the reading of the shell that diverged, not only against the guard's own reading. [own: a fix that was tested only against the guard's own tokens re-opened the next hole on 2026-12-16]
- Treat a construct whose meaning depends on the shell (`((`, `$'`, `[[`, arithmetic on variable contents) as a reason to ask when the target shell is not known. [own: dash and bash gave different results for `((echo x))` and `$'a b'` in a local run on 2026-12-16]
## Avoid
- Fixing each bypass by one more special case in `tokenize`, since each patch adds grammar the guard must keep equal to the shell's. [own: every patch of the day opened the next bypass]
- Judging a command by the parse of one shell when the command is run through `sh -c`, whose shell is not the one the guard modelled. [cite: paper:security-applications-formal-language-theory]
## Trade-offs
Asking on every shell-dependent construct raises the false-ask rate for scripts that use `[[ ]]` and arithmetic; the rate is the price of not guessing which shell runs them.

Reversal trigger: When the guard's rules are an allowlist that the recognizer of `guard-recognize-before-judging` enforces and no differential row has failed for 30 days, shell-dependent constructs may be parsed again by a real grammar. [own: 30 days is an assumed quiet period]
## Failure modes
- The differential is closed for bash but open for the shell `sh` names on the runner. Detect by running each corpus row under bash, dash and zsh and comparing the commands each executes.
- A new rule is added without a differential row. Detect by a corpus check that every rule id has at least one shell-pair row.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A shell-pair corpus runner for `_shared/hooks/tests/`: none in tree.
