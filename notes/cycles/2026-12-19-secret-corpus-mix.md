# 2026-12-19 -- secret corpus profile `secretbench-mix` (p406)

provenance: candidate (ttl 2027-06-30) -- pinning: false. The shares are a published hypothesis about real repositories, not a ratified property.

`benchmarks/secret-heldout/gen.py --profile secretbench-mix` (or `HELDOUT_PROFILE=secretbench-mix`, which `measure.sh` passes through) is an opt-in second
corpus. The default profile is untouched: its output is byte-identical to before (checked against the p387 generator at the same seed and n), so earlier
measurements stay comparable. Values are still built from grammars at run time; nothing secret-shaped is committed, the private keys are random base64
of the real DER length with the real header bytes, never a real key.

**Profile precedence** (gen.py and measure.sh alike): `--profile` (non-empty) > `HELDOUT_PROFILE` > the default corpus. An explicitly empty `--profile` is refused (exit 2), as is an unknown name (`unknown profile: <name> (known: ...)`, exit 2). An empty `HELDOUT_PROFILE` is the default. `--help` of both states it.

## Shares and sources

Source: Basak et al., SecretBench, MSR 2023, arXiv 2303.06729, Table II (15,084 true secrets).

| SecretBench class | true | share | family here | weight (normalised) |
|---|---|---|---|---|
| Private Key | 5,789 | 38.4% | `pem` (RSA, EC, PKCS8, OpenSSH; PGP left out of this profile) | 0.384 |
| API Key and Secret | 4,529 | 30.0% | `apikey` | 0.300 |
| Authentication Key and Token | 3,569 | 23.7% | `authtoken` | 0.237 |
| Other | 524 | 3.5% | `other` (new: high-entropy values under non-keyword names) | 0.035 |
| Generic Secret | 334 | 2.2% | `generic` | 0.022 |
| Database and Server URL | 162 | 1.1% | `dburl` | 0.011 |
| Password | 150 | 1.0% | `password` | 0.010 |
| Username | 27 | 0.2% | dropped (under one case at n=480) | - |

Weights are normalised by the generator (they sum to 0.999). At n=480 the largest-remainder allocation gives pem 184, apikey 144, authtoken 114,
other 17, generic 11, dburl 5, password 5; the selftest holds each within 2 points of the target.

False-positive pressure (Table II candidates): Database and Server URL 9,970 candidates for 162 true (61.5 per true); Other 66,690 for 524 (127.3 per true).
The profile keeps these ratios divided by 10 (dburl 6.15, other 12.7 decoys per positive) so a corpus stays measurable in about two minutes; the
other families keep one decoy per positive because the table gives no candidate count for them. dburl decoys are credential-free URLs (`no-creds`, and
the new `server-url`: http/https/jdbc/amqp endpoints) plus placeholder and templated credentials; `other` decoys are high-entropy non-secrets (random
base64, hashes, UUIDs).

## Measurement (pinned gitleaks 8.21.2, seed 387, n=480 positives; aggregate only)

| profile | cases | scanner config | recall | precision |
|---|---|---|---|---|
| default | 960 | gitleaks default | 76.7% [72.7, 80.2] (368/480) | 79.5% [75.6, 82.9] |
| secretbench-mix | 1185 | gitleaks default | 84.6% [81.1, 87.5] (406/480) | 78.1% [74.3, 81.4] |
| default | 960 | repo `.gitleaks.toml` at origin/master | 76.7% | 79.5% |
| secretbench-mix | 1185 | repo `.gitleaks.toml` at origin/master | 84.6% | 78.1% |

The repo config gives numbers identical to the default config on both profiles (it extends the default rules and adds only allowlists).
Per-family recall on `secretbench-mix` (default and repo config alike): pem 100% (184/184), apikey 89.6% (129/144), authtoken 71.9% (82/114),
generic 90.9% (10/11), other 5.9% (1/17), dburl 0% (0/5), password 0% (0/5). The mix looks better overall than the default (pem and apikey weigh
more); the blind spots (other, dburl, password) are the same families a scanner of the real world misses, and they are small cells at this n, so read
their intervals ([1.0, 27.0] for other; [0, 43.4] for dburl and password) before any conclusion.

## Proof

`scripts/tests/secret-corpus-mix-selftest.sh` (12 cases): two runs identical per seed; the seed varies the corpus; the env switch equals the flag; every
share within 2 points at n=480; private-key classes are RSA/EC/PKCS8/OpenSSH only with RSA/PKCS8 bodies of at least 1500 base64 chars; decoy ratios;
dburl decoys credential-free; the default profile unchanged; mutation `HELDOUT_MUTATE=nopem` (private-key family disabled) makes the share check RED.
