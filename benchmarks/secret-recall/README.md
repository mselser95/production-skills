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
a key inside a PDF, a docx, a pptx; unusual .env file names. Classes added from review rounds that found the scanner missing something:
`crlf_env` / `crlf_yaml` (CRLF line endings); `yaml_block_scalar` (`key: |`, `>-`, `|2-`, `!!binary |`, `&anchor |`, blank lines before
the value); `k8s_pair_two_line` / `k8s_pair_json` (same-line JSON `{"name":..,"value":..}`) / `k8s_pair_comment` (a comment between the
two lines); `bool_word_line` (`dry_run=false signer=<hex>`, also `true`/`null`); `key_after_const_hex` (a key after a constant hex run);
`key_between_decoys` (a key between two decoy runs); `sha256_prefixed_value` (`KEY=sha256:<hex>`); `sk_names` (`sk1=`, `SK2=`,
`user_Sk=`); `x_signer_header` (`curl -H 'X-Signer: <hex>'`); `hex128_private_key` (a 128-hex `private_key`). Decoy classes (8 files
each): digest/sha256/checksum/txid/merkle_root lines, `image@sha256` (also in a Dockerfile `FROM` and a compose file), a commit line
and a `git log` commit with `Merge:`, a public key and a lone `public_key=`, lockfile lines (npm integrity, go.sum, Cargo checksum,
yarn resolved) and bare `integrity sha512-` lines, `txid=`, and `gl_sha=` in a fetch script. A scanner that is an upload gate wants
recall 1 on every leak class and 0 false positives on every decoy class.

## Results (seeds `s1`, `s2`, `s3` summed, 28 leak classes = 672 leaks, 12 decoy classes = 288 decoys, pinned gitleaks v8.21.2)

Flagged / total over the three seeds. Master is `scripts/artifact-secret-scan.sh` + `.gitleaks.toml` at origin/master 388940f0; p424 is
the same two files (and `fetch-pinned.sh`) from `git show 9a319ebe:<path>`, copied to a scratch dir.

| class | master 388940f0 | p424 9a319ebe |
|---|---|---|
| b64_aws | 15/24 | 24/24 |
| bool_word_line | 16/24 | 24/24 |
| crlf_env | 19/24 | 24/24 |
| crlf_yaml | 21/24 | 24/24 |
| doc_docx | 0/24 | 24/24 |
| doc_pdf | 0/24 | 24/24 |
| doc_pptx | 0/24 | 24/24 |
| hex128_private_key | 24/24 | 24/24 |
| hex64_docker | 23/24 | 24/24 |
| hex64_env | 21/24 | 24/24 |
| hex64_json | 19/24 | 24/24 |
| hex64_k8s | 0/24 | 24/24 |
| hex64_shell | 20/24 | 24/24 |
| hex64_toml | 22/24 | 24/24 |
| hex64_yaml | 24/24 | 24/24 |
| k8s_pair_comment | 0/24 | 24/24 |
| k8s_pair_json | 0/24 | 24/24 |
| k8s_pair_two_line | 0/24 | 24/24 |
| key_after_const_hex | 17/24 | 24/24 |
| key_between_decoys | 14/24 | 24/24 |
| query_secret | 23/24 | 24/24 |
| sha256_prefixed_value | 0/24 | 24/24 |
| sk_names | 0/24 | 24/24 |
| unusual_env_name | 20/24 | 24/24 |
| url_userinfo_nouser | 0/24 | 24/24 |
| url_userinfo_user | 0/24 | 24/24 |
| x_signer_header | 0/24 | 24/24 |
| yaml_block_scalar | 0/24 | 24/24 |
| decoy_commit | 0/24 | 0/24 |
| decoy_commit_log | 0/24 | 0/24 |
| decoy_digest | 0/24 | 0/24 |
| decoy_gl_sha | 0/24 | 0/24 |
| decoy_image_digest | 0/24 | 0/24 |
| decoy_image_pin | 0/24 | 0/24 |
| decoy_integrity_line | 0/24 | 0/24 |
| decoy_lockfile | 0/24 | 0/24 |
| decoy_public_key | 0/24 | 0/24 |
| decoy_public_key_eq | 0/24 | 0/24 |
| decoy_txid | 0/24 | 0/24 |
| decoy_txid_eq | 0/24 | 0/24 |

Overall recall: master 298/672 = 0.443, p424 672/672 = 1.000. Decoy false positives: 0/288 on both. p424 misses no class on these
three seeds. A result is a property of the seed: another seed draws other names, hosts and formats, so compare scanners on the
same seeds.

Selftest: `scripts/tests/secret-recall-bench-selftest.sh` (fake scanners: perfect, one class missed, decoys flagged, erroring; a new
class is generated and its per-class score is in the json and the table; four mutations of `run.py`'s scoring, one of them dropping
a class from scoring, each go RED).
