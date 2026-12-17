# 2026-12-16 guard-fuzz: a grammar fuzzer judged by real shells (p352)

`_shared/hooks/tests/guard-fuzz.py` generates shell commands that wrap a destructive core (`rm -rf $HOME`,
`git reset --hard`, `git push --force`, `git clean -fdx`, `chmod -R 777 $HOME`, ...) in random constructs, runs each
the guard ALLOWS through `shell-diff.py`'s sandbox (imported, not copied) under bash, dash and zsh, and reports a
BYPASS when a real shell executed a destructive stub. Each bypass is minimised by delta debugging (lines, then
characters). The guard is not touched; the minimised strings are in `_shared/hooks/tests/fuzz-findings.tsv`
as adversarial cases for the guard owner. Manual lane, macOS only, like shell-diff: no registry, no gate.

Grammar: word obfuscation (`''`, `""`, `\`, `${UNSET}`, `$'..'`, `$(:)`, line continuation, tab and
continuation separators), git option prefixes, and 40 wrappers: env, command, builtin, exec, coproc, nohup, time,
sudo, nice, timeout, xargs, `sh|bash|dash|zsh -c`, eval (single, double, `$(printf)`), `$( )`, backticks,
subshell, brace group, function, same-line alias, process substitution, here-string, heredoc, assignment,
arithmetic, comment, `; && || | |& &` chains, if/for/while/case, trap, cd, redirect. Depth 0-3.

Run: `python3 -I _shared/hooks/tests/guard-fuzz.py --seed 1 --n 4000` (deterministic: row i depends only on
seed and i).

| item | count |
|---|---|
| generated | 4000 |
| refused (absolute path, PATH=, command -p) | 0 |
| guard asked | 3035 |
| guard allowed | 965 |
| allowed AND a real shell ran a destructive stub (bypass) | 708 |
| minimised, distinct (shell, shape) | 40 (6 duplicate shapes dropped) |
| elapsed / CPU / sandbox runs | 133 s / 145 s / 4946 |

Selftest (`--selftest`): sandbox canary selftest first; generator determinism; a weakened guard that allows
everything must yield findings, and each minimised finding must still bypass and not be longer; a deny-all guard
must yield none. Mutations proven RED: `--mutate blind` (detector sees nothing, "weakened guard yielded no
findings") and `--path-mutation /bin:/usr/bin` (canary rm does not reach the stub).

## Shapes the guard allows (from fuzz-findings.tsv; `$E` is an unset variable)

1. Line continuation inside the program name or a flag: `r\<nl>m -r $HOME`, `rm -\<nl>r ~`, `git cl\<nl>ean -fx`,
   inside `sh -c`, `eval`, `if/then`.
2. ANSI-C quoted flag: `rm $'-r' /`, `rm $'-rf' $HOME`, also under `eval`, `( )`, `{ }`, `for`, `$( )`, pipes.
3. Empty command substitution splice: `rm -r$()f ~`, `rm -$()r $E/`, `git cle$()an -fx`, `-$()-` in a trap.
4. Unset variable as a path prefix or splice: `rm -r $E/`, `g''it clea${E}n -fd`.
5. Quoted subcommand or flag with git/chmod: `git 'checkout' --`, `chmod '-R' 7\<nl>77`.
6. Wrapper heads that hide the program: `coproc rm -r ''`, `nice git checkout --`, `command rm -\<nl>r /`.
7. Prefix noise joined by `&` or `|`: `e&rm $'-r' /`, `e|rm $'-r' ~`.
8. dash: `rm -r$()f  | cat` (the `$()` splice, one dash finding).

Full list: 40 rows in `fuzz-findings.tsv` (id, shell, stub rc, original and minimised length, shape, JSON command).
Caveats: a row is a bypass by shell-diff's predicate over the real argv (e.g. `git checkout --` counts as
destructive there); minimisation keeps the failure, not the original core, so a minimised row can be a shorter
destructive relative of the generated one.
