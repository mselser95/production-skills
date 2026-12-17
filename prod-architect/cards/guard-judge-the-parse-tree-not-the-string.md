---
id: guard-judge-the-parse-tree-not-the-string
cite: paper:essence-of-command-injection-attacks
evidence: moderate
thresholds: derived
decision: whether a command is judged from the syntactic structure a grammar gives it or from its string, in particular where a value that is not literal enters the command
tools: none
alternatives: none
related: guard-recognize-before-judging, guard-delegate-parsing-to-a-real-shell-grammar
---
## When
Preconditions: the guard resolves literal same-command assignments (`d=/; rm -rf $d`) and expansions into a path, and a value it does not control (a variable, a substitution, arithmetic) may change what the command does.
Scale: one of the 12 bypasses was arithmetic that evaluates the contents of a variable, so a string that looked inert changed the command at run time. [own: from the 2026-12-16 review, reproduced locally with `echo $((x))` where `x` holds a subscript with a command substitution]
## Choose
- Take the tree from a parser written against the shell grammar's context-dependent lexing, because a tree from a plain lexer-then-parser pipeline mis-reads the contexts that matter here. [cite: paper:morbig-posix-shell-parser]
- State the rule as structure: an input that spans more than one node of the parse tree, or adds an operator, changes the command, and that is the attack. [cite: paper:essence-of-command-injection-attacks]
- Ask whenever a non-literal value sits where a path, a ref or an operator is judged, instead of trying to read its value. [own: the guard cannot know a variable's value at hook time]
- Test with the tree, not the text: for each corpus row compare the command list from a real grammar with the guard's own list, and ask where they differ. [cite: paper:essence-of-command-injection-attacks]
## Avoid
- Sanitizing by reading the value's characters (blocking `;` or `$(`), since the value is isolated from the structure it will take part in. [cite: paper:essence-of-command-injection-attacks]
- Resolving a variable in arithmetic context at all. [own: arithmetic evaluates the variable's contents as code in bash]
## Trade-offs
Asking on any non-literal in a judged position makes `rm -rf "$BUILD_DIR"` a prompt even when the variable is safe; a literal same-command assignment keeps passing.

Reversal trigger: When a real-grammar tree has been available for 100% of the commands of a month of logs (see `guard-delegate-parsing-to-a-real-shell-grammar`), judge the node kinds there and drop the string-level checks. [own: depends on the delegation decision]
## Failure modes
- The tree comes from a different dialect than the one that runs. Detect by parsing under two dialects and asking when the command lists differ.
- A literal assignment is shadowed later in the same command. Detect by a corpus row that re-assigns before use.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shell parser or guard. [tools: monorepo-root]
- A tree-level comparison in the corpus runner of `_shared/hooks/tests/run-corpus.py`: none in tree.
