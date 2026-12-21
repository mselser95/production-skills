# guard-latency

The destructive-command guard (`_shared/hooks/destructive-guard.py`) runs on every Bash tool call, so its
latency is user-visible. `measure.py` measures it:

```
python3 -I benchmarks/guard-latency/measure.py PATH/TO/destructive-guard.py [--repeats N] [--json] [--no-cold]
```

- The guard is imported ONCE, in process, from the path argument, so any revision can be measured
  (`git show <rev>:_shared/hooks/destructive-guard.py > scratch.py`).
- Each command of the four corpora (`_shared/hooks/tests/{commands,heldout-commands,recall-heldout,shell-diff-cases}.tsv`)
  is timed with `decide(command, cwd)` over N repeats (default 5); the report has p50/p95/p99/max per corpus
  (nearest rank over every sample) and the 10 slowest commands (worst repeat).
- The cold figure is the wall time of ONE fresh `python3 -I guard.py` invocation fed the hook's stdin JSON
  (interpreter start + import + analysis + exit), measured separately, once.
- `scripts/tests/guard-latency-selftest.sh` checks the tool (sample counts, ordering, a real timing), never a
  threshold: timings are host-dependent and nothing here gates on them.

## Results (10 repeats, 78 520 samples per guard, milliseconds)

Host: macOS, shared by about 10 agents, `uptime` load averages 10.2 / 7.3 / 7.2 (1 / 5 / 15 min) at both runs.
Rows are comparable with each other (same host, same minutes), not with another host.

| guard | corpus | p50 | p95 | p99 | max |
|---|---|---|---|---|---|
| origin/master (388940f0) | commands.tsv | 0.036 | 0.159 | 6.106 | 22.398 |
| origin/master (388940f0) | heldout-commands.tsv | 0.062 | 0.392 | 0.904 | 5.023 |
| origin/master (388940f0) | recall-heldout.tsv | 0.058 | 0.103 | 0.356 | 2.045 |
| origin/master (388940f0) | shell-diff-cases.tsv | 0.033 | 0.059 | 0.280 | 0.410 |
| origin/master (388940f0) | ALL | 0.056 | 0.164 | 0.499 | 22.398 |
| 3380e78e | commands.tsv | 0.189 | 0.816 | 8.373 | 94.406 |
| 3380e78e | heldout-commands.tsv | 0.406 | 3.140 | 7.484 | 31.943 |
| 3380e78e | recall-heldout.tsv | 0.309 | 0.533 | 0.937 | 4.665 |
| 3380e78e | shell-diff-cases.tsv | 0.198 | 0.309 | 0.566 | 0.696 |
| 3380e78e | ALL | 0.305 | 0.969 | 3.639 | 94.406 |

Cold single invocation (`python3 -I`, hook stdin JSON, same load): origin/master 35.2 ms, 3380e78e 94.5 ms.

Slowest commands on origin/master are the ones that shell out to `git` (a `git push` behind `sudo`/`cd`,
a `find -exec` rooted at a repo); the pure-parse commands are tens of microseconds. The single `max`
outliers (22 ms, 94 ms) are one-off samples under host load, not a stable tail: use p95/p99.

## Work-count ratchet (no wall clock): `counts.py`

`measure.py` reports wall-clock numbers and asserts nothing, because a loaded host flakes any threshold. `counts.py` is the
regression gate: it runs `decide()` over the same four corpora under `sys.setprofile` and counts WORK per row, the
guard-file Python calls plus the regex calls the guard makes (the tokenizer's inner loop). The count does not depend
on host speed or load (the hash seed is pinned by a re-exec, the guard's own time budget lifted), so an
artificially quadratic loop raises it and nothing else does.

    python3 -I benchmarks/guard-latency/counts.py GUARD.py [--tests-dir DIR] [--json]
    python3 -I benchmarks/guard-latency/counts.py GUARD.py --check benchmarks/guard-latency/counts.tsv
    python3 -I benchmarks/guard-latency/counts.py GUARD.py --record benchmarks/guard-latency/counts.tsv --reason "why"

`counts.tsv` holds the corpus size, the TOTAL over all rows and the WORST row (count and row id). `--check` fails on a
rise and on a stale (lowered) value, like `benchmarks/guard-noise/report.py`; lowering or raising is a `--record --reason`.
A different Python minor can move the counts (re module internals): re-record there. Baseline at guard tip e717173e:
8643 rows, total 4504225, worst 35876. Selftest: `scripts/tests/guard-latency-counts-selftest.sh`.
