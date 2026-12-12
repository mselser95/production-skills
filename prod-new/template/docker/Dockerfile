# syntax=docker/dockerfile:1
# Base images are pinned by digest (a tag can be moved); the tag stays in the ref for
# humans and for the bump. scripts/image-pinned-fitness.sh fails a FROM without it.
FROM golang:1.26@sha256:5f240956f965ebed294243ca174e775f8357e25d3a7bce8923d69c0909b08f7f AS builder
WORKDIR /app

COPY go.mod ./
RUN go mod download

COPY . .

# Build identity (operational determinism: production output is
# F(code, config, state, inputs), and an incident must be able to answer
# "this ran with commit X" -- see internal/platform/buildinfo).
# runtime/debug.ReadBuildInfo() is the PRIMARY source and needs no flags
# here (it works on any plain `go build` run inside a git checkout, and
# .dockerignore deliberately keeps .git in this build's context -- see
# that file's own comment for why). GIT_SHA/BUILD_TIME below are the
# -ldflags FALLBACK path only, for a build pipeline that cannot include
# .git in its context; both default to empty, which buildinfo.Get()
# treats exactly like "no VCS info available", not a build failure.
#
# Reproducibility (scripts/reproducible-build-check.sh runs this same recipe
# in two clean dirs and compares sha256): -trimpath drops the checkout path,
# CGO_ENABLED=0 drops the C toolchain, -mod=readonly refuses a go.mod/go.sum
# edit mid-build. BUILD_TIME must be a commit time (SOURCE_DATE_EPOCH style),
# NEVER the wall clock: a `--build-arg BUILD_TIME=$(date ...)` makes every
# image a different binary. Go itself does not read SOURCE_DATE_EPOCH.
ARG GIT_SHA=""
ARG BUILD_TIME=""
RUN CGO_ENABLED=0 go build -trimpath -mod=readonly -ldflags="-s -w \
      -X github.com/<OWNER>/<SERVICE>/internal/platform/buildinfo.ldRevision=${GIT_SHA} \
      -X github.com/<OWNER>/<SERVICE>/internal/platform/buildinfo.ldBuildTime=${BUILD_TIME}" \
      -o /out/svc ./cmd/<SERVICE>

# Pure-Go, static -> distroless static nonroot.
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab
COPY --from=builder --chown=nonroot:nonroot /out/svc /app/svc
EXPOSE 8081
ENTRYPOINT ["/app/svc"]
