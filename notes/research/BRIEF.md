# Stack expansion — research brief (2026-12-04)

Matías asked for 10 new prod-new modules, built in parallel, each grounded in official docs, standards, papers and
the tech's own linters and formatters. This file is the shared contract every research agent follows.

## Module ids and unit taxonomy (FIXED: the wiring task registers exactly these)

| module id | unit kind | language | unit path in the generated repo |
|---|---|---|---|
| service-node | service | node (TypeScript on Node.js) | services/<SERVICE> |
| db-mongo | database | mongodb | mongo |
| cache-redis | cache | redis | redis |
| cache-memcached | cache | memcached | memcached |
| broker-kafka | broker | kafka | kafka |
| broker-nats | broker | nats | nats |
| broker-sqs | broker | sqs | sqs |
| infra-terraform | infra | terraform | infra/terraform |
| infra-ansible | infra | ansible | infra/ansible |
| infra-kubernetes | infra | kubernetes | deploy/k8s |

Existing modules to copy the SHAPE from (read them on origin/master, `git show origin/master:<path>`):
- a service: prod-new/modules/service-python (module.json, template/, Makefile with check-fast / verify / test,
  gates/, observability/emitted-metrics.yaml + spans.yaml, hexagonal src, architecture tests).
- a stateful dependency: prod-new/modules/db-postgres (image.lock pinned by digest, compose.yml with healthcheck and
  secrets as files, conf/, bootstrap/ with least-privilege roles, observability/ with an exporter, required-metrics.txt,
  alert rules + promtool rule tests, RUNBOOK.md, scripts/*-check.sh + scripts/tests/*-selftest.sh with mutations).

## What a research note must contain (notes/research/<module-id>.md, ≤ 400 lines)

1. **Sources.** Official docs, standards, papers. Give each a URL and say what you took from it. Fetch them; do
   not quote from memory. Mark anything unverified as UNVERIFIED.
2. **Pinned versions.** Current stable or LTS, and the support window, from the official release page. Give the
   container image and tag. Give the digest only if you fetched it; otherwise "digest: to be pinned".
3. **Secure defaults.** Auth on, TLS, least privilege, network exposure, secrets handling, supply chain
   (provenance, lockfiles, minimum release age).
4. **Operability.** Health and readiness checks; the official or most-used exporter; the 5–10 metrics that matter,
   with alert thresholds and their source; durability and backup/restore; capacity knobs.
5. **Client best practices,** for services in Go, Rust, Python and Node: timeouts, pooling, retries with backoff,
   idempotency and exactly-once semantics where relevant, and the recommended client library per language.
   Skip this for infra modules.
6. **Lint / format / static analysis.** Each tool's name, pinned version, config, what it catches and how it runs
   in a container. Include the tech's own validators (e.g. `terraform fmt -check`/`validate`, tflint,
   ansible-lint, kubeconform, kube-linter, `nats-server --config -t`, the TypeScript / ESLint / formatter stack).
   For service-node, stay consistent with what prod-new/modules/web-react and monorepo-root already use (read
   them) unless the official docs give a reason not to.
7. **Testing strategy.** Unit, integration (a real container), contract, failure injection. Say which of these
   CI can run hermetically.
8. **Papers and standards.** E.g. the original system papers, Jepsen analyses, CIS benchmarks, NSA/CISA guides,
   OWASP, Pod Security Standards, OpenSSF. One line each on what it implies for the module.
9. **Proposed module layout.** The file tree. For EVERY file: the gate that checks it, and the mutation that would
   turn that gate RED.
10. **NOT provable locally.** What needs a cloud account, real hardware or a paid service. Example: broker-sqs
    runs against a local emulator, and real IAM and SQS need AWS.

## Rules

- **Output.** Write ONLY your own note file. No repo edits, no commits.
- **Host safety.** Do NOT run heavy tools on the host. You may `docker run --rm` a pinned official image with
  `--cpus 1 --pids-limit 500`, non-root where the image allows, under `timeout 300`. Use this only to read a tool's
  `--version`/help or resolve a digest. Remove what you pull if it is over 500 MB.
- **Limits.** Never read ~/.claude*, ~/.codex or ~/.ssh. No brand names in design-system prose (not relevant
  here). Never touch other containers.
- **Hand-back.** HARD CAP 30 tool calls. Hand back ≤ 10 lines: the file path, the pinned versions, the
  lint/format stack, the 3 most important decisions, and what is UNVERIFIED.
