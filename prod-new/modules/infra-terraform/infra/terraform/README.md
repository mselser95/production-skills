# infra/terraform

OpenTofu by default (MPL 2.0); the same HCL runs on Terraform (`make TF_BIN=terraform ...`, BSL 1.1). Every tool runs
in a container pinned by digest in `image.lock`. Nothing here needs a cloud account.

```
modules/sqs-queue      consumes the broker-sqs contract (queues.auto.tfvars.json)
modules/state-backend  S3 + KMS bucket for remote state (versioning, SSE-KMS, public block, TLS-only)
envs/example           root: S3 backend (use_lockfile, encrypt, KMS), sqs-queue, copy of the contract file
envs/bootstrap         one-time root, local state, creates the state bucket
policy/                conftest rules over a plan JSON (+ rego unit tests)
ci/terraform.yml       example workflow: OIDC, plan on PR, apply from main in `environment: prod`, drift by hand
```

| target | what | cloud account |
|---|---|---|
| `make check-fast` | static invariants (`scripts/infra-terraform-check.sh`) + `fmt -check` | no |
| `make verify` | + `validate`, tflint (aws ruleset), trivy config, terraform-docs `--output-check`, conftest verify + conftest test on an offline plan JSON | no |
| `make test` | `tofu test` with `mock_provider` per module + the hermetic selftest | no |

Provider download on first `init` needs the registry; it is verified against the committed `.terraform.lock.hcl`
(4 platforms: linux and darwin, amd64 and arm64).

## The sqs-queue contract

Variable `queues`, a map keyed by logical queue name (no `.fifo` suffix; the module adds it). Fields and defaults:
`fifo=false`, `content_based_deduplication=false`, `visibility_timeout_seconds=30`, `receive_wait_time_seconds=20`,
`message_retention_seconds=345600`, `max_receive_count=5`, `dlq_message_retention_seconds=1209600`,
`sse={mode="sqs"|"kms", kms_key_arn, data_key_reuse_seconds=300}`, `producers=[role ARN]`, `consumers=[role ARN]`,
`tags={}`. The file is `{"queues": {...}}`, auto-loaded as `queues.auto.tfvars.json`.

## Secrets and state

No variable holds a secret: pass ARNs or names of Secrets Manager entries. `sensitive = true` only masks output; state
still holds the value. OpenTofu can encrypt state with its `encryption` block (AES-GCM, KMS key provider); that is
not enabled in the template because it needs a real key, so it is not provable here.

## Not provable locally

Real `plan` and `apply`, drift detection, the OIDC trust and role assumption, S3 lock contention, KMS state
encryption, Infracost, anything a mock hides (ARN formats, eventual consistency).
