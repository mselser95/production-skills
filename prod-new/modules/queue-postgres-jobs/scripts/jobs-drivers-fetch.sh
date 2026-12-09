#!/usr/bin/env bash
# jobs-drivers-fetch.sh - the ONE step of the driver lane that needs the network: fills the offline caches the lane installs from.
#
#   JOBS_DRIVER_IMAGE=<ref> jobs-drivers-fetch.sh
#
# JOBS_DRIVER_IMAGE: an image that has Go (1.25+) and Python 3 (3.14), by digest (`repo@sha256:...`) or image id (`sha256:...`).
# JOBS_DRIVER_CACHE: where the caches go (default ~/.cache/queue-postgres-jobs-drivers): gomod/ (the Go module cache) and wheelhouse/.
# Go modules are verified against jobs/go/pgx/go.sum by `go mod download`; wheels against the hashes of jobs/py/requirements.txt by
# `pip download --require-hashes`: a changed or substituted artifact fails here, not later. The lane itself then runs with no network.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
mod="$here/.."
image="${JOBS_DRIVER_IMAGE:-}"
[[ $image =~ ^(.+@)?sha256:[0-9a-f]{64}$ ]] || { echo "jobs-drivers-fetch: JOBS_DRIVER_IMAGE must be a digest ref or an image id (sha256:...)"; exit 2; }
cache="${JOBS_DRIVER_CACHE:-$HOME/.cache/queue-postgres-jobs-drivers}"
mkdir -p "$cache/gomod" "$cache/wheelhouse"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/jobsfetch.XXXXXX")"; trap 'rm -rf "$scratch"' EXIT
cp -R "$mod/jobs" "$scratch/jobs"; chmod -R a+rwX "$scratch"   # the build cache keys on the source path: warm it at the path the lane uses (/w/jobs)
docker run --init --rm --cpus 2 --user 1000:1000 --network bridge -e HOME=/tmp -e GOMODCACHE=/cache/gomod -e GOFLAGS=-modcacherw \
  -e GOCACHE=/cache/gobuild -v "$cache:/cache" -v "$scratch:/w" -w /w/jobs/go/pgx "$image" \
  sh -c 'go mod download && go build ./... && go vet -tags live ./... && go test -tags live -count=1 -c -o /tmp/warm.test ./... && cd /w/jobs/py && pip download -q --require-hashes --no-deps -r requirements.txt -d /cache/wheelhouse' || { echo "jobs-drivers-fetch: FAIL"; exit 1; }
echo "jobs-drivers-fetch: ok ($cache)"
