# Security front: pin container base images by digest

## Why (research, own words)

An image reference such as `golang:1.26` or `gcr.io/distroless/static-debian12:nonroot`
names a tag, and a registry tag is a mutable label: whoever can push to that
repository (the publisher, or an attacker holding the publisher's credentials)
can point it at different bytes, and the next `docker build` here takes them
silently. Even honest rebuilds move tags (a patch release behind `1.26`), so a
tag also breaks reproducible builds. A digest (`@sha256:...`) is the hash of one
manifest; the registry cannot serve different content for it, and the client
verifies it. For a multi-arch image the digest to pin is the INDEX (manifest
list) digest, which stays valid on every platform.

- Docker, "Building best practices", section "Pin base image versions": pin by
  digest to get a fully reproducible, immutable base; the cost is that updates
  stop being automatic, so use Dependabot/Renovate to bump tag and digest
  together. https://docs.docker.com/build/building/best-practices/#pin-base-image-versions
- OCI Distribution Spec: content is addressed by digest, a tag is only a
  pointer. https://github.com/opencontainers/distribution-spec
- OpenSSF Scorecard, check "Pinned-Dependencies": flags a Dockerfile `FROM` and
  a compose/workflow image not given as `@sha256:`.
  https://github.com/ossf/scorecard/blob/main/docs/checks.md#pinned-dependencies

Honest limit: a digest proves "same bytes as when we looked", not "safe bytes".
A pinned image still needs a bump process, and scanning (OSV/Trivy) for what is
inside. Convention kept here: `name:tag@sha256:<64 hex>` so a human and a bot
read the tag; Docker ignores the tag when a digest is present. Dockerfiles do
not allow trailing `# comments` on an instruction line, so the tag lives inside
the ref, not in a comment.

## Audit of what prod-new vends (2026-12-12)

Scanned: Dockerfile `FROM`, compose `image:`, workflow `container:`/`services:`,
image strings in scripts and image.lock files, under `prod-new/template`,
`template-crud`, `modules/`.

| Where | Reference | Before | Now |
|---|---|---|---|
| `template/docker/Dockerfile` (build stage) | `golang:1.26` | tag only | PINNED |
| `template/docker/Dockerfile` (runtime) | `gcr.io/distroless/static-debian12:nonroot` | tag only | PINNED |
| `template-crud/scripts/e2e-pg.sh`, `kill-durability-crud.sh` | `postgres:17-alpine` (default of `E2E_PG_IMAGE`) | tag only | REPORTED, next item |
| every module compose file, 47 files / 76 refs | `db-postgres`, `db-cassandra`, `db-sqlserver`, brokers, caches | digest, or `${VAR}` | already pinned (the new check passes over `modules/` and `template-crud/`) |
| module Dockerfiles (`service-node/elixir/ruby/kotlin/java/dotnet/php/cpp/scala`, `mobile-flutter`, `service-rust`) | `FROM ${X_IMAGE}` | indirection | value lives in the module's `image.lock`, the lock rows sampled carry digests; each module's gate NOT individually verified here |
| `monorepo-root` workflow `container: image: ${{ matrix.image }}` | matrix value from discovery | indirection | REPORTED: the matrix source is not scanned by this check |
| `infra-kubernetes` `deployment.yaml` `image: example` | placeholder | n/a | placeholder, the unit's own build tag |
| `service-rust/image.lock` `IMAGE_TAG=svc-rust-gates:...` | locally built tag | n/a | a local build name, not a pull |

`template-crud`'s postgres default is a LOCAL image ("never pulled"); pinning it
by digest needs the lane to `docker pull postgres@sha256:...` first, which the
lane deliberately does not do. Next item: decide pull-by-digest vs a lock file.

## Resolved pins (tag to index digest, `docker buildx imagetools inspect`)

| Tag | Index digest |
|---|---|
| `golang:1.26` | `sha256:5f240956f965ebed294243ca174e775f8357e25d3a7bce8923d69c0909b08f7f` |
| `gcr.io/distroless/static-debian12:nonroot` | `sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab` |
| `postgres:17-alpine` (now pinned in `template-crud`) | `sha256:69bacad2d537e24ac7f3e54cf875c3f0c2e8a985a40db3f63d27ab777748cd67` |

Resolved 2026-12-12. `golang:1.26` is a moving minor tag: the digest froze the
patch release of that day. Re-resolve with
`docker buildx imagetools inspect <image:tag>` and update tag and digest together.

## The check

`prod-new/template/scripts/image-pinned-fitness.sh` (`make image-pinned-fitness`,
in `check-fast`, selftest first). FAILs a Dockerfile `FROM` or compose `image:`
without `@sha256:<64 lowercase hex>`. Allowed: `scratch`, an earlier stage alias,
a bare `${VAR}` reference. Scope limits are in the script header: line-oriented,
no registry lookup, does not follow `ARG X=img` defaults, no k8s/CI `services:`/
testcontainers strings. A scan of no files, or of no `FROM`/`image:`, FAILs.

## Follow-up (2026-12-12, branch p40): the two reported items

1. `template-crud/scripts/e2e-pg.sh` and `kill-durability-crud.sh`: the default of
   `E2E_PG_IMAGE` is now `postgres:17-alpine@sha256:69bacad2...cd67` (tag to index
   digest above). The lane still NEVER pulls: it runs `docker image inspect <ref>`
   and fails with a message if the digest is not local, so offline use works once
   the pinned image is present (`docker pull` it once; a local image pulled earlier
   under the tag at an older digest no longer matches, on purpose). The fitness
   script now also judges a shell `${..._IMAGE:-default}` default (bare `IMAGE`, the
   unit's locally built name, is not judged; `*-selftest.sh` is not scanned), and the
   crud Makefile runs `image-pinned-fitness` in `check-fast` (it did not before).
2. `monorepo-root` e2e matrix: the values come from each unit's `e2e/runner-image`
   file through `monorepo_check.image_problem`, which already refuses a reference
   without `@sha256:<64 hex>` (and `latest`) BEFORE it reaches the matrix. So the
   source is pinned by construction; `monorepo-root-ci-selftest.sh` case
   `d_e2e_badimgs` (tag-only `runner:v1.2`) and its allow-list mutation prove it.
   Nothing to change in the workflow; the earlier "not scanned" report was about
   `image-pinned-fitness.sh`, whose scope is unchanged for workflow YAML.
