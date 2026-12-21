# Secret detection in source and artifacts: regex plus entropy, ML, and what our scanner does (2026-12-21)

Question: what does the literature say about finding leaked secrets in source trees and build artifacts, and where does
our scanner stand? Sources are cited from memory of the published works; nothing was fetched this session, so URLs and
DOIs are omitted and uncertain details are marked (unverified).

## 1. Sources
1. Meli, McNiece, Reaves, "How Bad Can It Git? Characterizing Secret Leakage in Public GitHub Repositories", NDSS 2019.
   Large scan of public GitHub with regexes for service-specific keys plus entropy filtering for generic ones. Finds
   secrets are common, many persist for long, and many are re-used across repositories. Counts and percentages
   (unverified).
2. Basak, Neil, Reaves, Williams, "SecretBench: A Dataset of Software Secrets", MSR 2023. A labelled dataset of
   candidate secrets mined from public repos, with true/false labels and file-type and context metadata. Its main
   point: most candidates a regex tool emits are not real secrets, and the labelled set makes precision measurable.
   Exact size and label split (unverified).
3. Basak, Neil, Reaves, Williams, "What are the Practices for Secret Management in Software Artifacts?", IEEE SecDev
   2022. Grey-literature review that derives a list of practices (keep secrets out of source, use a vault, rotate,
   scan on commit). Number of practices (unverified).
4. Basak, Neil, Reaves, Williams, "A Comparative Study of Software Secrets Reporting by Secret Detection Tools", ESEM
   2023. Runs several open and commercial tools (gitleaks, detect-secrets, truffleHog, GitHub secret scanning among
   them, set unverified) over SecretBench. Reports low precision for most and low recall for all, with little overlap
   between tools. Per-tool figures (unverified).
5. Saha, Denning, Srikumar, Kasera, "Secrets in Source Code: Reducing False Positives using Machine Learning",
   COMSNETS 2020. A classifier on top of regex candidates cuts false positives. Features and numbers (unverified).
6. Feng et al., "Detecting and Characterizing Secret Leakage" style ML work, and the later transformer-based
   detectors (for example SecretBERT-like models) (unverified as to titles): learn from the surrounding tokens, not
   only from the value's shape.
7. Sinha, Karnik, Pathak et al., "Detecting and mitigating secret-key leaks in source code repositories", MSR 2015:
   an early entropy-plus-pattern tool, finds that entropy alone is noisy (unverified).
8. Rahman et al. on "Security smells in infrastructure as code" (ICSE 2019): hard-coded passwords and keys in IaC
   scripts are among the most frequent smells, which is why k8s and CI files need rules of their own.

## 2. What the works agree on
- Regex for known formats (1, 4): high precision for vendor tokens with fixed prefixes and lengths, near-zero
  coverage of generic passwords and custom keys.
- Entropy alone (7) flags hashes, UUIDs, base64 blobs, minified code; entropy helps only after a context filter.
- ML classifiers (5, 6) raise precision on the generic class by using the keyword and file context, but are only as
  good as their labels (2), shift with the corpus, and are not reproducible by line-level review.
- The false-positive rate is the practical limiter (2, 4): developers disable a tool that cries wolf, so a
  precision gain is worth more than a recall gain on the same effort.
- Context carries the signal: a variable name such as `password`, `secret`, `token`, a header name, or a URL
  parameter name decides most generic cases (2, 5).
- Test files, fixtures, docs and examples hold most of the false positives and some real leaks (2); tools that skip
  them by path lose recall, and tools that keep them drown in placeholders (`changeme`, `xxxx`, `<TOKEN>`).
- Tools disagree (4): a single tool's silence is not evidence of absence; evaluation needs a labelled corpus.

## 3. Mapping to this repo
- gitleaks (pinned v8.21.2) is regex plus entropy plus keyword prefilter, the family 1 and 4 measure. Its defaults are
  the vendor-format layer; we do not run an ML layer.
- Custom rules close measured gaps (see `notes/fronts/security-secret-rules.md`). Checked against `.gitleaks.toml`
  (commit fa1c1fec; the first draft of this note read 9a319ebe). URL query credentials: `prod-url-query-credential`
  (entropy 3.5) and `prod-url-query-credential-hex` (pure-hex values of 32+ characters, no entropy floor, because random
  32-hex draws often land at 3.4 to 3.6 bits). Both take a wider parameter-name list, a `%3d` separator, any name ending
  in `signature`, alphanumeric signatures and a `0x` prefix. The hosted-RPC path key is `prod-url-rpc-path-key`.
  Userinfo: `prod-url-userinfo-credential` (also JSON-escaped slashes) and the new `prod-url-userinfo-token` for a
  token with no password part; a placeholder there is a whole-word run or an x-mask, never a letters-only value.
- Hex keys. The line family is `prod-hex-key-line`, `-line-last`, `-multi` and `-block`. For k8s and IaC (source 8)
  there are three env rules: `prod-k8s-env-hex-key` (name then value), `-json` (pretty-printed JSON, quoted keys) and
  `-rev` (value before the name), plus `prod-hex-key-tf-variable` for a Terraform variable default. YAML blocks with
  comments or a nested `value:` are covered. The name list grew (hmac, master, signing, a `"d":` JSON field), and
  `key` is now an UNRESTRICTED substring of the name, so `monkey`, `turkey` and `valkey` match and get exact-word
  whole-line decoy rows rather than a narrower name.
- Deleted: the `prod-url-query-credential` allowlist for a bare `?key=<hex>` on a static asset URL. The default
  `generic-api-key` rule flags such URLs anyway, so it suppressed nothing and only added bypasses (`&`, `#`).
- Capture-only-hex rule `prod-hex-private-key`: a bare 64-hex value is a digest, so the rule fires only when a
  key-like NAME precedes it. That is the keyword-context point of 2 and 5, done by hand; the rule's allowlist drops a
  value whose descriptor directly before it is `sha1`/`sha256`, `digest`, `checksum`, `hash`, `fingerprint`,
  `thumbprint`, `integrity`, `commit`, `oid`, `keyid`, `address`/`addr`, `id` or `tree`.
- Recall benchmark generated from a seed: values are made at run time (nothing secret-shaped is committed) and the
  report is parsed for the rule id. This is the SecretBench idea (2) in small: a labelled set that makes recall
  measurable. It is ours and synthetic, so it measures the rules we wrote, not the wild distribution (4).
- Decoys: fixtures that must NOT fire (digests, pinned SHAs, `?page=2`, `<TOKEN>`) give a precision side to the same
  benchmark. The entropy threshold of 3.5 on URL query and RPC-path values is the placeholder filter (confirmed in the toml; the
  hex-only URL rule has none). Test-file handling is by value shape, not by path.
- Mutation checks (rule removed, rule widened) prove the benchmark can fail, which source 4's tool disagreement says a
  scanner's own score cannot show.
- Accepted residual: Unicode lookalikes (a name or token spelled with homoglyphs or zero-width characters) evade
  regexes by construction; no source quantifies it (unverified) and we accept it. Other known gaps: secrets in PDF or
  pptx, mnemonics, keys under names on none of our lists.

## 3b. Lessons from the rule rounds
The hex and URL rules took 10 review rounds; each found a bypass in a narrow name list or allowlist (source 4's low
recall, on our own rules). The blunt rule won: any `key` substring, any listed parameter, exact-word decoys for the few
real words, paying in decoy rows for recall. An allowlist with no effect on a full scan is pure attack surface: prove it
changes a result or delete it. Brew gitleaks 8.30.1 and the pinned 8.21.2 gave different results (a self-test failed, a
finding count differed), so every scan runs the pinned binary, checked by its build info.

## 4. Recommendations (each measurable)
1. Report precision, not only recall: add a decoy corpus count to the benchmark output and fail if decoy hits exceed 0
   on the committed decoys. Test: add a decoy that the widened rule flags; the benchmark goes RED.
2. Score against a labelled real-world sample: take a SecretBench-style labelled subset (licence permitting) and report
   per-rule precision and recall in a table with a tolerance. Test: delete one rule; the table's recall for its class
   drops below the floor.
3. Measure the residual: add a small Unicode-lookalike and zero-width fixture set and report how many evade, so the
   accepted risk has a number that CI tracks. Test: the count is stable and a change in it needs a review.
4. Track tool disagreement: run a second scanner (for example detect-secrets, unverified fit) in report-only mode on the
   benchmark and list findings only one tool sees. Test: an injected secret one tool misses appears in the diff.
5. Context-keyword audit: list the names in the hex rule and the URL rules, and test every name that the stock
   keyword list contains against the benchmark so a rename cannot drop coverage. Test: remove a name; its fixture is
   undetected and the audit goes RED.
