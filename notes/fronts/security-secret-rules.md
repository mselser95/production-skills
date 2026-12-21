# Security front: custom secret rules (gitleaks)

Date 2026-12-12. Pinned scanner: gitleaks v8.21.2 (`pr.yaml` `fast`, template `ci.yaml`/`pr.yaml`).

## What was configured before
Neither this repo nor the template had a gitleaks config: the scan was the stock rule set
(`gitleaks detect --source . --no-banner --redact --exit-code 1`). gitleaks reads `.gitleaks.toml` at the
scan root on its own, so a config file needs no change to the command line.

## What the stock rules missed (measured today, pinned binary, random values generated at run time)
Stock `generic-api-key` already fires on a URL query whose parameter is named `key`, `token`, `access_token`,
`secret`, `password`, `auth`, and on `PRIVATE_KEY=`, `signing_key:`, `privkey:`, `walletKey`. It stays silent on:
- URL parameters named `sig` / `signature`;
- a key carried in the PATH of a hosted-RPC URL (`https://<net>.g.alchemy.com/v2/<key>`);
- 64-hex private keys under names that do not contain "key": `SIGNER_PK`, `PK`, `deployer.pk`.

## Rules added (`.gitleaks.toml`, extends the defaults; byte-identical copy at `prod-new/template/.gitleaks.toml`)
- `prod-url-query-credential`: http(s) URL, a credential-named query parameter, 20+ URL-safe chars, entropy >= 3.5
  (placeholders, `?page=2`, `?token=<TOKEN>` fall below it).
- `prod-url-query-credential-hex` (p424): the same URL shape, but the value is pure hex of 32+ characters and there is no
  entropy floor (a 32-hex value tops out at 4.0 bits; the floor of 3.5 missed 14% of random ones: 28/400 `query_secret` leaks, seeds s4..s53). Names: api_key, apikey, token, access_token, auth_token, secret, client_secret, signature, password (not bare `key`/`sig`/`auth`, where a hex value is a cache-busting digest, so no asset exemption is needed).
- `prod-url-rpc-path-key`: only for a list of RPC providers, because a generic `/v2/<random>` path is also a hash.
- `prod-hex-private-key`: a key-like NAME (private/secret/signing/signer/wallet/deployer/master key, `privkey`, `pk`)
  assigned 64 hex digits, `0x` optional. The name is the guard: bare 64-hex is also a sha256 digest, a tx hash, bytes32.
  Names with `pub` are not in the list. A line-target allowlist drops `@sha256:`, `sha256: <hex>`, and
  `integrity|digest|checksum|commit|tree|oid` assignments; a 40-hex git SHA (our pinned `uses:` lines) cannot match `{64}`.

## Proof
`scripts/tests/secret-rules-selftest.sh`: fixtures generated from /dev/urandom at run time (no secret-shaped literal is
committed), real gitleaks, report parsed for the rule id. In-test mutations: each rule removed -> its fixture undetected;
rule widened to 40-64 hex without name guard -> digest and pinned-SHA cases flagged; allowlist removed -> key-named digest
flagged. The selftest SKIPs without gitleaks (the 24 selftest shards do not install it); `fast` runs it with
`REQUIRE_GITLEAKS=1`, so CI cannot pass vacuously.

## Not covered
Secrets in PDF/pptx or other binaries (gitleaks reads text); mnemonics; keys under names matching none of the lists.
NOTE (accepted residual, p424): the hex-key rules capture only the 64-hex run, so gitleaks' letters-only allowlist judges the run alone and drops a run of ONE repeated letter a-f (64 `a`); it cannot be a real random key. Pinned by recall5 r1/r2.
Template users must keep `.gitleaks.toml`: deleting it silently reverts to the defaults.

## Docs
gitleaks configuration: https://github.com/gitleaks/gitleaks#configuration (rules, `[extend]`, `regexTarget`, allowlists, entropy, keywords).
