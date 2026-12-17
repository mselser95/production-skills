---
id: guard-delegate-parsing-to-a-real-shell-grammar
cite: paper:morbig-posix-shell-parser
evidence: moderate
thresholds: derived
decision: whether the guard keeps its own shell tokenizer or reads commands through a parser built from the shell grammar, and under which conditions a missing parser makes the guard ask
tools: none
alternatives: none
related: guard-parse-tree-differential-is-the-bug-class, guard-recognize-before-judging, guard-judge-the-parse-tree-not-the-string, guard-differential-test-against-real-shells, guard-parse-failure-asks-are-false-alarms
---
## When
Preconditions: `_shared/hooks/destructive-guard.py` runs under an isolated Python interpreter on the standard library only, before every shell command the agent runs, and is widened to constructs (`$'...'`, `[[ ]]`, `((`, heredocs, `$( )`) that `shlex` does not model.
Scale: 12 bypasses in one day against `tokenize`/`find_subshells`. [own: the count is from the 2026-12-16 review]
Cost: `shlex.split` took 0.015 ms and a `dash -n` or `bash -n` spawn took 2.8 to 9 ms per call, measured locally on a loaded shared host and not budget evidence. [own: timings from a 50-call local loop on 2026-12-16]
## Choose
- Judge the residual by node kind in the tree, where an attack is input that changes the syntactic structure of the command. [cite: paper:essence-of-command-injection-attacks]
- Do not extend the guard's own lexer past the allowlist of `guard-recognize-before-judging`: shell token recognition is not regular, depends on the parsing and evaluation context, and the specification's grammar is ambiguous, so a hand lexer re-derives the hardest part of the grammar. [cite: paper:morbig-posix-shell-parser]
- For the residual commands outside the allowlist, take the parse from a tool built from the grammar (a shfmt or tree-sitter-bash AST, pinned by digest) when it is present, and ask when it is not present or fails; a missing tool is never a pass. [own: shfmt and tree-sitter were not installed on the host where this was checked]
- Do not use `bash -n` or `dash -n` as the parser: they report only valid or invalid, and `((echo x))` returned 0 under both while the two shells run it differently. [own: exit codes from the local run on 2026-12-16]
- Keep the dependency optional and measured: log how many asks the tool turns into passes in `_shared/hooks/tests/heldout-results.tsv` before it is required. [own: no measurement of its coverage exists in tree]
## Avoid
- Treating a real parser for one dialect as the end of the differential; a parser reads the dialect it was written for, and the command runs under the shell that is installed. [cite: paper:morbig-posix-shell-parser]
- Making the guard depend on a binary that CI or a fresh machine lacks and then letting the missing binary fail open. [own: the guard's contract is that a command it cannot analyse asks]
## Trade-offs
An optional pinned parser adds a supply-chain item (a digest to maintain, a download in `make hooks`) in return for removing the lexer's bug class from the residual; the allowlist alone costs nothing to install but asks on more commands.

Reversal trigger: When over a month of held-out runs the residual commands that the allowlist asks on are under 2% of all commands, drop the parser dependency and keep the allowlist only. [own: 2% is an assumed bound under which the dependency is not worth its upkeep]
## Failure modes
- The pinned binary is swapped. Detect by checking its digest at each run or at install time.
- The parser accepts a command the shell rejects, or the reverse. Detect with the differential rows of `guard-differential-test-against-real-shells`.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A pinned shell-AST tool with a digest and a loader: none in tree.
