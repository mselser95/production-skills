---
id: guard-differential-test-against-real-shells
cite: paper:smoosh-posix-shell-semantics
evidence: moderate
thresholds: derived
decision: how the guard's reading of a command is tested against the shells that actually run it, and which shells are the oracle
tools: none
alternatives: none
related: guard-parse-tree-differential-is-the-bug-class, guard-delegate-parsing-to-a-real-shell-grammar, guard-heldout-corpus-hygiene
---
## When
Preconditions: the guard's expected verdicts live in `_shared/hooks/tests/commands.tsv`, written from the guard author's reading of the shell, and the commands are run by bash, dash or zsh.
Scale: shells that aim at POSIX still disagree; in the Smoosh study the semantics was compared with seven shells (bash, dash, zsh, OSH, mksh, ksh93, yash) on three test suites. [cite: paper:smoosh-posix-shell-semantics]
## Choose
- Use installed shells as the oracle: for each corpus row run the command under each shell with every program replaced by a recorder, and compare the program list and arguments the shell would run with the guard's own list. [cite: paper:smoosh-posix-shell-semantics]
- Run the oracle in a scratch directory with no real programs on `PATH`, and never run a command from the destructive rows with its real programs. [own: a recorder that is not the real `rm` is what makes running rows safe]
- Fail the corpus check when the guard's list is a strict subset of any shell's list, and report the shell. [own: a subset means a command can run that the guard did not judge]
- Include a row for each of the 12 bypasses of 2026-12-16 with the shell that diverged. [own: they are the only known failing cases]
## Avoid
- Treating one shell's output as the truth for `sh -c`; on macOS `/bin/sh` is bash in posix mode and on many Linux runners it is dash. [own: `/bin/dash` and `/bin/bash` both existed on the check host and differed on `((`]
- Counting a green corpus as evidence when every row was written from the guard's own model. [cite: paper:smoosh-posix-shell-semantics]
## Trade-offs
The oracle needs several shells on the runner and a recorder harness; rows run in milliseconds, so the cost is the harness and its upkeep.

Reversal trigger: When the harness has run 1,000 generated rows with no strict-subset finding, run it nightly instead of on every push. [own: 1,000 is an assumed count]
## Failure modes
- The recorder changes what the shell parses (an alias or function shadows the program). Detect by running with a clean environment.
- A shell is missing on the runner and its rows are skipped. Detect by failing, not skipping, when a listed shell is absent.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A recorder-based shell oracle for the corpus: none in tree.
