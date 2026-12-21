# secret-recall: a recall benchmark for the artifact secret scanner

`gen.py SEED OUTDIR` writes a labelled corpus of synthetic leaks and decoys (`leak/<class>/`, `decoy/<class>/`,
`manifest.json`). Every value is generated at run time from the seed, so no secret-shaped literal is in this repo and the
corpus is never committed: only the generator is. `run.py CORPUS "SCANNER {file}" [--json OUT]` runs the scanner once per
file (exit 1 = flagged, 0 = clean, anything else = error, counted apart) and prints per-class recall and decoy false positives.

```
python3 -I -B benchmarks/secret-recall/gen.py s1 "$D"
GITLEAKS=/path/to/pinned/gitleaks python3 -I -B benchmarks/secret-recall/run.py "$D" "bash scripts/artifact-secret-scan.sh {file}" --json out.json
```

Leak classes (8 files each): URL userinfo with and without a user; `?api_key=` / `?access_token=`; a bare 64-hex key under a key-like
name in .env, JSON, YAML, TOML, k8s two-line (`name:` / `value:`), docker `-e`, shell export; a base64-wrapped AWS-style pair;
a key inside a PDF, a docx, a pptx; unusual .env file names. Decoy classes: digest/sha256/checksum/txid/merkle_root lines,
`image@sha256`, a commit line, a public key, lockfile lines (npm integrity, go.sum, Cargo checksum, yarn resolved).
A scanner that is an upload gate wants recall 1 on every leak class and 0 false positives on every decoy class.

## Results (seed `s1`, 120 leaks, 48 decoys, pinned gitleaks v8.21.2)

Flagged / total. Master is `scripts/artifact-secret-scan.sh` + `.gitleaks.toml` at origin/master 388940f0; the branch is the same two
files (and `fetch-pinned.sh`) from `git show 9a817c8c:<path>`, copied to a scratch dir.

| class | master 388940f0 | branch 9a817c8c |
|---|---|---|
| b64_aws | 4/8 | 8/8 |
| doc_docx | 0/8 | 8/8 |
| doc_pdf | 0/8 | 8/8 |
| doc_pptx | 0/8 | 8/8 |
| hex64_docker | 6/8 | 8/8 |
| hex64_env | 7/8 | 8/8 |
| hex64_json | 5/8 | 8/8 |
| hex64_k8s | 0/8 | 0/8 |
| hex64_shell | 7/8 | 8/8 |
| hex64_toml | 6/8 | 8/8 |
| hex64_yaml | 8/8 | 8/8 |
| query_secret | 7/8 | 7/8 |
| unusual_env_name | 7/8 | 8/8 |
| url_userinfo_nouser | 0/8 | 8/8 |
| url_userinfo_user | 0/8 | 8/8 |
| decoy_commit | 0/8 | 0/8 |
| decoy_digest | 0/8 | 0/8 |
| decoy_image_digest | 0/8 | 0/8 |
| decoy_lockfile | 0/8 | 0/8 |
| decoy_public_key | 0/8 | 0/8 |
| decoy_txid | 0/8 | 0/8 |

Overall recall: master 57/120 = 0.475, branch 111/120 = 0.925. Decoy false positives: 0/48 on both. The branch's remaining misses are
the k8s two-line form (a `name:` line above a `value:` line: no rule sees the pair) and one query-string sample. A result is a
property of the seed: another seed draws other names, hosts and formats, so compare scanners on the same seed.

Selftest: `scripts/tests/secret-recall-bench-selftest.sh` (fake scanners: perfect, one class missed, decoys flagged, erroring;
three mutations of `run.py`'s scoring each go RED).
