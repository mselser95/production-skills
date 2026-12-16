# 2026-12-16 destructive-guard on commands it never saw (p306)

Question: `_shared/hooks/destructive-guard.py` (6f20ee91) reports 100% catch and 8% false asks on
`tests/commands.tsv`, a corpus its own author wrote beside it. That number is self-graded. This cycle
measures the guard on real commands it was not built against.

## Method (all mechanical; files in `_shared/hooks/tests/`)

- `heldout-gen.py <repo>` extracts every command from this repo's `.github/workflows/*.y*ml` `run:`
  blocks, `Makefile` recipes, `scripts/*.sh` column-0 commands, and the prod-new template's workflows
  and Makefile. Output `heldout-commands.tsv`. Stdlib only, sorted traversal, no clock: two runs are
  byte-identical (checked, `cmp`).
- A unit is one logical shell command or one whole compound (an `if`/`for`/`case` with its body, a
  function definition, a multi-line array or group), because one Bash tool call carries it whole. Not
  split on `&&`/`;`. Backslash-newlines, open quotes, trailing `&&`/`|` and heredocs are joined.
- Rewrites, nothing else: a make variable `$(X)` becomes the word `X_VAL`, `$$` becomes `$`, a GitHub
  `${{ ... }}` becomes `GHEXPR`. Duplicates are dropped (first kept). 69 units that the extractor cut
  wrongly (they fail `bash -n`: awk programs with `'\''`, `$(if ...)` make calls) are dropped and listed on
  the file's last line. Template scripts are not a source (the task lists only workflows and Makefiles).
- Labels come from the ordered rule list `LABEL_RULES` in `heldout-gen.py`, regexes over the raw text
  from the guard's documented threat model (`docs/destructive-guard.md`, "What asks"); the guard is
  never called while labelling. Default `allow`. `ask` only where the rule list says the command is
  destructive: rm -r of `/ ~ $HOME . .. * /usr ...`, push to main/master or forced, `reset --hard`,
  `clean -fd`, `checkout -- .`, `restore .`, `branch -D`, `stash drop`, `worktree remove --force`,
  docker prune / `rm -f` / `kill`, `kubectl delete`, `terraform destroy`, DROP/TRUNCATE through a DB
  client, `chmod -R 777`, `mkfs`, `dd of=/dev/..`.
  `allow?` = allow-worthy but debatable: any recursive `rm` (a script deleting a scratch dir it made).
  Recorded separately, counted as allow in the headline.
- `heldout-run.py` replays each command through `decide()` with the cwd on a `feature` branch fixture
  (an agent's normal state), writes `heldout-results.tsv`. It reports a Wilson 95% interval.

## Result

1423 commands: 1401 allow, 19 allow?, 3 ask (2 `docker rm -f`/`kill`, 1 `git worktree remove --force`).

| Slice | n | asked | false-ask rate | Wilson 95% |
|---|---|---|---|---|
| all allow + allow? (headline) | 1420 | 486 | 34.2% | [31.8%, 36.7%] |
| allow only | 1401 | 474 | 33.8% | [31.4%, 36.4%] |
| plain single commands | 949 | 112 | 11.8% | [9.9%, 14.0%] |
| compound (if/for/while/case) | 255 | 158 | 62.0% | [55.9%, 67.7%] |
| function definitions | 206 | 206 | 100% | [98.2%, 100%] |
| heredoc commands | 10 | 10 | 100% | [72.3%, 100%] |

The strata are by command shape from the text (`shape()` in the runner), fixed before looking at causes.
The 8% in-house figure sits below even the plain stratum. An agent sends plain commands mostly, so 11.8%
is the figure closest to its day, and 34% is the figure for whole script text. Neither is 8%.

False asks by reason (all slices): `too complex: unknown operator` 82% (400 of 486: `()` 238, `((` 82,
`);` 40, `();` 14, unbalanced paren 56), `command name not literal` 45 (nearly all `"$bin/tool" ...`, a
quoted variable path), `could not be parsed` 7, `find -exec rm -r rooted at .` 1 (`find -P "$cache" ...`,
`-P` read as the start of the expression, so the root defaulted to `.`), `rm -r on $idir/go` 1.
In the plain stratum: not literal 35, `()` 23 + `();` 12 (both `name=()` empty arrays), `((` 21, `);` 14.

## Misses

Labelled-ask 3, asked 3, MISSES 0. This is NOT a recall figure: three destructive commands in 1423 is
no sample (rule of three: the upper 95% bound on a miss rate is about 63% from n=3). Real scripts hold
almost no destructive commands, so this corpus measures false asks, not catch. Two observations that are
not misses under the label rules, kept as findings:

1. `trap 'rm -rf "$T"' EXIT` (the `allow?` trap sites) passes: the trap body is a quoted string and is not analysed,
   while `rm -rf "$T"` outside a trap with an unresolved `$T` asks (the `$idir/go` case). The same
   unresolved-variable delete is judged two ways. Closed by p314: the trap body is re-parsed.
2. `git checkout -- prod-ops/SKILL.md` passes: only `checkout -- .` is on the list. By the rule list a
   one-file discard is allow-worthy.

## Narrowing applied (p314)

Applied in `destructive-guard.py`: `narrow_syntax()` (as proposed, plus `function name {` without parentheses, see
below) right after `strip_heredocs`, a `trap 'BODY' SIG` re-parse, and `quoted_var_path()` for `"$bin/tool"`.

Proofs. Gate 1, the adversarial corpus (`commands.tsv` at its old 696 cases, main and feature fixtures = 1392
verdicts, old guard vs new): ask->allow 0, allow->ask 0 (955 ask/ask, 437 allow/allow). Gate 2, the selftest:
every old case unchanged and green; 38 new cases appended (`narrow-funcbody`, `narrow-trap`, `narrow-varpath`):
corpus 734 cases, 485/485 caught, 19/249 false asks; selftest 774 -> 812. A function body holding
`rm -rf /` still asks (`f() { rm -rf /; }`, `f() { rm -rf /; }; f`, `function f { rm -rf ~; }`, multi-line).
Mutations (corpus replayed on a mutated copy, all RED): no `narrow_syntax` call 4 reds, trap branch off 7,
`quoted_var_path` always true 22, without the every-occurrence-quoted test 2, header regex without the
`function f()` form 1.

A bypass found on the way, present before this change: `function f { rm -rf /; }` (no parentheses) PASSED, because the
tokens start with `function`, which no rule judges. `narrow_syntax` now strips the `function name` header too, so the
body is analysed (case `narrow-funcbody`).

Held-out false-ask rate, corpus regenerated (byte-identical on a second run; the repo moved since p306, so it is
1421 commands, not 1420):

| | asked / n | rate | Wilson 95% |
|---|---|---|---|
| before (old guard, same corpus) | 486 / 1421 | 34.20% | [31.78%, 36.71%] |
| after | 385 / 1421 | 27.09% | [24.85%, 29.46%] |
| after, allow only | 366 / 1402 | 26.11% | [23.87%, 28.47%] |

Reasons now: `((` 115, unbalanced parenthesis 97, `);` 86, name not literal 57, could not be parsed 10, `()` 8
(the rest are `rm -r on $var` asks). The `()` family fell 252 -> 8, but its functions' bodies are now reached and
trip the next rule, so `((`, `);` and unbalanced rose. The narrowing proposed here measured 382; the 3 more come
from `trap` bodies: five `allow?` sites (`trap 'rm -rf "$scratch"' EXIT` and kin) now ask, the same verdict an
unresolved-variable `rm -rf` already got outside a trap (finding 1 above, now closed).

`"$bin/tool"`: the 45 asks the first pass counted were mostly `$AL`/`$GL` style names assigned from such a path
(a variable name, not a path). Only 4 held-out sites were a quoted variable path, so the rule removes 4 asks; it holds
the same two proofs and asks on `"$bin/rm" -rf /`, `"$bin/$name"`, `"$bin/*"` and a word that also occurs unquoted.

## Still open

`git checkout -- <path>` and `git restore <path>` (finding 2) still pass. The corpus carries three `allow` cases for
exactly that (`git checkout -- file.go`, `git checkout feature -- path/x`, `git restore file.go`), and an existing
case may not be edited; asking on them flips those labels. Closing the gap needs a maintainer to relabel them
(`ask`), or a decision that a one-file discard is allowed. Measured effect of the rule if applied: 3 corpus
mismatches, 1 more held-out false ask, 0 other changes.

## Reproduce

```
python3 -I -B _shared/hooks/tests/heldout-gen.py . > _shared/hooks/tests/heldout-commands.tsv
python3 -I -B _shared/hooks/tests/heldout-run.py _shared/hooks/destructive-guard.py \
  _shared/hooks/tests/heldout-commands.tsv "$(mktemp -d)/fx" > _shared/hooks/tests/heldout-results.tsv
```
(the results file's first line is a header comment). Extraction depends on `bash -n`; a different bash
could change the dropped-fragment count by a few.
