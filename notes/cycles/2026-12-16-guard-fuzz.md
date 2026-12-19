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

Run: `python3 -I _shared/hooks/tests/guard-fuzz.py --seed 1 --n 4000` (deterministic for a given
commit of the generator: row i depends on seed, i AND the grammar's shape lists). Adding or reordering a shape, core or
wrapper option changes the seed-to-command mapping, so reproducing an old seed's rows needs the commit it ran on (`git
log` this file's tools), not just the seed.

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

## Round 3: program families beyond rm / git (p352)

The destructive check of `shell-diff.py` used to judge only rm, git, docker, find, chmod and a few more, so a fuzz row
for `wipefs`, `iptables`, `userdel`, `dd`, `mkfs`, `kubectl delete`, `aws s3 rm`, `psql -c 'DROP ...'`,
`systemctl stop`, `crontab -r` was INERT: a real shell could run it while the guard allowed it and nothing noticed.

- `family-oracle.py` is the independent oracle (never imports the guard): per family, the destructive argv by the rule spec
  (p370, rows S1-S44) and the programs' own references. Options parse getopt-style (`crontab -ur bob` is user "r", not -r).
  It is authoritative for the programs it owns; the sandbox has a recording stub for each (`FO.ALL_PROGRAMS`).
- The sandbox selftest proves, per program, that the bare name reaches the stub, that a decoy that exits 77 cannot start by absolute
  path, `PATH=`, `./name` or `env PATH=` (126/127, never 77), and that `command -p dd` reaches no real dd. A shell BUILTIN (`kill`) is
  invisible to the stubs: its cores go through `env kill`.
- `guard-fuzz.py` draws a family core 80% of the time (30 families, FAMILY_CORES). Its selftest runs every core bare under every
  shell with an allow-all guard (must be a finding of THAT family), and with a deny-all guard (none).
- Families `pkg` and `storage` are in the spec but not (yet) guard rules: reported apart.

Measured (seeds 14 and 15, n=4000 each, master 388940f0 vs p346 aa5e01b8; a bypass = the guard allowed it and a real shell ran a
destructive stub of that family; master/p346 summed over the two seeds):
aws 77/0, az 77/0, gcloud 83/0, gsutil 89/0, blkdiscard 82/0, crontab 92/0, dd 46/0, diskutil 74/3, dropdb 84/2, firewall 77/6,
gitref 68/0, helm 94/0, kill 110/0, kubectl 46/3, mkfs 56/0, mv 80/0, nosql 98/0, partition 86/0, pulumi 74/0, sql 36/1, systemctl 73/0,
userdel 86/0, wipefs 77/0; spec-only: pkg 94/13, storage 89/4. shell-diff corpora: p346 0 bypass in all four; master recall 226 and
cases 3 (families aws, dd, dropdb, gitref, helm, sql, wipefs). The p346 bypasses are in `fuzz-findings.tsv` rows P14-/P15-: an
`$()` / `${E}` splice inside the VERB of oc, diskutil, mysqladmin; `nft delete table` (guard has flush only); `pg_restore --clean -db`.

## Round 4: two shape families a human review found and the fuzzer had not (p352)

Two real bypasses came from human review, not from this fuzzer: (a) `env -S'rm -rf /etc/x' command -v foo` (a split-string
payload followed by a lookup shortcut) and (b) `echo rm | xargs -I command command -v -rf /etc/x` / `... -I env env /etc/x -rf` (an
xargs replace string equal to a wrapper name, so stdin supplies the program). The generator had neither shape: `wopt` put wrapper
options before a plain core, never a payload before a shortcut, and `xargs -I {}` never collided with a wrapper name.

- `wpay` (`Gen.shape`): `env -S<payload>` / `-S <payload>` / `--split-string[=]` / `-iS` / `-u HOME -S` / `--sp`, then a shortcut
  (`command -v/-V foo`, `command -v`, `type foo`, `type -a`, `hash foo`, `hash`, `builtin type foo`). Found hole (a).
- `xrepl`: `echo|printf|echo |&  PROG | xargs -I R|-IR|-iR|--replace[=R]|-i|--replace R <rm opts> ARGS` with R in command, env,
  exec, builtin, nohup, time, sudo, type, eval, timeout, nice, xargs, R, {}. Found hole (b). (`hash` is not an R: shell-diff refuses
  any `hash -...` row.)
- shell-diff stub: the `xargs` stub now reads one stdin line and substitutes it into every initial argument (command name
  included) for `-I R`, `-iR`, `-i`, `--replace[=R]`; an empty stdin keeps the old run-once behaviour. WRAPPER_ROWS gained 4 env -S
  + shortcut rows and 7 xargs rows asserting the recorded program is the stdin-supplied one; `--wrap-mutation xargs-no-repl` turns
  them RED. guard-fuzz selftest: the generator must draw both kinds in 600 rows and 30 forms of each, under every shell, must make
  a real shell run the destructive stub; `--mutate noshapes` turns that RED.
- `--shapes-only`: every row is one of the two shapes around a plain core (cheap targeted probe; the default mix draws them rarely).

Measured (seed 352, bypass = guard allowed it and a real shell ran a destructive stub):
- p346b c88c6303 (before the p346d fix), `--shapes-only` n=300: 57 bypasses, minimised rows include `env -S'dd of=/' command -v`
  (hole a) and `echo mv|xargs -itime time /` (hole b family).
- p346b 775c38d5 (p346d fixed (a); `command -v foo`, `type`, `hash` after `env -S` ask), `--shapes-only` n=600: 86 bypasses, all xargs
  replace-string rows (hole b: `echo dd|xargs -Iexec exec of=/`, `echo ufw | xargs -I env env reset`); 0 env -S rows. Default mix
  n=1500: 2 (one is `echo dd|xargs -Inohup nohup of=/`).
- p346b 84ba2342 (p346e): the three reported commands are asked; not fuzzed.
- origin/master guard (default mix n=1500): 475 bypasses (mostly programs the p346 line added rules for); not shape-specific.
