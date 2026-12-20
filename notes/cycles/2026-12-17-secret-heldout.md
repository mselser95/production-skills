# Held-out secret corpus: generator and first aggregate numbers (2026-12-17)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Measurement note. The generator is `benchmarks/secret-heldout/gen.py`; the numbers below are a
snapshot of one seed, not a threshold.

## What it is

- Built by an author who did NOT read any scanner rule, the scanner script, their selftests, or the earlier in-house corpus generator, from the
  protocol (d) and the real-leak shapes in `p386-secret-bench` (SecretBench, ESEM 2023 Table I/II; Meli, NDSS 2019). The values come from
  grammars in `spec.json` at RUN TIME, random per seed, into a tmp dir that `measure.sh` removes on exit. No value, and no secret-shaped literal,
  is committed (the selftest's toy matcher and the pinned gitleaks both pass over the tree).
- Families (share of positives): pem 38 (the real private-key share; RSA, EC, PKCS8, OpenSSH, PGP armor, multi-line), apikey 24 (aws, google,
  stripe, mailgun, twilio, sendgrid, mailchimp, github, slack, a long-tail hex key, aws secret), authtoken 16 (jwt, bearer, oauth secret,
  opaque), generic 8, dburl 7, password 7. The non-pem shares are FLOORED so each cell holds about 30 cases at n=480; the real shares are api 30,
  auth 24, generic 2.2, db 1.1, password 1.0 percent.
- Carriers: pem, env, toml, yaml, json, txt, html with an inline script, js; 10 percent of positives repeat the same value across 3 files.
  Key names mix keyword-bearing and keyword-less ones.
- Decoys, one per positive in every family, in the same carriers and under the same key names: placeholders, `*EXAMPLE*` keys, hashes, UUIDs,
  high-entropy non-secrets (neutral key names only), public-key and certificate blocks, REDACTED and truncated private-key blocks, credential-free,
  placeholder-credential and templated DB URLs, masked, env-referenced and bcrypt passwords.
- `measure.sh [--reveal] [--seed N] [--n N] [--jobs N] SCANNER_CMD`: SCANNER_CMD gets one case's files as arguments, exit 1 = flagged, exit 0 = clean, any other exit is a scanner fault that fails the whole run closed (exit 6, count only, no report; no escape hatch); a worker-count mismatch is exit 7. AGGREGATE ONLY:
  recall and precision with Wilson 95 percent intervals per family. `--reveal` (which cases missed) refuses unless `HELDOUT_OWNER=1`. Labels live
  outside the corpus the scanner sees; case ids are opaque. Cases are scanned by a bounded worker pool (`--jobs` / `HELDOUT_JOBS`, default min(nproc, 4)),
  each worker with its own stdout capture; the report is independent of scheduling, and any failed worker exits 5 with no partial report. Gitleaks 8.21.2,
  seed 387 n=480: 13 s wall parallel (serial was over 9 minutes); n=60 serial and parallel reports are byte-identical.

## Aggregate numbers (seed 387)

Same corpus for the three scanners: n=200 positives plus 200 decoys (the p374 scanner copies every upload and could not finish 960 cases inside
the 540 s limit). Pinned gitleaks 8.21.2 default config (`scanner-gitleaks.sh`, each file scanned alone); master's `artifact-secret-scan.sh` run from
a full checkout of origin/master; p374's from its worktree. Recall and precision, Wilson 95 percent, over ALL families:

| scanner | recall | precision |
|---|---|---|
| (a) gitleaks 8.21.2 default | 80.5% [74.5, 85.4] (161/200) | 79.3% [73.2, 84.3] (161/203) |
| (b) master scanner | 80.5% [74.5, 85.4] (161/200) | 71.2% [65.0, 76.7] (161/226) |
| (c) p374 scanner | 92.5% [88.0, 95.4] (185/200) | 74.0% [68.2, 79.0] (185/250) |

Per family (recall / precision), n=200:

| family (positives) | (a) gitleaks | (b) master | (c) p374 |
|---|---|---|---|
| pem (76) | 100 / 67.9 | 100 / 56.3 | 100 / 56.3 |
| apikey (48) | 89.6 / 89.6 | 89.6 / 89.6 | 95.8 / 90.2 |
| authtoken (32) | 81.2 / 96.3 | 81.2 / 96.3 | 81.2 / 96.3 |
| generic (16) | 100 / 100 | 100 / 100 | 100 / 100 |
| dburl (14) | 0 / n/a | 0 / n/a | 100 / 100 |
| password (14) | 0 / n/a | 0 / n/a | 50.0 / 100 |

Cells under 30 cases (generic, dburl, password here) have wide intervals: dburl 0 of 14 is [0, 21.5]. A fuller n=480 run of (a) and (b) on the same
seed gave ALL recall 76.7% [72.7, 80.2] for both, precision 79.5% [75.6, 82.9] (a) and 71.5% [67.4, 75.2] (b); p374 was not run at that size.

## Reading it

- Recall is the gap that matters. The default gitleaks has no DB-URL or generic-password rule, and master's scanner inherits that on this corpus:
  0 percent on both families. p374 moves ALL recall from 80.5 to 92.5 and the intervals do not overlap on dburl (0 of 14 versus 14 of 14).
- Precision is low for all three, driven by pem: a private-key header with a REDACTED or truncated body is flagged by all three, and master's and
  p374's scanners flag more of the pem decoys than the bare default does (56.3 against 67.9 percent). Whether a REDACTED private-key block should
  block an upload is a policy choice; the decoys are labelled as non-secrets.
- Not comparable to SecretBench's gitleaks 88 percent: that corpus was selected by gitleaks and trufflehog findings, this one is synthetic.
- The p374 gain is measured on a corpus its writer did not see, which is the point: but the corpus is now measured once against it. Rerun with a
  new seed for any later claim; if a rule writer reads failing cases through `--reveal`, bump `spec.json` `revision` and add classes first.

## Limits

Synthetic values from published formats test shape handling, not whether real vendor tokens look like those formats. The decoy mix is a
hypothesis (weights, kinds). One seed, so the interval covers sampling of cases, not of grammars. Zip, tar and base64 carriers are not covered:
no study measures them.

Fault audit (seed 387, n=480, after the fail-closed fix): pinned gitleaks 8.21.2 default 0 faults (recall 76.7%, 368/480; precision 79.5%, 368/463);
p400 artifact-secret-scan.sh 0 faults (recall 92.5%, 444/480; precision 80.7%, 444/550). No earlier figure was inflated by a fault.
