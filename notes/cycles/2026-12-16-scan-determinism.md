# p347: image-scan-build verdict was a function of the push's commit messages (2026-12-16)

Symptom: master CI on 7170f155 failed `image-scan-build` (`artifact-secret-scan`, rule `env-dump-token-name`, finding
`svc-image.oci.tar:34`); the same repo content on 29c1ca87 passed. Two verdicts for the same content.

## Root cause (from the two logs, no re-run)
- The scan did not see `scripts/zizmor-check.sh` at all. The archive is the scaffold's image: a stripped Go binary plus the
  buildx attestations. `GITHUB_TOKEN` literals in repo scripts never reach it.
- The build step ran `docker/build-push-action` with the default provenance. On a public repo that is `mode=max`
  (the logged command: `--attest type=provenance,mode=max,builder-id=...`), and max-mode provenance records
  `invocation.environment.github_event_payload`: the whole push event, including every commit message of the push.
- 7170f155's push carried the commit "p337: zizmor online audits ... read-only GITHUB_TOKEN ...". Its message is in the
  logged provenance (fail log, `"message": "p337: ... GITHUB_TOKEN ..."`), stored uncompressed in the tar, so line 34 of the
  tar matched `env-dump-token-name`. 29c1ca87's push did not carry that commit, so the same scan was clean ("1 file(s) clean").
- Not a cache: no gate cache skipped the scan (both runs executed it); not build-context ordering. The other two candidates
  in the dispatch are ruled out by the logs.

## Fix
`.github/workflows/pr.yaml` image-scan-build: `provenance: false` (the sibling `image-scan-planted` already builds with
`--provenance=false`). The archive now depends on the image only; the real attestation stays in build-attest.yaml. The scanner is
unchanged and stays strict.
Selftest (`artifact-secret-scan-selftest.sh`, +3 cases, baseline row 14 -> 17): the scanner still goes RED on an archive whose
provenance embeds a commit message naming a token and passes the same archive without it (verdict = content); every
`build-push-action` exporting an OCI archive must set `provenance: false`; MUTATION removing that line -> RED.

## env-dump-token-name: true positive or over-broad? (proposal only, NOT applied)
Documented intent (artifact-secret-scan.sh header): "env-dump residue: a runner token name or value". A bare name in prose or in
a script reference is not a leak; an env dump is `NAME=value` / `"NAME": "value"` shaped, and real values are already caught by
`github-token-value` and gitleaks. The name-only pattern is over-broad for text that legitimately mentions the variable
(commit messages, scripts, docs). Proposed narrowing for review: match the name only when followed by an assignment or JSON-key
shape (`(GITHUB_TOKEN|ACTIONS_RUNTIME_TOKEN|ACTIONS_ID_TOKEN_REQUEST_[A-Z]+|ACTIONS_CACHE_URL)["']?[[:space:]]*[=:]`), and keep the
`ACTIONS_ID_TOKEN_REQUEST_URL/TOKEN` and `ACTIONS_RUNTIME_TOKEN` names unconditional. It is a security control, so the
narrowing needs its own review and a selftest case for each shape; until then the strict rule plus `provenance: false` is the
safe state (the rule found a real class of input, the build was putting it there).
