# Scanners on the secretbench-mix corpus (p406b, measurement only)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Measured 2026-12-20; no rule or script was changed.

Setup: pinned gitleaks 8.21.2, `measure.sh` with `--jobs` default (from e8ca3c94), generator from 17e5694c, seed 387, n=480 positives, held-out corpus (aggregate output only, no case revealed).
Profiles: default (960 cases) and `HELDOUT_PROFILE=secretbench-mix` (1185 cases). Wilson 95% CIs.
Scanners: A = origin/master `.gitleaks.toml`, plain `gitleaks dir --config`; B = the p374/p400 `.gitleaks.toml` at e658acec, plain gitleaks; C = the full `scripts/artifact-secret-scan.sh` at e658acec (stdout discarded by a wrapper, rc kept; its "N file(s) clean" line would otherwise fail measure.sh closed).

| scanner | profile | recall | precision |
|---|---|---|---|
| A | default | 76.7% [72.7, 80.2] (368/480) | 79.5% [75.6, 82.9] (368/463) |
| A | secretbench-mix | 84.6% [81.1, 87.5] (406/480) | 78.1% [74.3, 81.4] (406/520) |
| B | default | 92.5% [89.8, 94.5] (444/480) | 81.3% [77.8, 84.4] (444/546) |
| B | secretbench-mix | 89.4% [86.3, 91.8] (429/480) | 78.9% [75.2, 82.1] (429/544) |
| C | default | 92.5% [89.8, 94.5] (444/480) | 80.7% [77.2, 83.8] (444/550) |
| C | secretbench-mix | 89.4% [86.3, 91.8] (429/480) | 78.1% [74.5, 81.4] (429/549) |

Per-family, secretbench-mix (recall / precision, Wilson 95%):

| family | A recall | B recall | C recall | A prec | B prec | C prec |
|---|---|---|---|---|---|---|
| apikey | 89.6% [83.5, 93.6] (129/144) | 91.7% [86.0, 95.2] (132/144) | 91.7% [86.0, 95.2] (132/144) | 95.6% (129/135) | 95.7% (132/138) | 92.3% (132/143) |
| authtoken | 71.9% [63.1, 79.4] (82/114) | 81.6% [73.5, 87.6] (93/114) | 81.6% [73.5, 87.6] (93/114) | 96.5% (82/85) | 96.9% (93/96) | 96.9% (93/96) |
| dburl | 0.0% [0.0, 43.4] (0/5) | 100.0% [56.6, 100.0] (5/5) | 100.0% [56.6, 100.0] (5/5) | n/a (0) | 83.3% (5/6) | 83.3% (5/6) |
| generic | 90.9% [62.3, 98.4] (10/11) | 90.9% [62.3, 98.4] (10/11) | 90.9% [62.3, 98.4] (10/11) | 90.9% (10/11) | 90.9% (10/11) | 90.9% (10/11) |
| other | 5.9% [1.0, 27.0] (1/17) | 5.9% [1.0, 27.0] (1/17) | 5.9% [1.0, 27.0] (1/17) | 7.7% (1/13) | 7.7% (1/13) | 7.7% (1/13) |
| password | 0.0% [0.0, 43.4] (0/5) | 80.0% [37.6, 96.4] (4/5) | 80.0% [37.6, 96.4] (4/5) | n/a (0) | 100.0% (4/4) | 100.0% (4/4) |
| pem | 100.0% [98.0, 100.0] (184/184) | 100.0% [98.0, 100.0] (184/184) | 100.0% [98.0, 100.0] (184/184) | 66.7% (184/276) | 66.7% (184/276) | 66.7% (184/276) |

Runs (wall seconds, host 16 cores, 1-minute load average at the end of the run; shared host): A default 8 s (load 6.5), A mix 11 s (7.7), B default 9 s (8.7), B mix 12 s (9.1), C default 52 s (18.3), C mix 86 s (33.4). C is slower because it copies, shadows and decodes per case; the load figures are not budget evidence.

Interpretation:
- On the real mix the p374/p400 rules add 4.8 points of recall over master (84.6% to 89.4%; the CIs touch at 87.5/86.3), carried by authtoken (+9.7 points), dburl (0 to 5/5) and password (0 to 4/5), the last two on 5 positives each and so with wide CIs. Their gain is smaller than on the default profile (76.7% to 92.5%) because the mix has few dburl and password cases (5 each, against 34 each) and the default profile over-weights them.
- C equals B in recall on both profiles to the case: the unpack, normalise and decode passes and the env-dump grep find nothing extra here, because this corpus is plain text. They only cost precision (apikey 95.7% to 92.3% on the mix, 5 extra flagged negatives overall) and about 6 to 7 times the wall time. Their value is in encoded artifacts the corpus does not contain; this measurement says nothing for or against it there.
- The remaining misses on the mix are the `other` family (1/17 for every scanner, no rule targets it), authtoken (about 18% missed) and apikey (about 8% missed).
- Precision stays near 78 to 79% in every row. It is capped by the pem family (66.7%: 92 negatives are flagged, the decoy shapes of that family are flagged by the gitleaks default pem rule; which shapes was not inspected, to keep the corpus sealed). Basak et al. (ESEM 2023), as cited in the dispatch, report 46% for real-world detector precision. Synthetic negatives are easier: they are generated from a fixed set of decoy shapes with random values, so a tool that fires on one shape fires on all its instances, they contain no tests, docs, lockfiles or hashes at the volume of real repositories, and our measure treats a negative as a case-level flag, not a per-finding judgement. The 46% is therefore not reproduced here and should not be read as a target we meet.
