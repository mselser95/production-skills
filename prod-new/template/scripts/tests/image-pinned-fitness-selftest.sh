#!/usr/bin/env bash
# image-pinned-fitness-selftest.sh -- prove scripts/image-pinned-fitness.sh can
# FAIL: drives the real script against crafted Dockerfiles / compose files, both
# directions.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/image-pinned-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
dg=$(printf 'a1%.0s' $(seq 32))   # 64 hex
fails=0

# run <name> <expect:0|1> <file-name> <content (printf format)>
run() {
  local name=$1 want=$2 fname=$3 body=$4 d="$tmp/$1"
  mkdir -p "$d"
  printf "$body" > "$d/$fname"
  local rc=0
  bash "$gate" "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1))
  else
    printf 'ok    %s\n' "$name"
  fi
}
run from-digest-ok     0 Dockerfile "FROM golang:1.26@sha256:${dg} AS b\nRUN true\n"
run from-notag-digest  0 Dockerfile "FROM golang@sha256:${dg}\n"
run from-scratch-ok    0 Dockerfile "FROM golang:1.26@sha256:${dg} AS b\nFROM scratch\nCOPY --from=b /x /x\n"
run from-alias-ok      0 Dockerfile "FROM golang:1.26@sha256:${dg} AS builder\nFROM builder\n"
run from-platform-ok   0 Dockerfile "FROM --platform=linux/amd64 golang:1.26@sha256:${dg}\n"
run from-var-ok        0 Dockerfile "ARG NODE_IMAGE\nFROM \${NODE_IMAGE}\n"
run from-vardef-ok     0 Dockerfile "FROM \${X:-golang:1@sha256:${dg}}\n"
run from-lower-ok      0 Dockerfile "from golang:1.26@sha256:${dg}\n"
run compose-ok         0 compose.yml "services:\n  db:\n    image: postgres:18@sha256:${dg}\n"
run compose-quoted-ok  0 docker-compose.yaml "services:\n  db:\n    image: \"postgres:18@sha256:${dg}\" # pg\n"
run from-tag-red       1 Dockerfile "FROM golang:1.26\n"
run from-latest-red    1 Dockerfile "FROM golang\n"
run from-trunc-red     1 Dockerfile "FROM golang:1.26@sha256:${dg%?}\n"
run from-long-red      1 Dockerfile "FROM golang:1.26@sha256:${dg}0\n"
run from-upper-red     1 Dockerfile "FROM golang:1.26@sha256:$(printf '%s' "$dg" | tr a-f A-F)\n"
run from-nosha-red     1 Dockerfile "FROM golang:1.26@${dg}\n"
run from-noat-red      1 Dockerfile "FROM golang:1.26-sha256:${dg}\n"
run from-vardef-red    1 Dockerfile "FROM \${X:-golang:1.26}\n"
run from-second-red    1 Dockerfile "FROM golang:1.26@sha256:${dg} AS b\nFROM gcr.io/distroless/static:nonroot\n"
run from-unknown-alias 1 Dockerfile "FROM golang:1.26@sha256:${dg} AS b\nFROM other\n"
run from-flag-red      1 Dockerfile "FROM --platform=linux/amd64 golang:1.26\n"
run compose-tag-red    1 compose.yml "services:\n  db:\n    image: postgres:18\n"
run compose-latest-red 1 docker-compose.yml "services:\n  db:\n    image: redis\n"
run compose-trunc-red  1 compose.override.yaml "services:\n  db:\n    image: postgres:18@sha256:${dg%?}\n"
run dockerfile-ext-red 1 app.Dockerfile "FROM alpine:3.20\n"
run dockerfile-sfx-red 1 Dockerfile.dev "FROM alpine:3.20\n"
# runsh: like run, plus a pinned Dockerfile beside, so only the .sh default decides the verdict
runsh() { local d="$tmp/$1"; mkdir -p "$d"; printf 'FROM golang:1.26@sha256:%s\n' "$dg" > "$d/Dockerfile"; run "$@"; }
runsh sh-default-ok      0 e2e.sh "image=\"\${E2E_PG_IMAGE:-postgres:17-alpine@sha256:${dg}}\"\n"
runsh sh-default-tag-red 1 e2e.sh "image=\"\${E2E_PG_IMAGE:-postgres:17-alpine}\"\n"
runsh sh-default-trunc-red 1 e2e.sh "image=\"\${E2E_PG_IMAGE:-postgres:17-alpine@sha256:${dg%?}}\"\n"
runsh sh-nodefault-ok    0 e2e.sh "image=\"\${E2E_PG_IMAGE}\"\n# \${X_IMAGE:-pg:17} is a comment\n"
runsh sh-bare-image-ok  0 e2e.sh "IMAGE=\"\${IMAGE:-svc-kill-durability:scenario}\"\n"
mkdir -p "$tmp/shmix"; printf 'FROM golang:1.26@sha256:%s\n' "$dg" > "$tmp/shmix/Dockerfile"; printf 'i="${PG_IMAGE:-postgres:17}"\n' > "$tmp/shmix/run.sh"
if bash "$gate" "$tmp/shmix" >/dev/null 2>&1; then printf 'FAIL  dockerfile-ok-but-shell-tag green\n' >&2; fails=$((fails+1)); else printf 'ok    dockerfile-ok-but-shell-tag red\n'; fi

mkdir -p "$tmp/empty"
if bash "$gate" "$tmp/empty" >/dev/null 2>&1; then printf 'FAIL  zero-files green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-files red\n'; fi
mkdir -p "$tmp/nofrom"; printf '# only a comment\nRUN true\n' > "$tmp/nofrom/Dockerfile"
if bash "$gate" "$tmp/nofrom" >/dev/null 2>&1; then printf 'FAIL  zero-from green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-from red\n'; fi
mkdir -p "$tmp/mixed"; printf 'FROM golang:1.26@sha256:%s\n' "$dg" > "$tmp/mixed/Dockerfile"; printf 'services:\n  a:\n    image: x:1\n' > "$tmp/mixed/compose.yml"
if bash "$gate" "$tmp/mixed" >/dev/null 2>&1; then printf 'FAIL  one-bad-of-two-files green\n' >&2; fails=$((fails+1)); else printf 'ok    one-bad-of-two-files red\n'; fi
mkdir -p "$tmp/skipped/node_modules/x"; printf 'FROM golang:1.26@sha256:%s\n' "$dg" > "$tmp/skipped/Dockerfile"; printf 'FROM alpine\n' > "$tmp/skipped/node_modules/x/Dockerfile"
if bash "$gate" "$tmp/skipped" >/dev/null 2>&1; then printf 'ok    vendored dir skipped\n'; else printf 'FAIL  vendored dir scanned\n' >&2; fails=$((fails+1)); fi

if [[ "$fails" -gt 0 ]]; then printf 'image-pinned-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; fi
printf 'image-pinned-fitness-selftest: all ok\n'
