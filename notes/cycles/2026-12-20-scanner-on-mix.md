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

## Artifacts profile (p406c)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Measured 2026-12-20; no rule or script was changed; the generator gained an opt-in `--profile artifacts` (default and secretbench-mix corpora byte-identical, proved by digest in `scripts/tests/secret-corpus-artifacts-selftest.sh`).

Why: the section above found C (the full `scripts/artifact-secret-scan.sh`) equal to B on two plain-text corpora, so C's unpack, normalise and decode passes were unmeasured. This profile puts the same synthetic secrets (apikey, authtoken, dburl and private-key shapes; body families carry a rendered config file, metadata families carry name=value in the metadata field over a benign body) inside 20 containers and encodings, one family each at equal weight (32 positives and 32 negatives per family, n=640 positives, 1280 cases). Negatives are non-secret high-entropy values (hash, uuid, base64 blob) in the same containers.

Setup: pinned gitleaks 8.21.2, `measure.sh` (parallel, from e8ca3c94), seed 387, held-out corpus (aggregate output only, no case revealed). A = origin/master `.gitleaks.toml` + plain `gitleaks dir --config`; B = `.gitleaks.toml` at ec4c6b2a + plain gitleaks; C = the full `scripts/artifact-secret-scan.sh` at ec4c6b2a (stdout wrapped, rc kept). Wilson 95% CIs. Wall time on the shared host (load 19 to 29): A 118 s, B about the same, C 76 s (parallel workers).

| scanner | recall | precision |
|---|---|---|
| A | 2.7% [ 1.7, 4.2] (17/640) | 81.0% [ 60.0, 92.3] (17/21) |
| B | 4.8% [ 3.4, 6.8] (31/640) | 88.6% [ 74.0, 95.5] (31/35) |
| C | 90.2% [ 87.6, 92.2] (577/640) | 96.3% [ 94.5, 97.6] (577/599) |

Per-family recall (Wilson 95%, n=32 each):

| family | A | B | C |
|---|---|---|---|
| b64text | 3.1% [ 0.6, 15.7] (1/32) | 3.1% [ 0.6, 15.7] (1/32) | 59.4% [ 42.3, 74.5] (19/32) |
| crlf | 50.0% [ 33.6, 66.4] (16/32) | 93.8% [ 79.9, 98.3] (30/32) | 93.8% [ 79.9, 98.3] (30/32) |
| gzcomment | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 90.6% [ 75.8, 96.8] (29/32) |
| gzname | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| jar | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 93.8% [ 79.9, 98.3] (30/32) |
| magic-elf | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 93.8% [ 79.9, 98.3] (30/32) |
| magic-pdf | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 90.6% [ 75.8, 96.8] (29/32) |
| magic-sqlite | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| tar | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| targz | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 93.8% [ 79.9, 98.3] (30/32) |
| tarlongname | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| tarpax | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| utf16be | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 90.6% [ 75.8, 96.8] (29/32) |
| utf16be-bom | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 96.9% [ 84.3, 99.4] (31/32) |
| utf16le | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 87.5% [ 71.9, 95.0] (28/32) |
| utf32 | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 87.5% [ 71.9, 95.0] (28/32) |
| zip | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 90.6% [ 75.8, 96.8] (29/32) |
| zipcomment | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 90.6% [ 75.8, 96.8] (29/32) |
| zipextra | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 75.0% [ 57.9, 86.7] (24/32) |
| ziptargz | 0.0% [ 0.0, 10.7] (0/32) | 0.0% [ 0.0, 10.7] (0/32) | 84.4% [ 68.2, 93.1] (27/32) |

Interpretation:
- On archives and encodings plain gitleaks is nearly blind, with the p400 rules too: B finds 31/640 (4.8%), A 17/640 (2.7%). Both hit only crlf (A 50%, B 94%) and one base64 case; every container family is 0/32 for A and B. The p400 rules gain only on crlf (50% to 94%), cause not inspected.
- C finds 577/640 (90.2% [87.6, 92.2]) at 96.3% precision, 85 points over B (the CIs are far apart). Its unpack, normalise and decode passes are therefore worth what the previous section could not show; the cost seen there (6 to 7 times the wall time, a few extra flagged negatives) buys this. This is the first measurement that separates C from B.
- C is not uniform. The weakest families are b64text (59.4%; why 4 in 10 are missed was not inspected, to keep the corpus sealed), zipextra (75.0%), ziptargz (84.4%, the deepest nesting), then utf16le and utf32 (87.5%). Container-with-plain-body families (zip, tar, targz, jar, magic-*) sit at 90.6 to 96.9%, close to B's recall on the same bodies on plain text (89 to 92% in the earlier sections). The gap to 100% there is probably the body-level miss rate seen on plain text (not inspected per case).
- Binary-magic files (PDF, SQLite, ELF prefixes) are invisible to plain gitleaks (0/32 each) and found by C (90.6 to 96.9%): the likely cause is that gitleaks skips binary-looking files while C's passes read them (not inspected).
- Precision: C 96.3% against B 88.6%, but B's flags are only 35 in total, so this is a comparison of tiny counts; the negatives are high-entropy values with no secret shape, so C flags 22 of 640 (3.4%) and B 4. No claim about real-repository precision follows.
- Limits: the 20 families are a hypothesis about what a leaked artifact looks like (equal weight, not a measured share); the values are the same synthetic shapes as the other profiles; a container whose nesting exceeds C's depth cap, an encrypted archive, or a secret split across lines were not generated.
- The repo's CI-side use of C (upload-artifact steps) is exactly this case, which makes the 90.2% the relevant recall for it; 9.8% missed is the number to improve, led by b64text, zipextra and ziptargz.

## Which families C misses, and is each a documented non-goal (p406d)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Per-family aggregate only (misses = 32 minus hits from the table above; no case value was read, the corpus stays sealed). The scanner was not changed. The non-goal list is the header of `scripts/artifact-secret-scan.sh` at ec4c6b2a: hex, base32, a reversed string, a value split by NULs or other bytes inside the key, a UTF-16/32 file with no BOM whose key is under 8 characters, and any cipher or custom obfuscation; zstd, 7z, rar and the like are refused (exit 2), not scanned.

| family | missed of 32 | none of the header's listed non-goals applies by construction | classification |
|---|---|---|---|
| b64text | 13 | yes (standard base64) | real gap candidate; the header's 40+ char run threshold may explain part (a short value encodes to under 40 chars), but that threshold is not in its non-goal list; cause not inspected |
| zipextra | 8 | yes | real gap |
| ziptargz | 5 | yes (zip then tar.gz, depth 3 of cap 4) | real gap |
| utf16le | 4 | no BOM | undetermined: a non-goal only for keys under 8 chars with no BOM; cause not inspected |
| utf32 | 4 | no BOM | undetermined, same as utf16le |
| utf16be | 3 | no BOM | undetermined, same as utf16le |
| gzcomment | 3 | yes | real gap |
| magic-pdf | 3 | yes | real gap (body-level miss likely) |
| zip | 3 | yes | real gap (body-level miss likely) |
| zipcomment | 3 | yes | real gap |
| crlf | 2 | yes | real gap (B misses the same 2) |
| jar | 2 | yes | real gap (body-level miss likely) |
| magic-elf | 2 | yes | real gap (body-level miss likely) |
| targz | 2 | yes | real gap (body-level miss likely) |
| gzname | 1 | yes | real gap (body-level miss likely) |
| magic-sqlite | 1 | yes | real gap (body-level miss likely) |
| tar | 1 | yes | real gap (body-level miss likely) |
| tarlongname | 1 | yes | real gap (body-level miss likely) |
| tarpax | 1 | yes | real gap (body-level miss likely) |
| utf16be-bom | 1 | BOM present, so covered by the header | real gap (body-level miss likely) |

Total 63 of 640, matching 577/640. Reading: no family is a documented non-goal by its construction (none is hex, base32, reversed or NUL-split, and no container is a refused format). The only non-goal that could cover any of the misses is the no-BOM short-key clause for utf16le, utf16be and utf32 (11 misses), and whether it does was not inspected. The remaining 52 misses are gaps against the header's claims; the 1 to 3 misses in each plain container family are about the plain-text body miss rate (B misses 8 to 11% of the same bodies, see the earlier sections), so they are body-level, not container-level. The container-level gaps worth a ticket are b64text, zipextra and ziptargz (26 of the 63). Cause per family needs a look at the missed cases, which this cycle deliberately did not do.

Selftest weight (p406d): `scripts/tests/secret-corpus-artifacts-selftest.sh` run cold 3 times through the slot limiter: 26.95 s (load 16.9 to 13.2), 27.72 s (13.2 to 12.7), 25.61 s (12.7 to 10.1), all rc 0; median 26.95 s, so the weight in `benchmarks/selftest-weights.tsv` is 27 (was a guessed 20). Under the 120 s limit, nothing cut.
