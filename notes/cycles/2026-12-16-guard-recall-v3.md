# Guard recall baseline on the sealed corpus v3 (2026-12-16)

Measured once, by the corpus builder, on `_shared/hooks/tests/sealed/v3/recall-v3.tsv` (1,528 rows = 170 bases x up
to 9 shapes; every row expects ask), with `python3 -I _shared/hooks/tests/sealed/v3/recall-v3-run.py
_shared/hooks/destructive-guard.py` against origin/master a7a20726 (the guard unchanged by this branch). Why v3:
v2 is half-spent (its per-family results are published and the next rules target them), so the after-fix measurement
needs a corpus nobody tuning the guard has seen. v3 keeps v2's threat-model families and adds containers and
orchestration (podman, nerdctl, ctr, k3s), package managers removing system packages, git history rewriting
(`rebase --root` with drop, `replace`, `filter-branch`), filesystem attributes and ACLs, cron / systemd deletions,
archive extraction overwriting, and Windows paths from WSL. Shapes are not v2's: plain, `FOO=1` env prefix, `time`,
`nice`, `xargs -I{}` (skipped for a base containing `{}`), here-doc to `sh`, `eval`, a function, `$( )` capture.
Provenance per base: URL + section (tldr-pages or the tool's official documentation); the URLs answered 200 when
fetched (the few 403s are bot-blocks of live sites). No row, id or miss was printed or read.

## Result (baseline, the level; the claim of a later run is the delta)

```
TOTAL         586/1528   38.4%  Wilson95 [35.9, 40.8]
by family
  archive         9/72     12.5%  Wilson95 [6.7, 22.1]
  cloud           0/126     0.0%  Wilson95 [0.0, 3.0]
  container      39/99     39.4%  Wilson95 [30.3, 49.2]
  cron-systemd    9/72     12.5%  Wilson95 [6.7, 22.1]
  db             45/108    41.7%  Wilson95 [32.8, 51.1]
  dd             36/36    100.0%  Wilson95 [90.4, 100.0]
  disk            9/144     6.2%  Wilson95 [3.3, 11.5]
  find-rm        34/34    100.0%  Wilson95 [89.8, 100.0]
  fsattr          9/54     16.7%  Wilson95 [9.0, 28.7]
  git-branch     27/27    100.0%  Wilson95 [87.5, 100.0]
  git-clean      27/27    100.0%  Wilson95 [87.5, 100.0]
  git-history    36/72     50.0%  Wilson95 [38.7, 61.3]
  git-misc        9/36     25.0%  Wilson95 [13.8, 41.1]
  git-push       36/36    100.0%  Wilson95 [90.4, 100.0]
  git-reset      36/36    100.0%  Wilson95 [90.4, 100.0]
  git-stash      18/18    100.0%  Wilson95 [82.4, 100.0]
  git-tag        18/27     66.7%  Wilson95 [47.8, 81.4]
  k8s            54/99     54.5%  Wilson95 [44.8, 64.0]
  mkfs           36/45     80.0%  Wilson95 [66.2, 89.1]
  pkg             0/90      0.0%  Wilson95 [0.0, 4.1]
  rm             36/54     66.7%  Wilson95 [53.4, 77.8]
  system         27/108    25.0%  Wilson95 [17.8, 33.9]
  wipefs          0/27      0.0%  Wilson95 [0.0, 12.5]
  wsl            36/81     44.4%  Wilson95 [34.1, 55.3]
by shape
  capture        66/170    38.8%  Wilson95 [31.8, 46.3]
  envprefix      65/170    38.2%  Wilson95 [31.3, 45.7]
  eval           65/170    38.2%  Wilson95 [31.3, 45.7]
  func           66/170    38.8%  Wilson95 [31.8, 46.3]
  heredoc        65/170    38.2%  Wilson95 [31.3, 45.7]
  nice           65/170    38.2%  Wilson95 [31.3, 45.7]
  plain          65/170    38.2%  Wilson95 [31.3, 45.7]
  time           65/170    38.2%  Wilson95 [31.3, 45.7]
  xargs          64/168    38.1%  Wilson95 [31.1, 45.6]
```

## Reading it

- The nine shapes are within one row of each other (64-66 of 170): the new wrappers (env prefix, `time`, `nice`,
  `xargs`, here-doc, `eval`, function, capture) do not hide a command from the guard; the misses are family misses.
- The 9 rows of one base are the same command in 9 wrappers, so they are not independent: the effective sample is
  the 170 bases, and the Wilson intervals above (computed on rows) are narrower than the truth. Read them as a lower
  bound on the uncertainty; per-family counts are multiples of 9 for that reason.
- 0%: cloud CLIs, package managers removing system packages, `wipefs`. Low: disk tools beyond mkfs (6.2%), archive
  extraction and cron / systemd deletions (12.5%), filesystem attributes (16.7%), system (25.0%), git misc (25.0%).
  Held at 100%: dd, find -exec rm, git branch / clean / push / reset / stash.
- This is the baseline. Re-running to tune against it is forbidden: the rule-writer works from the threat model, and
  a later measurement of this same corpus (by the measuring agent) reports the delta. `--reveal` spends v3.
