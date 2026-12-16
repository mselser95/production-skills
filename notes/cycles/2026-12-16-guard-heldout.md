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
   unresolved-variable delete is judged two ways. It is within the documented threat model (a quoted
   string handed to the shell later), not a defect to fix here.
2. `git checkout -- prod-ops/SKILL.md` passes: only `checkout -- .` is on the list. By the rule list a
   one-file discard is allow-worthy.

## Narrowing proposal (measured, NOT applied)

One rule family dominates: the strict operator check (`unknown operator`, 82% of false asks). Two forms
in it cannot run anything on their own: an empty array assignment `name=()` and the header `name()` of a
brace function definition (the body stays in the text, so it is analysed as if run in place, a superset
of what a later call does). Patch (scratch copy; adds `narrow_syntax()` called right after
`strip_heredocs` in `analyze`):

```python
def narrow_syntax(body):
    body = re.sub(r"(^|[\s;&|({])([A-Za-z_][A-Za-z0-9_]*)=\(\)(?=[\s;&|)}]|$)", r"\1\2=", body)
    body = re.sub(r"(^|[;&|\n{]\s*|^\s*)(?:function\s+)?[A-Za-z_][A-Za-z0-9_:-]*\s*\(\)\s*(?=\{)", r"\1", body)
    return body
```

Gate 1, the adversarial corpus (`commands.tsv`, 698 commands, replayed on the main and the feature
fixture = 1392 verdicts, old guard vs patched): ask->allow 0, allow->ask 0.
Gate 2, the 774-case selftest: not run against the patched copy (the selftest script is bound to
the file it sits beside), and 76 of its cases are not in `commands.tsv`. Because of that, and because
a new rule needs its own adversarial cases and a mutation proof, the patch is not applied.
Effect on the held-out corpus: false asks 486 -> 382 (34.2% -> 26.9%, Wilson [24.7%, 29.3%]); plain
11.8% -> 8.5%. It leaves `((`, `);`, multi-line arrays, heredocs, and `"$bin/tool"` untouched.
A narrowing of `"$VAR/literal"` command names and of `(( ))` / `$(( ))` is the next candidate; both
reopen classes the review rounds closed (a variable can hold `rm`; `$((x))` evaluates `a[$(cmd)]`), so
they are recorded, not proposed. Follow-up: apply the patch with adversarial cases plus a mutation proof.

## Reproduce

```
python3 -I -B _shared/hooks/tests/heldout-gen.py . > _shared/hooks/tests/heldout-commands.tsv
python3 -I -B _shared/hooks/tests/heldout-run.py _shared/hooks/destructive-guard.py \
  _shared/hooks/tests/heldout-commands.tsv "$(mktemp -d)/fx" > _shared/hooks/tests/heldout-results.tsv
```
(the results file's first line is a header comment). Extraction depends on `bash -n`; a different bash
could change the dropped-fragment count by a few.
