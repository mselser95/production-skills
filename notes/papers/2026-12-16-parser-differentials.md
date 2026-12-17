# The guard must not out-parse the shell: recognize a small language, fail closed, test against real shells (2026-12-16)

Front: SE papers / security. Trigger: while the destructive-command guard's shell parser was widened (2026-12-16), an automated
security review found 12 guard bypasses in a row. All were parser differentials: the guard read a command differently from bash or
dash (comment detection, `$'...'`, `[[ ]]` spans, `((` as a nested subshell in dash, arithmetic that evaluates variable contents).
Each fix opened the next hole until the rules became fail-closed allowlists.

Marks: abstracts fetched 2026-12-16 from Crossref, OpenAlex or Semantic Scholar; nothing below was read in full, so every claim
about a paper is the abstract's. All six DOIs resolve in Crossref. Not added: Kaminsky, Patterson, Sassaman, "PKI Layer Cake"
(FC 2010, https://doi.org/10.1007/978-3-642-14577-3_22) resolves in Crossref but no abstract was available from any of the three
services, and Saltzer, Schroeder (1975, https://doi.org/10.1109/PROC.1975.9939) has an abstract that names no design principle, so
neither is cited for a claim. Anderson 1972 was not fetched.

## Sources (ids in `prod-architect/cards/index.tsv`)

1. Sassaman, Patterson, Bratus, Locasto, "Security Applications of Formal Language Theory", IEEE Systems Journal 7(3), 2013,
   https://doi.org/10.1109/JSYST.2012.2222000 (`paper:security-applications-formal-language-theory`). Formalizes the parse tree
   differential attack: an exploit that lives in the difference between two parse trees of one input.
2. Momot, Bratus, Hallberg, Patterson, "The Seven Turrets of Babel", SecDev 2016, https://doi.org/10.1109/SecDev.2016.019
   (`paper:seven-turrets-of-babel-langsec-errors`). Input-handling bugs share two patterns: insufficient recognition (the checking
   logic is unfit for the inputs the program assumes) and parser differentials (two components read the input differently).
3. Su, Wassermann, "The Essence of Command Injection Attacks in Web Applications", POPL 2006, https://doi.org/10.1145/1111037.1111070
   (`paper:essence-of-command-injection-attacks`). An attack must change the intended syntactic structure; a sound and complete
   check follows from grammars and parsing; on SQL it gave no false positives or negatives.
4. Régis-Gianas, Jeannerod, Treinen, "Morbig: a static parser for POSIX shell", SLE 2018, https://doi.org/10.1145/3276604.3276615
   (`paper:morbig-posix-shell-parser`). The shell was not designed for static parsing; token recognition is not regular, lexing
   depends on the parsing and evaluation context, the specified grammar is ambiguous; existing hand parsers are hard to trust.
5. Greenberg, Blatt, "Executable Formal Semantics for the POSIX Shell", PACMPL 4(POPL), 2019, https://doi.org/10.1145/3371111
   (`paper:smoosh-posix-shell-semantics`). Compared against seven shells (bash, dash, zsh, OSH, mksh, ksh93, yash) on three test
   suites; the shells that "aim at POSIX" differ and are not one reference.
6. Schneider, "Enforceable Security Policies", ACM TISSEC 3(1), 2000, https://doi.org/10.1145/353323.353382
   (`paper:enforceable-security-policies`). Characterizes the policies enforceable by mechanisms that monitor execution. Its
   abstract does not say "fail-closed"; that rule below is ours.

## Local evidence (2026-12-16, this host; not budget evidence)

- `dash -c '((echo X))'` runs `echo` in a nested subshell; bash reads it as arithmetic and errors. `echo $'a b'` prints `$a b` in
  dash and `a b` in bash. `echo $((x))` with `x='a[$(cmd)]'` runs `cmd` in bash.
- `bash -n` and `dash -n` both return 0 for `((echo x))`: a syntax check reports valid or invalid, never the tree, so it cannot be
  the parser. Spawn cost per call: dash 2.8 ms, `/bin/bash` 3.6 ms, Homebrew bash 8.8 ms; `shlex.split` 0.015 ms.
- shfmt and tree-sitter are not installed here (no shfmt, no `tree_sitter` Python module); I did not run either.

## Where each lands

| Source | Implication for us | Files |
|---|---|---|
| Sassaman, Momot | Name the class; every bypass is a pair row (command, shell) | `_shared/hooks/tests/commands.tsv`, card `guard-parse-tree-differential-is-the-bug-class` |
| Momot, Schneider | Recognizer first, judge only on what it accepted; undecided is a verdict that asks | `_shared/hooks/destructive-guard.py` (`tokenize`, `analyze`, `TooComplex`, `main`) |
| Su | Judge structure and non-literal values, not characters | `check_program`, `subst`, `rm_target_reason` |
| Morbig | Do not extend the hand lexer; take residual parses from a grammar-built tool | `find_subshells`, `strip_heredocs`, `tokenize` |
| Smoosh | Shells are the oracle; run each row under several | `_shared/hooks/tests/run-corpus.py` |

## The three rules

1. **Recognize before judging; everything outside the recognized language asks.** The guard accepts a command only when every
   byte is explained by an allowlisted language (plain words, quotes without expansion, `;` `&&` `||` `|`); the rules in
   `check_program` see only recognizer output, and undecided is one verdict mapped to ask in one place (the exception handler, a
   timeout and an empty parse never return allow). Each new construct enters with a corpus row and a differential row. Cards:
   `guard-recognize-before-judging`, `guard-fail-closed-on-the-undecided`. (Momot, Sassaman, Schneider; fail-closed is ours.)
2. **Test the guard against the shells, not against itself.** For each corpus row, run the command under bash, dash and zsh with
   recording stubs for programs and fail when the guard's command list is a strict subset of any shell's; each of the 12 bypasses
   becomes a row with the diverging shell. Constructs whose meaning is shell-dependent ask when the target shell is unknown.
   Cards: `guard-differential-test-against-real-shells`, `guard-parse-tree-differential-is-the-bug-class`. (Sassaman, Smoosh.)
3. **A non-literal value in a judged position asks; judge structure, not characters.** A variable, substitution or arithmetic
   where a path, ref or operator is judged is an ask; character blocklists (`;`, `$(`) are dropped. Card:
   `guard-judge-the-parse-tree-not-the-string`. (Su, Wassermann.)

## Should the guard keep its own parser or delegate?

Recommendation: **stop growing the own parser; keep a tiny strict recognizer (rule 1) for the common case, and delegate the residual
to a real shell-grammar parser as an OPTIONAL, digest-pinned tool, asking when it is absent.** Do not make delegation mandatory
yet, and do not use `bash -n` as the parser.

Against today's 12 bypasses:

- Evidence for delegating: Morbig's abstract says token recognition is context-dependent and the grammar ambiguous, and that hand
  parsers are hard to trust; our 12 holes are those contexts. A parser built from the grammar removes the lexer bug class that
  produced them.
- Evidence against full delegation: (a) a real parser reads one dialect, and the differential survives it: Smoosh's seven shells
  differ, and bash and dash differed on `((` and `$'` on this host; mvdan-sh/shfmt and tree-sitter-bash parse bash, POSIX or mksh,
  not "whatever `sh` is on the box" (this is my reading of their documented dialect switches; I did not run either, and did not
  fetch their docs). The dialect choice must itself fail closed, and its test is rule 2. (b) The guard's contract is stdlib-only,
  `python3 -I`, no install step, on every Bash call; a Go binary or a tree-sitter wheel is a supply-chain item that a fresh machine
  lacks (neither is here). (c) `bash -n` is cheap (3 to 9 ms) but returns no tree and accepted the divergent `((echo x))` in both
  shells, so it can only add a "does bash reject it" check.
- Cost of staying as we are: 12 bypasses in one review pass after widening, each patch opening the next. The allowlist ends that
  by shrinking what the guard claims to understand; its price is more asks, bounded by `guard-false-ask-rate-budget`.

Order: (1) rule 1 and 2 now, with no new dependency; (2) measure how many asks the allowlist leaves (the held-out run); (3) only if
that share is material (the card sets 2% as an assumed bound), add the pinned parser behind a feature check and measure how many
asks it converts to passes before it is required. Not measured here: that share, and the real coverage of shfmt or tree-sitter on
the corpus. Not done here: no change to `_shared/hooks/` (other agents own it).
