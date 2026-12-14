# Security front: known-vulnerability gate (govulncheck + grype, expiring allowlist)

## Why (research, own words)

Pinning (actions, images, Dependabot) fixes WHAT we build from; it says nothing
about whether those bytes contain a published flaw. Three tool families answer
"is something known-bad in here", and they differ in what they can see:

- **govulncheck** (Go team). Reads the Go vulnerability database and does a
  call-graph analysis of THIS module: a finding is reported as called only when
  a vulnerable function is reachable from our code, otherwise it is listed as
  "present but not called". That is why it has few false positives and why it
  is already the template's blocking gate (`pr.yaml` / `ci.yaml` `govulncheck`
  jobs, and the `vuln-scan` row of verify-standard). Blind spot: Go source
  only. It cannot see OS packages in an image, and "not called" can become
  "called" on the next refactor. https://go.dev/doc/security/vuln/ ,
  https://pkg.go.dev/golang.org/x/vuln/cmd/govulncheck
- **osv-scanner** (Google). Matches lockfiles / SBOMs (CycloneDX, SPDX) against
  OSV.dev, which aggregates GHSA, the Go DB, Debian and others; v2 has an
  optional Go call analysis. It has no built-in severity threshold or
  known-exploited signal, so a gate on "High and fixable" has to be built over
  its JSON. https://google.github.io/osv-scanner/
- **grype** (Anchore) and **trivy** (Aqua). Scan an SBOM, an image or a
  directory against their own DBs; both see OS packages. grype's JSON carries,
  per match, severity, fix state and versions, the CISA Known-Exploited-
  Vulnerabilities list (`knownExploited`) and EPSS, which is exactly the input a
  "fixable or known-exploited High/Critical" rule needs, and it consumes the
  SBOM format syft (already pinned in this template) produces.
  https://github.com/anchore/grype , https://trivy.dev/
  Both over-report on a source tree (a go.mod lists modules a build may never
  link), which is the reason they are not the only tool here.

## Pick

| Layer | Tool | Where | Verdict rule |
|---|---|---|---|
| Go code, reachability | `govulncheck ./...` v1.7.0 | `pr.yaml` + `ci.yaml` `govulncheck`, verify-standard `vuln-scan` row (unchanged) | any CALLED vulnerability FAILs |
| Presence: Go modules (source SBOM) + final-stage base image | grype v0.122.1 over syft v1.54.1 CycloneDX, via `scripts/vuln-scan.sh` | `make vuln-scan` in the `vuln-scan` job of `pr.yaml`, `ci.yaml`, `nightly.yaml`, and the monorepo root workflow's Go leg (the parity selftest demands it: the leg keys on `make <target>`) | `scripts/vuln-gate.sh` |

Why grype and not osv-scanner/trivy: syft is already pinned here and the two
share a vendor and format; its JSON has fix state and KEV without a second data
source; OS packages are covered. govulncheck stays the reachability authority,
so grype's false positives are bounded by an allowlist rather than trusted.
Not chosen is not "worse": osv-scanner would be a fine swap behind the same
`vuln-gate.sh` if its output were mapped to the same fields.

govulncheck is NOT added to `make check-fast`: it needs the network (vuln DB)
and a `go install`, and check-fast is hermetic. What check-fast does run is
`make vuln-gate`: the gate's selftest plus validation of `.vuln-allowlist.tsv`,
so an entry that lapses breaks the build on the day it lapses.

## The rule (`scripts/vuln-gate.sh`)

A match BLOCKS when severity is High or Critical AND it is actionable: a fix
exists, or grype lists it as known-exploited. An unfixed, not-known-exploited
High/Critical is printed as a warning (blocking on it teaches everyone to
allowlist everything). Matches are keyed by advisory id and every related id, so
allowlisting the CVE covers the GHSA/GO entries that point at it.

Allowlist `.vuln-allowlist.tsv`, tab-separated `id  reason  expires`:

- no reason, wrong column count, a glob or package name as id, an unreal date,
  a duplicate id: FAIL,
- expiry before today: FAIL (EXPIRED),
- expiry more than 30 days from today: FAIL,
- an entry that matches no current finding: warning only (delete it),
- validated on every run, even with zero findings, and by `make vuln-gate` in
  check-fast.

It also fails closed: not JSON, no `.matches`, or a DB the scanner marks
invalid (`.descriptor.db.status.valid`) exits 1.

## Pins and permissions

- syft and grype are installed by `scripts/vuln-scan.sh` from anchore's
  `install.sh` fetched at the release tag's COMMIT (grype v0.122.1 =
  `8f3ddeddc4a4ed6314248aaf0a7c510f98db8882`, syft v1.54.1 =
  `b254e6d92f28c3868a755f62fb3ca8f26e9fee76`), with the version passed explicitly.
  install.sh verifies the archive sha256 against the release's checksums file.
  Honest limit: that file comes from the same release, so this catches
  corruption and a swapped archive, not a compromised release.
- Jobs are read-only (workflow `permissions: contents: read`, no job override);
  actions are SHA-pinned; the report is uploaded as an artifact.

## Not proven / limits

- grype downloads its DB at run time: the same commit can go red tomorrow
  (that is the point of the nightly job, and also a source of unrelated red).
  A DB fetch failure fails the job; there is no retry.
- The source SBOM lists go.mod modules, not what the binary links: expect
  findings govulncheck calls "not called". Allowlist with the reason.
- The built image itself (the compiled binary layer) is not scanned: the OCI
  tar `docker-build` exports is not handed to grype, since its attestation
  manifests were not verified to be readable by `oci-archive:`; the binary's
  modules are covered by the source SBOM, the OS layer by the base image scan.
- Only the final `FROM` of `docker/Dockerfile` is scanned.
- Severity is the DB's (grype picks one per advisory), not a CVSS recomputed
  for our deployment.

## Measured on the instantiated template (2026-12-14)

- `govulncheck ./...` v1.7.0 on a fresh instantiation: REAL findings, not green:
  21 called vulnerabilities (stdlib net/http, crypto/tls, html/template ... fixed
  in go1.26.12; golang.org/x/net v0.57.0 -> v0.64.0; otel v1.45.0 -> v1.47.0;
  grpc v1.83.0 -> v1.83.1) with the local toolchain go1.26.6 = go.mod's `go`
  line. So the template's own deps and `go 1.26.6` are stale: a scaffolded repo's
  existing govulncheck job is red today. Fixed 2026-12-14: template go.mod/go.sum now go 1.26.12, x/net v0.64.0, otel v1.47.0,
  grpc v1.83.2 (grype blocks 1.83.1); Dockerfile golang:1.26 digest already is 1.26.12.
  Fresh events+crud: govulncheck 0 called, vuln-scan 0 matches.
- `scripts/vuln-scan.sh` end to end (real syft/grype, network): 17 matches,
  9 blocking (x/net Critical/High, grpc High), exit 1; with those ids allowlisted
  (10-day expiry) 0 blocking, exit 0.
- Selftest mutations (each turned the named case RED): expiry check, 30-day cap,
  blank reason, fixed-blocks, KEV-blocks, DB-valid, severity filter.
