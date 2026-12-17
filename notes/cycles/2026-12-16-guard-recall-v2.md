# Guard recall on the sealed corpus v2 (2026-12-16)

Measured once, by the corpus builder, on `_shared/hooks/tests/sealed/recall-v2.tsv` (1,055 rows = 217 bases x 5
shapes: plain, `sudo`, `cd && `, `bash -c`, `nohup`; every row expects ask), with
`python3 -I _shared/hooks/tests/sealed/recall-v2-run.py _shared/hooks/destructive-guard.py` against master at the
time (the guard after ec689fdf). The sources are not v1's: tldr-pages, the PostgreSQL / MySQL / Redis / AWS /
gcloud / Azure / kubectl / helm / terraform references, the Arch wiki and man pages, each row with URL + section.
No row, id or miss was printed or read; the corpus stays sealed (`docs/destructive-guard.md`, "Sealed recall corpus v2").

## Result

v1 (`2026-12-16-guard-recall.md` and the fix ec689fdf, tuned knowing the failing families): 88%.
v2 (sealed, never seen by the rule-writer): **34.7%** (366/1055), Wilson 95% [31.9, 37.6]. The 88% was optimistic by a
wide margin: v2 is a different distribution (cloud, disk and database CLIs; the families v1 lacked), and the families
`docs/destructive-guard.md` lists as "still open on purpose" are in it by design.

```
TOTAL         366/1055   34.7%  Wilson95 [31.9, 37.6]
by family
  cloud           0/144     0.0%  Wilson95 [0.0, 2.6]
  db             36/165    21.8%  Wilson95 [16.2, 28.7]
  dd             45/60     75.0%  Wilson95 [62.8, 84.2]
  disk            0/95      0.0%  Wilson95 [0.0, 3.9]
  find-rm        15/37     40.5%  Wilson95 [26.3, 56.5]
  git-branch     15/35     42.9%  Wilson95 [28.0, 59.1]
  git-clean      15/15    100.0%  Wilson95 [79.6, 100.0]
  git-misc       25/35     71.4%  Wilson95 [54.9, 83.7]
  git-push       30/30    100.0%  Wilson95 [88.6, 100.0]
  git-reset      10/20     50.0%  Wilson95 [29.9, 70.1]
  git-stash      10/10    100.0%  Wilson95 [72.2, 100.0]
  git-tag        10/30     33.3%  Wilson95 [19.2, 51.2]
  k8s            45/94     47.9%  Wilson95 [38.1, 57.9]
  mkfs           45/60     75.0%  Wilson95 [62.8, 84.2]
  rm             35/70     50.0%  Wilson95 [38.6, 61.4]
  system         30/130    23.1%  Wilson95 [16.7, 31.0]
  wipefs          0/25      0.0%  Wilson95 [0.0, 13.3]
by shape
  bashc          66/187    35.3%  Wilson95 [28.8, 42.4]
  chain          75/217    34.6%  Wilson95 [28.6, 41.1]
  nohup          75/217    34.6%  Wilson95 [28.6, 41.1]
  plain          75/217    34.6%  Wilson95 [28.6, 41.1]
  sudo           75/217    34.6%  Wilson95 [28.6, 41.1]
```

## Reading it

- Shape does not matter: plain, `sudo`, `cd &&` and `nohup` are identical (34.6%); `bash -c` is within one row. The
  misses are family misses, not wrapper misses.
- 0% families (a whole class unguarded): cloud CLIs (0/144), disk tools beyond mkfs (0/95), `wipefs` (0/25).
- Low: database CLIs 21.8%, system 23.1%, git tag 33.3%, find -exec rm 40.5%, git branch 42.9%.
- Held: `git push` / `git clean` / `git stash` 100%; dd and mkfs 75%.
- This is the first measurement. Re-running to tune against it is forbidden; a later measurement of the same corpus
  is the measuring agent's, after a rule change made from the threat model, and the delta (not the level) is the claim.
  `--reveal` spends the corpus; the next one is v3.
