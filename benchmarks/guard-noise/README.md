# guard-noise

`report.py GUARD.py CORPUS.tsv [--base GUARD2.py] [--col N] [--json]` runs a destructive-guard in process (any revision,
copied to a scratch file) on every `allow`-labelled row of a corpus TSV and counts the ask's reason id (the
`[reason: id]` tag of `ask_message`). Every ask on an allow row is noise: a command the corpus says should pass
that the guard stops. With `--base` it prints the per-reason delta (GUARD minus BASE) and lists the rows that moved
allow->ask, ask->allow, and the rows that ask under both with a different reason. Read-only: it runs `decide()`,
never `main()`, and edits no corpus.

    python3 -I benchmarks/guard-noise/report.py GUARD.py CORPUS.tsv [--base GUARD2.py] [--json]

The selftest is `scripts/tests/guard-noise-selftest.sh` (fake guards with 2 reasons: counts, delta, moved rows, a
changed-reason row, and two mutations of the tool that must go RED).

## Numbers

Base: origin/master's `_shared/hooks/destructive-guard.py` (388940f0). Guard: the stack tip, branch `p408v/guard-final`
(6c06b823 plus its working-tree changes, copied read-only). Corpus: that branch's
`_shared/hooks/tests/heldout-commands.tsv`: 1402 allow rows. Asks on allow rows: base 285 (20.3 %), tip 461 (32.9 %).
Moved: 177 allow->ask, 1 ask->allow, 221 rows ask under both with a different reason.

```
reason                                     base  guard  delta
comment-survives                              0    187   +187
unparsed-comment                            129      0   -129
unparsed-word                                 0     86    +86
unparsed-arith-var                           92     36    -56
unparsed-stdin-interpreter                    0     35    +35
unparsed-command-name                        33     55    +22
unparsed-continuation                         0     14    +14
unparsed-operator                            17      5    -12
found-redirect-overwrite                      0     11    +11
unparsed-option                               0      8     +8
unparsed-parenthesis                          7      1     -6
unparsed-dir-tar                              0      4     +4
found-perms-system                            0      3     +3
found-tee-overwrite                           0      3     +3
unparsed-heredoc-script                       0      3     +3
found-inplace-edit                            0      1     +1
found-mv-overwrite                            0      1     +1
unparsed-git-sub                              0      1     +1
unparsed-pid                                  0      1     +1
unparsed-quote                                6      5     -1
found-git-checkout-path                       1      1     +0
```

Reproduce:

    git show origin/master:_shared/hooks/destructive-guard.py > $S/master.py
    cp <p408v checkout>/_shared/hooks/destructive-guard.py $S/tip.py
    cp <p408v checkout>/_shared/hooks/tests/heldout-commands.tsv $S/held.tsv
    python3 -I benchmarks/guard-noise/report.py $S/tip.py $S/held.tsv --base $S/master.py

This is a measurement of noise on the held-out allow rows, not a pass/fail threshold; the tool asserts none.

## Ratchet

`ratchet.tsv` records the per-reason ask counts on the held-out allow rows (plus one `row` line per asking command, a
12-hex hash, so a failure can name the newly asking rows). Recorded from the stack guard
`git show a225f909:_shared/hooks/destructive-guard.py` on `a225f909:_shared/hooks/tests/heldout-commands.tsv`:
461 asks on the allow rows, 20 reasons.

    python3 -I benchmarks/guard-noise/report.py GUARD.py CORPUS.tsv --check benchmarks/guard-noise/ratchet.tsv
    python3 -I benchmarks/guard-noise/report.py GUARD.py CORPUS.tsv --record benchmarks/guard-noise/ratchet.tsv --reason "why"

`--check` FAILs (rc 1) when a reason's count rises above its recorded value, when a reason appears that is not recorded
(it names the reason and the newly asking rows), and when counts dropped but the ratchet was not lowered (stale).
`--record` rewrites the file and is refused (rc 2) without a non-empty `--reason`, stored as a `# reason:` line.

Status: the ratchet is NOT wired into a gate yet. It goes live when the guard stack (the p408 chain, a225f909 and its
ancestors) lands on master: that landing adds the `--check` call to the guard's probe with the stack's corpus. Until
then only the selftest (`scripts/tests/guard-noise-selftest.sh`) runs it.
