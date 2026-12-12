# Security front: reproducible builds for Go services in containers

## Why (research, own words)

reproducible-builds.org defines a build as reproducible when, given the same
source, build environment and build instructions, any party can recreate
bit-for-bit identical artifacts. The point is verification: provenance says
"this binary came from commit X", and only a rebuild that lands on the same
hash lets a third party check the claim rather than trust the builder. The
usual leaks are the build path, timestamps, file ordering, hostnames, locale
and a moving dependency set. https://reproducible-builds.org/docs/definition/

### What Go gives, and what it still needs from us

- Go is nearly reproducible by default: the compiler and linker are
  deterministic, and the Go toolchains themselves are published as
  reproducible (go.dev/rebuild verifies that). https://go.dev/rebuild
- `-trimpath` removes the absolute checkout path from the binary (file names in
  DWARF, panics, `runtime.Caller`) and from the build ID inputs; without it two
  checkouts in different directories give two binaries. This is the flag that
  matters most. https://pkg.go.dev/cmd/go#hdr-Compile_packages_and_dependencies
- `CGO_ENABLED=0`: no C compiler or libc enters the build, so the host's gcc
  version cannot change the bytes, and the result is static (distroless-ready).
- `-mod=readonly` (the default since Go 1.16, spelled out so an env `GOFLAGS`
  cannot flip it): the build fails rather than editing go.mod/go.sum, and
  go.sum pins every module hash, so the dependency set is part of the source.
  The module cache (`GOMODCACHE`) and build cache (`GOCACHE`) are content
  keyed: sharing them between two builds cannot change the output.
- `-buildvcs`: since Go 1.18 the binary embeds `vcs.revision`, `vcs.time` and
  `vcs.modified`. They are a pure function of the commit (vcs.time is the
  COMMIT time), so they are reproducible from a clean checkout; they only vary
  if the tree is dirty or built outside git (then `-buildvcs=false`).
- `-ldflags -X pkg.var=$(date)` is the classic self-inflicted break: a wall
  clock or hostname baked in. Use a commit time instead. `SOURCE_DATE_EPOCH`
  (reproducible-builds.org/docs/source-date-epoch) is the cross-tool convention
  for "the time to use"; the Go toolchain does not read it, so the build recipe
  must pass it into `-X` itself if a time is wanted at all.
  `-ldflags="-s -w"` (strip) is deterministic and shrinks the diff surface.

### Containers: two different questions

1. Is the BINARY reproducible? Yes with the flags above; this is what we check.
2. Is the IMAGE reproducible? Harder. Layer tarballs carry file mtimes, and
   `docker build` stamps config `created`; BuildKit supports
   `SOURCE_DATE_EPOCH` as a build arg and `--output type=oci,rewrite-timestamp=true`
   to clamp layer timestamps (https://docs.docker.com/build/ci/github-actions/reproducible-builds/),
   and base images must be digest-pinned (see security-image-pinning.md) or the
   base moves. Distroless/static bases help: nothing from apt enters.
3. `docker buildx build --provenance=mode=max --sbom=true` attaches a SLSA
   provenance attestation and an SBOM to the pushed image as OCI referrers
   (https://docs.docker.com/build/metadata/attestations/). `mode=max` records
   build args and the full Dockerfile, so keep secrets out of build args.
   Provenance is a CLAIM about how the image was built; reproducibility is what
   lets someone test the claim.

### SLSA and what the template's attestation is

SLSA v1.0 Build track: L1 provenance exists; L2 the build ran on a hosted
platform that signed the provenance (tampering after the build is detectable);
L3 the build is isolated and the signing material is out of reach of the user's
build steps (a forged provenance requires compromising the platform).
https://slsa.dev/spec/v1.0/levels
GitHub's `actions/attest-build-provenance` produces a Sigstore-signed (OIDC, no
stored key) SLSA provenance. GitHub's own statement: it reaches Build L2 when
called from an ordinary workflow, and L3 only when called from a reusable
workflow (the job that builds is isolated from the caller).
https://docs.github.com/en/actions/security-guides/using-artifact-attestations-to-establish-provenance-for-builds
The template's `attest-build` job in `.github/workflows/pr.yaml` is an ordinary
job, so by that statement it is **L2, not L3**. Reproducibility is orthogonal to
the levels (SLSA lists it as a way to strengthen verification, not a level):
it is what allows an independent party to confirm the L2 claim.

## What the template does (this change)

- `docker/Dockerfile` builds with `CGO_ENABLED=0
  go build -trimpath -mod=readonly -ldflags="-s -w ..."`; the Dockerfile notes
  that `BUILD_TIME` must be a commit time, never `$(date)`.
- `scripts/reproducible-build-check.sh` (`make repro-build-check`, in
  `check-fast`): copies the tree into two clean temp dirs with different paths,
  mtimes and TZ, builds the service binary in each, FAILs on a sha256
  difference, and FAILs if the Dockerfile's `go build` loses `-trimpath` or
  `CGO_ENABLED=0`. About 3 s warm, ~10 s for its selftest; the shared Go cache
  does not affect output. Its selftest proves RED for a dropped `-trimpath` and
  for a per-build value baked in by the linker.

## Honest limits

- Binary only, on the host toolchain and one GOOS/GOARCH; the image
  (layer timestamps, base digest, buildx attestations) is reported here, not
  required. Cross-host reproducibility (macOS vs CI Linux) is not claimed.
- A dependency with `go:generate` output or an embedded file that carries a
  time, or a build tag set the check does not pass (`REPRO_BUILD_EXTRA`), is
  outside what it sees.
- Same toolchain version is assumed: `go.mod`'s `toolchain` line, and the
  digest-pinned builder image, are what hold that.

## Follow-up (not done)

- The template's own `check-fast` does not lint its workflows: `actionlint` runs
  only in this repo's `fast` job (on the `<SERVICE>`-substituted template
  workflows), and no vendored fitness check in a generated repo runs it. A
  generated repo would need a pinned actionlint install (v1.7.7 here) plus a
  `make workflow-lint` target; filed as a follow-up, not cheap enough to add
  without a pinned-tool install path in the template.
- The `attest-build` job in `pr.yaml` keeps `go build -trimpath -o svc-bin`
  (the monorepo-root parity selftest pins that exact text); `-mod=readonly` is
  the default there anyway, and the check job proves the binary reproducible.
