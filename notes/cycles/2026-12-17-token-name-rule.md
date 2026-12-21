# p359: env-dump-token-name narrowed to dump shapes (2026-12-17)

Security control; the diff needs a human review before it lands. Follows p347 (notes/cycles/2026-12-16-scan-determinism.md in
`.wt/p347`), which proposed this and left it unapplied.

## Original intent
`git log -S env-dump-token-name`: one commit, dbc0883d ("scan every uploaded artifact for secrets before upload"). Header: "env-dump
residue: a runner token name or value". Its selftest case 2 is `GITHUB_TOKEN=x` and `ACTIONS_RUNTIME_TOKEN=x`, "an env dump (name
only, no value shape)": the name is the signal for a dump whose value is not secret-shaped. Nothing in the history says a bare mention
in prose was meant to fail; it failed master twice (commit messages inside attestation provenance).

## Change
Only `GITHUB_TOKEN` is conditional; `ACTIONS_RUNTIME_TOKEN`, `ACTIONS_ID_TOKEN_REQUEST*`, `ACTIONS_CACHE_URL` stay unconditional
(the corpus has no bare-mention evidence for them; one selftest case pins that). `GITHUB_TOKEN` flags when followed (quotes,
backslashes, spaces allowed) by `=` or `:` and a value whose first character is not `$`, or by the k8s pair `,"value"`.

## Corpus (selftest section 7; placeholder value is not secret-shaped, so only this rule can flag it)
MUST-FLAG (10): env dump line, JSON key, escaped JSON (provenance), `printenv`, docker inspect `Env` array, k8s `name/value` pair (reversed JSON key order too), YAML pair name-first and value-first,
YAML `GITHUB_TOKEN: value`. MUST-PASS (5): prose, shell `${GITHUB_TOKEN}`/`"$X"` references, workflow `secrets.GITHUB_TOKEN` (incl.
`GITHUB_TOKEN: ${{ ... }}`), a commit message inside provenance JSON, a plain commit message.

| rule | MUST-FLAG caught | MUST-PASS clean |
|---|---|---|
| before (origin/master) | 10/10 | 0/5 |
| after | 10/10 | 5/5 |

The pair shape matches `name` key with GITHUB_TOKEN as its value in either order (reviewer gap). Mutations (each turns the corpus RED): drop the `:` shape, drop the name/value pair, stop excusing `$` references, match nothing,
restore the name-only rule. Selftest 14 -> 22 cases; baseline row raised.

## What still covers real values
- `github-token-value` (same script): `gh[pousr]_[A-Za-z0-9]{16,}` and `github_pat_[A-Za-z0-9_]{16,}` anywhere in the file, unchanged.
- gitleaks (pinned v8.21.2, `.gitleaks.toml` on the defaults), run first by the same script, unchanged.

## Residual (known, accepted)
A dump shape outside the five above (e.g. the name and its value on separate lines) is not flagged by the name rule; a real value
there is still a GitHub token shape and is caught by `github-token-value`. `$`-prefixed values pass by design.
