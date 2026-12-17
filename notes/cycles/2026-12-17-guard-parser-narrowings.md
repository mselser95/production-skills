# Destructive guard: parser narrowings tried and dropped (p346, 2026-12-17)

Context: the blunt rules p346 added (any backslash-newline, any here-string to a non-reader, any non-literal
target, any DELETE token not in one simple statement) raised the held-out false asks from 21.39% to 25.83%.
A scout wrote narrowings to win some of it back; each was admitted only if shell-diff (0 bypasses on bash, dash,
zsh), guard-fuzz on fresh seeds 4-6 and the selftest stayed clean. The security review and an own audit then broke
seven of them. Rule applied: a narrowing with ANY bypass is dropped whole, never refined.

| # | Narrowing | Verdict | How it broke |
|---|-----------|---------|--------------|
| A | comments: `_comment_plain` admits quotes, backticks, parentheses | broken | its balance check disagrees with shlex's; a comment line can open a construct the next line closes |
| B | `$( )` / `${ }` scan inside double quotes bounded by a body | broken | the scan is quote-unaware (`"$(echo ")" b"`); an unclosed scan consumes the rest of the text |
| C | arith-var: an assignment asks only when its name recurs in the arithmetic | broken | `x=$(id); (( y > 1 ))`: a non-inert value beside arithmetic no longer asked |
| D | `_cont_risky`: a backslash-newline after a blank only joins lines | broken | `\\` + backslash-newline (escaped backslash) is read differently by `_cont_risky` and `tokenize` |
| E | option built by an expansion asks only in a segment holding a listed program | broken | the checked programs outnumber the list: `wipefs -$x /dev/sda`, `iptables -$x -F`, `userdel -$x bob` ran unasked |
| H2 | `_hold_brace_blanks`: blanks inside `${ }` stay in the word | broken | unclosed `${` held every later blank: `echo ${ ; git push --force origin main` was allowed |
| H1/G | `_inert_rhs`, `_plain_escaped_name` (an alias-bypass `\name` admitted for unlisted names) | dropped with the set | same family as C and the command-name rule; no gain worth a parser difference |
| F | `(( ))` arithmetic command words are not command words | dropped, unverified | no bypass found (120k-string fuzz vs the zero-narrowing guard) but never mutation-tested, and arithmetic contexts are exactly where p335's bypasses lived |

Outcome: the guard ships with ZERO parser narrowings. The adversarial rows for every broken shape stay in
`commands.tsv`; the fuzzer-grammar patch (escaped-backslash-before-continuation, assignment-with-expansion plus
arithmetic, quoted comments, `"$(echo ")"`, `-$x` options, unclosed `${`) is handed to the fuzzer's owner.

Last step: with zero narrowings the fuzzer (seed 6) still found one gap in the BASE reader: `< "$(e "${x-")"}";git
checkout --)"` (a `"` inside a substitution inside double quotes ends the outer string for a naive reader). Blunt
rule `dq_subst_unreadable`: a `$( )` / `${ }` inside double quotes whose body holds a quote, backslash or backtick
(or has no closer) asks (`unparsed-word`). Cost 38 more held-out false asks.

Final rates (held-out real commands, 1421): 405 false asks = 28.50% overall, plain 130/950 = 13.7% (baseline before
p346: 21.39% and 7.16%; before the dq rule 25.83% and 10.2%). shell-diff BYPASS=0 on bash, dash and zsh; guard-fuzz
seeds 4-9 all 0 bypasses.

Conclusion: the extra false asks cannot be bought back by relaxing the parser. Each relaxation is a place where
the guard and the shell read the same text differently, and the fuzzer missed the breaks the review found by
reading. False-ask reduction has to come from the ask UX: a one-keystroke allow-once, an allow-for-session scoped
to the exact command text, and showing WHICH structural rule fired, so the human absorbs the cost instead of the
parser guessing.
