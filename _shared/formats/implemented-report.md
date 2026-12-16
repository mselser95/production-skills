# Format: IMPLEMENTED report

The evidence summary `prod-implement` hands back. Produced as the final
message of an implement run (`prod-implement/SKILL.md:135-150`); read by
`prod-review`, which "recomputes obligations from the diff" and compares
(`prod-implement/SKILL.md:157-159`). `prod-review/SKILL.md:33-37` does not
name this block in its Input list: the consumer link is stated only on the
producer's side.

## Block (the final message ends with exactly this)

```
IMPLEMENTED
task: <id> — <summary>
branch: <name>
files: <changed>
tests: <n derived / n candidate, headers verified>
gates: <each required gate: green + run reference>
signals: <coverage on changed lines, surviving mutants if surfaced>
deviations: none | <anything done differently from the plan, and why>
```

Source: `prod-implement/SKILL.md:140-150`.

## Rules

- Every value in `gates:` and `signals:` is COPIED from the output of the
  commands in `required_evidence.gates` / `PROD_PRESUBMIT_CMD`, with the run
  reference that produced it (`prod-implement/SKILL.md:152-153`).
- A signal those commands do not produce is written
  `not produced by the configured gates`, never estimated and never omitted
  (`prod-implement/SKILL.md:153-156`).
- `deviations` is load-bearing: an undeclared deviation becomes a DIVERGENCE
  blocker in `prod-review` (`prod-implement/SKILL.md:157-159`; the finding
  shape is `findings.md`).
- `tests:` counts follow `test-provenance.md` (`derived` / `candidate`).
- On a task that cannot be done the skill emits `BAIL`, not this block
  (`prod-implement/SKILL.md:39`, `54`, `62`, `67`, and RULE NO-INVENTED-MECHANISM, `161-166`).
