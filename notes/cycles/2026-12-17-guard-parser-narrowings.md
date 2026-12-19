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

## Second security review of f4225a7b: three more fail-open paths (all confirmed)

Each reproduced with a row that ALLOWED on f4225a7b, fixed blunt, and proved RED by reverting the fix in the source
(destructive-guard-selftest section 11).

1. Short-cluster scan of the mv -n exemption: `mv -Sn x ~/.zshrc` allowed (the `n` is `-S`'s suffix value, not an option);
   `cp -Sn x /etc/hosts` the same through cp's `"n" in shorts`. The `-n` exemption could not be deleted: labelled allow rows
   (`mv -n a ~/.zshrc`, `cp -n a /etc/hosts`) force it. So `cp_walk` reads clusters letter by letter with the program's
   value-taking set (cp / mv: S t; install: S m o g t); a value swallows the rest of the cluster or the next word, and a
   command with S or t in it is never exempt.
2. `-t` read out of another option's value: `cp -St/tmp x /etc/hosts`, `mv -St/tmp x ~/.zshrc`, `install -St/tmp ...`,
   `install -mt/tmp ...` and `install -gt /tmp x /etc/hosts` took `/tmp` as the target while the real target was
   `/etc/hosts`. Same walker: `-t` is the target only when `t` is the option letter itself. An unknown letter or a digit
   option is an unmodelled option and asks (`odd`). The same walker closes `cp x /etc/hosts -S y` (the old last-positional
   rule took `y`, the value of an option after the operands).
3. `forget_rebound` popped only leading assignments: `x=/tmp/a; echo a x=/; rm -rf "$x"` and `x=/tmp/a; x+=/../..; rm -rf "$x"`
   kept the stale literal. Every NAME that appears as `NAME=`, `NAME+=` or `NAME[i]=` in any NON-leading word of a segment
   is now popped, so a later `$NAME` is unknown and asks (`x+=` is not matched by the leading-assignment pattern, so it falls
   into the same loop).

Open owner-gated bypass (label not changed): `cp -i a /etc/hosts` is an allow-labelled row, so the cp -i exemption stays, and
`yes | cp -i a /etc/hosts` is still ALLOWED although `yes` answers the prompt and overwrites the file. Deleting the
exemption is the fix; it needs the owner to relabel that row.

Cost: 0 changed verdicts on the three existing corpora (their verdict digests are identical: heldout and recall unchanged,
commands.tsv moves only by the 18 added rows), so the false-ask delta is 0 (held-out 419/1421, plain 137/950 unchanged).

A fourth, found by guard-fuzz seed 17 while proving the three (pre-existing, same in f4225a7b): `chrt - 0 servic${E}e ssh stop`
and `chrt -f 0 service ssh stop` were allowed. A wrapper option makes the unwrap re-align on the first CHECKED program, and
`service` / `systemctl` are deliberately not in CHECKED, so it skipped them and judged the later word `ssh`. Blunt fix: the
re-align stops (the wrapper ask stands) at a `service` / `systemctl` word or any word it cannot name. Seeds 17 and 18
(n=4000) then give 0 bypasses in every family.

## Third review (automated, 0117e7ee): two findings

1. HIGH, wrapper re-alignment that gave up and let a safe-named `rest[0]` through: EXPLOITED, FIXED. The alignment loop stops
   at a word it cannot name (or at `systemctl` / `service`); with `rest[0]` in SAFE_READONLY | DB_CLIENTS | SCRIPT_RUNNERS the
   command was allowed although `rest[0]` can be a wrapper option's VALUE, not the program. Reproduced (allowed on 0117e7ee):
   `sudo --user id $CMD -rf /etc/x` (GNU sudo's `--user NAME` takes the next word, so `$CMD` runs as user `id`),
   `sudo --group id ls $(echo rm) -rf /etc/x`, `sudo --user cat "$CMD" -rf /etc/x`, `env -a ls $CMD -rf /etc/x`
   (GNU env `-a ARGV0`), `env --unset=FOO date $CMD ...`. The `chrt` / `taskset` shapes already asked (rest[0] is the
   priority or mask, never a safe name). The sandbox stubs of shell-diff.py are NOT faithful for these (their `sudo` / `env`
   stub treats any `--long` as a flag and `exec`s the value), and no GNU env / sudo exists on this host, so the proof is the
   wrappers' documented getopt semantics plus the guard's own before/after rows, not a stub run. Blunt fix: when the loop
   stopped (`stopped`), the wrapper ask stands whatever `rest[0]` is. Reverting that one expression turns the three
   `review3 1` rows of selftest section 11 allow (RED).
   Side effect: one existing row (`sudo -n python3 -c "...DROP TABLE..." git ...`) still asks, with the wrapper reason.
2. MEDIUM, cp / mv / install long options with a value that are not in CP_LONG_VALUE: NOT EXPLOITABLE, hardened anyway.
   The only required-argument long options missing were `cp --no-preserve ATTR` and `cp --sparse WHEN` (`--backup`,
   `--context`, `--preserve`, `--reflink`, `--update` take their value only through `=`, so the next word really is an
   operand). A misread value is always a word BEFORE the real operands, so it only adds an operand: the destination is the last
   operand and is unchanged (`cp --no-preserve X a /tmp/b` allows and real cp also writes only /tmp/b; it reads X as the
   attribute list). The one shape that could flip a verdict, a value that looks like an exempting flag
   (`cp --no-preserve -n a /etc/b`, `cp --sparse -i a /etc/b`: the guard took `-n` / `-i` as the exempting option and
   ALLOWED), is not destructive: the real cp rejects `-n` as an invalid attribute / sparse mode and runs nothing. Both
   options are now in CP_LONG_VALUE, so the shapes ask (as every `cp onto /etc/...` does); the abbreviated spellings
   (`--no-pres`) are unmodelled and already ask. Locked in by 10 rows of commands.tsv (ask / allow) and 2 mutation rows.
Cost: 0 ask->allow flips on commands.tsv, heldout and recall; heldout and recall verdict digests unchanged, so the false-ask
delta is 0 (held-out 419/1421, plain 137/950 unchanged); commands.tsv moves by the 20 added rows and one changed reason.

## Fourth review (automated, 2c09b94b): the wrapper fix was incomplete

1. HIGH, the ambiguity gate skipped a CHECKED `rest[0]`: EXPLOITED, FIXED. The third-review fix only asks when `rest[0]` is NOT a
   checked program, but a wrapper option's VALUE can itself be a checked name. Reproduced (allowed on 2c09b94b):
   `sudo --user git $CMD -rf /etc/x`, `sudo --user docker $CMD ...`, `sudo -nu git $CMD ...` (clustered), `sudo --close-from git ...`,
   `sudo -E --user git ...`, `env -a git ...`, `doas -u root git ...` (judged as git, correctly, but only by luck), `nice --adjustment git`,
   `stdbuf -o git` / `--output git` / `-i git`, `xargs --max-args git` / `--delimiter git` / `--arg-file git`, `nohup -x git ...`.
   (`--group kubectl`, `env -u git` already asked: those words were skipped by the old tables.) The guard judged `git $CMD -rf` as a git
   command while the real program was `$CMD`. Every patch of the gate (this is the third) reopened a hole, so the gate is not patched
   again: the wrapper options are MODELLED (`_WRAP`, `wrap_opt`) from the man pages of sudo, doas, env, nice, ionice, chrt, taskset,
   timeout, stdbuf, setsid, nohup, xargs, time, command, caffeinate, unbuffer: short and long, `--opt=V` and `--opt V`, clustered
   shorts, attached values, so the program is resolved exactly (`sudo --user git $CMD` is judged as `$CMD`: not literal, asks).
2. HIGH, a safe-named `rest[0]` was still trusted on an option path: EXPLOITED in shape, FIXED. Any option OUTSIDE the wrapper's table
   (`inexact`) now asks whatever `rest[0]` is, and whatever the re-alignment found (`sudo --weird id -rf /etc/x`,
   `sudo --weird git status`, `env -S 'git push' ...`, `exec -ca git ...`, `nohup -x ...`). A specific finding of a named program
   outranks the generic wrapper reason (both ask). `xargs -I X X ...` (the program IS the replace string) asks.
   Cost: more asks only on unmodelled options. The two old mutation recipes (G4, G5 of selftest section 11) now also switch the model
   off (`GOFF`), because the model is a second line of defence for the same rows.
Scope added by a validator of 2c09b94b: `cp_exempt` exempted any `-i` / `-n` regardless of order (`cp -i -f x ~/.bashrc`,
`cp -n -f x ~/.bashrc` ALLOWED). It now takes mv's last-wins rule (`clobber_last`). OWNER-GATED, left allowed because a labelled-allow
row would flip: a BARE `-i` still exempts (`cp -i a /etc/hosts`, `yes | cp -i a /etc/hosts`, which also lets `cp -i x ~/.ssh/id_rsa` through);
`install -C` / `--compare` onto a protected target (`install -C tool /usr/bin/tool`, `install --compare a /etc/b`, which also lets
`install -C x /usr/bin/ls` and `install --compare x /etc/passwd` through): the owner must approve relabelling those four rows.
Missing tests added: `rule:` rows for found-cp-longopt, found-mv-longopt, found-install-longopt, found-truncate-protected.
Lesson, again: a fix of the form "except when rest[0] is X" is a narrowing; the parse has to be exact or the answer is ask.
