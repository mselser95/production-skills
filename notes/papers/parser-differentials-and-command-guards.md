# LangSec and static shell analysis, read for a PreToolUse command guard (2026-12-21)

Front: SE papers / security. Companion to `notes/papers/2026-12-16-parser-differentials.md`, which already covers Sassaman 2013,
Momot 2016, Su 2006, Morbig, Smoosh and Schneider with DOIs and the 12-bypass history. This note does not repeat those claims.
It adds the "shotgun parsing" line, the exploit-as-computation line, the older static-analysis-of-shell work, and turns all of it
into testable recommendations for `_shared/hooks/destructive-guard.py` (a PreToolUse hook: it sees the command text, then the
shell runs it; undecided means "ask").

## How to read the marks

I did not fetch anything for this note; every claim is from memory of the paper, in my own words, with no DOI or URL given.
A work I am sure exists but whose details I am unsure of says so. "(unverified)" means: check before citing in a card.

## Sources

1. Sassaman, Patterson, Bratus, Locasto, "Security Applications of Formal Language Theory", IEEE Systems Journal, 2013.
   Claim: input handling is a recognition problem; a protocol or format should be a language simple enough that its recognizer
   is decidable and testable, and a parser differential (two parse trees for one input) is the exploit. Implication: the guard
   and the shell are two parsers of one string, so any construct the guard reads differently from bash or dash is a hole. The
   guard must shrink what it claims to read (allowlist of constructs), not grow a lexer that tracks the shell.
2. Momot, Bratus, Hallberg, Patterson, "The Seven Turrets of Babel: A Taxonomy of LangSec Errors and How to Expunge Them",
   SecDev 2016. Claim: input-handling bugs fall into a small taxonomy, among them parsers whose language was never defined
   and recognition code mixed with processing. Implication: write down the guard's accepted language once (what `tokenize`
   accepts) and keep it apart from the rules in `check_*`.
3. "Shotgun parsing": the term comes from the LangSec group (Sassaman, Patterson, Bratus, and Locasto are the authors I
   associate with it; the exact first paper is unverified, possibly the 2011 ;login: article "The Halting Problems of Network
   Stack Insecurity"). Claim: checking is scattered through the processing code, so some input is already acted on before a
   later check rejects it; the remedy is to recognize the whole input first and process only what was accepted. Implication:
   `decide()` must finish tokenizing and unwrapping the whole command, nested `$( )`, `bash -c` and heredocs included, before
   any rule returns allow; today a rule may judge a segment while a later segment is still unparsed. A single "undecided
   anywhere means ask" gate after full recognition is the fix.
4. Bratus, Locasto, Patterson, Sassaman, Shubina, "Exploit Programming: From Buffer Overflows to Weird Machines and Theory of
   Computation", ;login:, 2011. Claim: an exploit is a program written in the "instruction set" of unintended behaviour
   of the target; the more expressive the input language, the richer the weird machine. Implication: shell has expansions that
   compute (arithmetic that evaluates variable text, `eval`, `$'..'`); each one the guard reads as inert text is a place where
   the attacker, or a confused model, runs code the guard never saw. Treat computation constructs as "ask", not "ignore".
5. Sassaman, Patterson, "Exploiting the Forest with Trees", Black Hat USA 2010 (talk, not a paper; slides existence
   confident, content from memory, details unverified). Claim: parse-tree differentials between components that share a format
   (certificates, in that talk) turn one input into two meanings. Implication: same as 1; one canonical parse for the decision.
6. Régis-Gianas, Jeannerod, Treinen, "Morbig: a static parser for POSIX shell", SLE 2018. Claim (already in the 12-16 note):
   shell lexing depends on parsing and execution context; a grammar-derived parser is more trustworthy than a hand one.
   Added implication: Morbig parses POSIX sh only. bash-only syntax (`[[ ]]`, `(( ))`, arrays, `$'..'`, `<( )`) is outside
   its language, so a Morbig-backed guard must ask on anything it rejects, and it cannot remove the need for the shell oracle.
7. Greenberg, Blatt, "Executable Formal Semantics for the POSIX Shell", POPL 2020 (the journal issue is PACMPL 4); Smoosh.
   Claim: an executable semantics, tested against the POSIX suite and several shells, shows the shells disagree. Implication:
   "what does the shell do with this command" has no single answer, so the guard needs a target-shell notion or must ask when
   the answer depends on it. Greenberg also wrote on shell word expansion enabling injection (title and venue unverified).
8. Holen, ShellCheck (open-source tool, github.com/koalaman/shellcheck; no paper that I know of). Claim: a pattern-based
   linter over a hand-written Haskell parser catches quoting, word-splitting and `rm "$var/"` classes (SC2086, SC2115 and
   neighbours, from memory). Implication: it is evidence that most dangerous shapes are few and nameable (unquoted expansion
   in a destructive argument), and that a linter's heuristic "probably fine" is the wrong default for a guard: ShellCheck warns,
   it never promises a command is safe. The guard may reuse its rule ideas, not its trust model.
9. Mazurak, Zdancewic, "ABASH: Finding Bugs in Bash Scripts", PLAS 2007 (confident the paper exists; abstract details
   unverified). Claim as I recall: an abstract-interpretation style analysis of bash scripts that tracks possible values of
   variables to find mistakes. Implication: value tracking through assignments is a known hard problem; the guard's own
   "resolve literal same-command assignments" is the cheap end of it and should stay literal-only, asking on anything else.
10. Su, Wassermann, "The Essence of Command Injection Attacks in Web Applications", POPL 2006 (in the 12-16 note). Reused here
    for one point: the check is on structure (did untrusted text change the syntax tree), which for a guard means "did the
    variable or substitution land where a path or flag is judged", not "does the string contain `;`".

Not cited because I am not sure of title or authors: the PaSh and POSH shell-parallelization papers (Vasilakis et al.), which
annotate commands with argument semantics and are relevant only if the guard ever needs a per-command flag table.

## Three implied design choices

- Allowlist versus denylist. The LangSec line is one-sided: define the accepted language, reject the rest. A denylist of
  destructive commands is a rule set (what `check_*` does) and is fine as the JUDGE; it is not a recognizer. The guard needs
  both layers and must not let the denylist stand in for the allowlist (a command not on the denylist is allowed only if it was
  fully recognized).
- One canonical parse versus several readers. The danger is two readers: the guard's and the shell's. The guard may keep
  several readers only as a TEST oracle (bash, dash, zsh run with recording stubs); at decision time it uses one parse and asks
  when that parse cannot be shown to match every plausible shell.
- Full recognition before processing. Recognize the entire command (all segments, all nesting, all heredocs) into one
  structure; only then run the rules over it. Any exception, depth limit or leftover byte is a single undecided verdict that
  maps to ask in one place.

## Recommendations (each testable)

1. Leftover-byte test. Add a corpus mode where each row is the command plus a deliberately unparsable suffix (`; $'` , `; ((`,
   an unterminated `$(`); assert the guard asks for EVERY row even when the prefix is harmless or already on a deny rule.
   Fails today if any rule returns before the whole text is recognized. Row class: `commands.tsv`.
2. Shell-oracle subset check. For each corpus row, run bash and dash with stub executables that log argv; fail when a stub
   was called with a destructive argv (`rm` with `-r`, `git push --force`) that the guard did not ask about. Mutation to
   prove it RED: make `understand()` treat `$'..'` as plain quoting.
3. Computation constructs ask. Table-driven test of constructs that compute (`$(( ))` with a variable, `eval`, `$'..'`,
   `<( )`, `${var@P}`, `bash -c "$var"`): each asks when it is in a judged position (path, ref, operator) and passes when it is
   in a pure data position (an `echo` argument); both directions are rows, so the allowlist cannot be widened to everything.
4. Separate the language from the rules. Check mechanically (an archtest-style grep in the selftest) that the rule functions
   (`check_rm`, `check_git`, `check_docker`, `check_chmod`) take only parser output and never the raw command text; a rule
   that re-scans raw text is a second reader and the test must fail on it.
5. Dialect row. Add rows whose meaning differs between bash and dash (`((echo x))`, `echo $'a b'`) with expected verdict ask
   while the guard cannot tell the target shell; flip a row to pass only with a corpus note naming the shell that was proven.
