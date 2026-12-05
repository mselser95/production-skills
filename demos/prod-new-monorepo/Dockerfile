# The image the demo runs in: every tool run-demo.sh needs, each pinned. No `latest`, no floating tag.
#   docker build -t pnm-demo:1 demos/prod-new-monorepo
# apt packages are pinned to the bookworm versions below; when the archive retires one (a security update), the build fails
# loudly and the pin is bumped here, which is the point.
# Base digests are the registry digests of node:26-bookworm and golang:1.26.6 (the tag is kept for the reader; the digest is what is pulled).
FROM golang:1.26.6@sha256:0d1d3a794be25f809dd2cb3160d8c73276c4056a9f8242a138e908ddeee7b6b6 AS go
FROM node:26-bookworm@sha256:9f86aa4ebc43c4d83c6c53ed61ec5b969a5204c6c59af9ff36a1d566b9b6218f
COPY --from=go /usr/local/go /usr/local/go
ENV PATH=/usr/local/go/bin:$PATH CGO_ENABLED=1
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3=3.11.2-1+b1 python3-yaml=6.0-3+b2 gcc=4:12.2.0-3 libc6-dev=2.36-9+deb12u14 \
      git=1:2.39.5-0+deb12u3 make=4.3-4.1 ca-certificates=20250419~deb12u2 bash=5.2.15-2+b13 \
 && rm -rf /var/lib/apt/lists/* \
 && npm i -g pnpm@10.34.3
RUN GOBIN=/usr/local/bin GOCACHE=/tmp/gc GOPATH=/tmp/gp go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.12.2 \
 && rm -rf /tmp/gc /tmp/gp
USER node
