# 2026-12-17 p374: artifact-secret-scan recall (five blind spots)

Measured on a regenerated synthetic corpus (16 credential classes x 12 carriers = 192 files, every value built at run time from
`secrets`, nothing secret-shaped committed). The corpus generator lives in `scripts/tests/artifact-secret-scan-selftest.sh` (section 9, 6);
`CORPUS_PRINT=1 RECALL_BASELINE_DIR=<dir with the old scripts/ and .gitleaks.toml>` prints the before and after counts.

| scanner | files caught | of | recall |
|---|---|---|---|
| p359 (artifact-secret-scan.sh + .gitleaks.toml before this change) | 87 | 192 | 45% |
| p374 (this change) | 192 | 192 | 100% |

What closed each blind spot (all in `scripts/artifact-secret-scan.sh` and `.gitleaks.toml`; the template copy of the rules is byte-identical):

1. Archives: tar/tgz/zip (and gz/bz2/xz wrappers, nested up to `ARTIFACT_SCAN_MAX_DEPTH`=4) are unpacked into the scan tmp before both passes,
   under opaque names (an entry name is never a path; also removes the default gitleaks path allowlist as a hiding place). An absolute path or a
   `..` component, an encrypted entry, a corrupt or unsupported archive, and any cap overrun (`ARTIFACT_SCAN_MAX_BYTES` 1 GiB written,
   `ARTIFACT_SCAN_MAX_ENTRIES` 100000) exit 2 with the reason. Symlinks, hardlinks and devices are never created.
2. `prod-db-url-password` (`scheme://user:pass@host`), allowlisting placeholder words, `${X}`/`$X`/`{{x}}`/`<x>`/`%s` references, masked values and loopback hosts.
3. A normalised shadow of every text file: backslash continuations and adjacent / `+` / `.` / `&` / `||` quoted-string concatenations are joined.
4. A decoded shadow: base64 runs of 40+ characters (standard and url-safe) are replaced in place by their decoded text when it is printable, two rounds, so a JSON value or a k8s `data:` entry keeps its key.
5. `prod-aws-secret-near-keyword` (aws/amazon + secret on the same line, 40 base64 characters, entropy 4.0) and `prod-password-assignment`
   (`password|passwd|passphrase|Pwd = value`, 8+ characters, entropy 3.2; an upper-case `PWD` is the working directory).

Known limits, kept: a base64 run shorter than 40 characters is not decoded; a file over `ARTIFACT_SCAN_SHADOW_MAX` (64 MiB) gets no shadow (noted on
stderr; gitleaks and grep still run on it); the top-level file used to keep its name, so the default gitleaks path allowlist
(`*.jpg`, `go.sum`, lockfiles, `gitleaks.toml`) hid a secret in an uploaded file of that name (found RED: rc 0 for `go.sum`, `shot.jpg`,
`package-lock.json`). Closed: the copy is named `artifact` (`artifact.p12` for .p12/.pfx, a default rule's trigger, not an allowlist) and the
report maps back to the uploaded name; selftest section 9.7 flags five such names and a mutation that restores the old naming goes RED.
TODO: resolve gitleaks through p376's `scripts/pinned-tool.sh` once it lands (no helper on this branch, none created here).

## False positives

- `gitleaks detect --no-git` with the new `.gitleaks.toml` over the whole tree: the first run had 9 new hits, all fixtures in selftests
  (`hunter2*`, `realsecret99`, `s3cretpw`, an alphabet run, a path-like value in prose, `PWD` the working directory). Each is now a stopword with its
  reason in the rule, or the rule was narrowed (`PWD`). Final: 0 hits, same as before (rc 0).
- The artifact scanner over the 6966 tracked files (the build context of the CI image is `prod-new/template` and is inside this set; the OS layers
  of the image cannot be built without containers and were not scanned): the pre-existing grep layer reports the same 25 lines as before (notes and
  selftests that discuss token names, one PEM header, one `ghs_` shape). New in the shadow passes: 26 hits (the 24 token-name and `ghs_` lines the grep layer already reports show up again in the shadow and are not counted), every one in a selftest or fixture that builds
  a secret-shaped value from split pieces at run time (`"AKIA" "ABCD..."`, `'eyJ' + 'hbGci...'`, `"-----BEGIN " + "PRIVATE KEY-----"`), which is exactly
  what the normalised shadow joins. None is a real credential and none of those files is uploaded; they are not allowlisted by path, because a path
  allowlist in the artifact scanner is a hiding place. Zero unexplained.

## Held-out measurements (n=480, seed 387) and the validator round 2 fixes

`measure.sh --seed 387 --n 480` (cases=960), aggregate only, scanner = `scripts/artifact-secret-scan.sh`:

| Commit | gitleaks | recall (Wilson 95%) | precision (Wilson 95%) |
|---|---|---|---|
| ce9b001e | pinned 8.21.2 | 89.6% | 81.3% |
| 0e051bd8 (as reported by the previous writer) | pinned 8.21.2 | 92.5% [89.8, 94.5] (444/480) | 80.7% [77.2, 83.8] (444/550) |
| 0e051bd8 (as reported by the previous writer) | brew 8.30.1 | 94.0% [91.5, 95.8] | 80.7% |
| after this round (4 rule fixes + 4 fail-open fixes) | pinned 8.21.2 | 92.5% [89.8, 94.5] (444/480) | 80.7% [77.2, 83.8] (444/550) |
| after this round | brew 8.30.1 | 94.0% [91.5, 95.8] (451/480) | 80.7% [77.2, 83.7] (451/559) |

The earlier 92.5% at n=200 (seed 387) was NOT reproducible at n=480: the same seed at n=480 gave 89.6% at ce9b001e. The apparent recall drop between
the n=200 and n=480 figures was sample noise (n=200 draws a different, smaller sample), not a regression. Compare only figures with the same n and seed.

Round 2 (a validator found fail-open paths and four weak rules); each has a run-time synthetic that was clean / undetected before the fix and a mutation
that returns it to clean (selftest sections 9 and 10):
- scanner: a PATH with a space is one path; a directory is scanned recursively; zero files overall, a broken link or an unlistable directory is exit 2
  (a glob matching nothing is rc 0; a literal missing path or empty directory is rc 2); `.zst`/7z/rar/lz4/cpio/ar/cab/rpm... are refused by magic bytes (exit 2), a zip behind a
  preamble is unpacked; a binary file gets the base64 shadow too, a file over `ARTIFACT_SCAN_SHADOW_MAX` is exit 2 unless `ARTIFACT_SCAN_ALLOW_PARTIAL=1`;
  a grep error is exit 2 (`PIPESTATUS`, the `| cut` used to swallow it). CI note: a workflow step whose every path is absent now fails; the workflows
  (not edited here) pass literal paths that may not exist; see the hand-back.
- rules: the letters-only auth-header exemption is replaced by anchored placeholder words plus a single-case value exemption that never applies after
  `Basic`; short password names accept several segments (`MY_DB_PASS`, `APP_SMTP_PW`); the command-line rule is per client (mysql glued `-p`, mongosh
  `-p <pw>`, redis-cli `-a` / `--pass`, psql dropped: its `-p` is the port); the required terminator after the value is removed (`$(mysql -p<pw>)`,
  `-p<pw>|gzip`, `--password <pw>;`), with a `<password>@host` URL-template allowlist for the XML branch it had guarded.
