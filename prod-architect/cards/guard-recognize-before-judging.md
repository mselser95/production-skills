---
id: guard-recognize-before-judging
cite: paper:seven-turrets-of-babel-langsec-errors
evidence: moderate
thresholds: derived
decision: whether the guard first recognizes a command as belonging to a small language it fully understands, and asks on everything outside it, before any rule judges what the command does
tools: none
alternatives: none
related: guard-parse-tree-differential-is-the-bug-class, guard-judge-the-parse-tree-not-the-string, guard-delegate-parsing-to-a-real-shell-grammar, guard-fail-closed-on-the-undecided, guard-parse-failure-asks-are-false-alarms
---
## When
Preconditions: the guard's rules (`check_rm`, `check_git`, `check_docker` and the rest of `check_program`) run on tokens that `tokenize` produced with no step that first says the whole command was understood.
Scale: the bypasses of 2026-12-16 became fail-closed allowlists only after 12 rounds of blacklist fixes. [own: the order of fixes is from the same review]
## Choose
- Compare the recognizer's parse with the shell's on the same input and treat any difference as the exploit, since an attack of this kind is the difference between two parse trees of one input. [cite: paper:security-applications-formal-language-theory]
- Keep the verdict a function of the command text the guard is shown, and say which text properties are decidable from it; the rest is outside the recognized language and asks. [cite: paper:enforceable-security-policies]
- Split the guard into a recognizer that accepts a command only when every byte is explained by the supported language, and a judge that runs only on accepted commands. [cite: paper:seven-turrets-of-babel-langsec-errors]
- Define the supported language as an allowlist: plain words, single and double quotes without expansion, and the operators `;`, `&&`, `||`, `|`; every other byte class is outside it and asks. [own: the 12 bypasses all used a byte class that is outside this set]
- Name the two defects as findings in the review template: insufficient recognition (the check is unfit for the input the code later acts on) and parser differential (two components read it differently). [cite: paper:seven-turrets-of-babel-langsec-errors]
## Avoid
- Letting the judge see a token the recognizer did not accept, since then the judge's own reading of the input is the unchecked second parser. [cite: paper:seven-turrets-of-babel-langsec-errors]
- Growing the allowlist by hand during an incident; each addition needs a corpus row in `_shared/hooks/tests/commands.tsv` and a differential row. [own: an addition without a row is how the day's later holes came back]
## Trade-offs
A narrow recognizer asks on more commands than a wide parser would; the guard-false-ask-rate-budget card sets how much of that is paid.

Reversal trigger: When the held-out false-ask rate of the recognizer is over the budget of `guard-false-ask-rate-budget` for 2 measurements in a row, widen the language by the most frequent outside construct, with its rows. [own: two measurements is an assumed count]
## Failure modes
- The recognizer and the judge disagree on word boundaries. Detect by having the judge take only the recognizer's output, never the raw string.
- The allowlist is widened until it is the old parser. Detect by counting the byte classes it accepts and failing a check when the count rises without a corpus row.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A recognizer module split from `_shared/hooks/destructive-guard.py`: none in tree.
