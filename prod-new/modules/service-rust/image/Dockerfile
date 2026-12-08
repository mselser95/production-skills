# syntax=docker/dockerfile:1
# The gate image of this unit: the official Rust image (pinned by digest) plus the components of rust-toolchain.toml and cargo-deny
# (pinned by the sha256 of its release archive). Build ONLY through gates/in-rust.sh --build-image, which passes the build args
# from image.lock. Nothing here runs at gate time: the gates start this image with no network (except the two that need one).
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
ARG BASE_IMAGE
ARG RUST_VERSION
ARG CARGO_DENY_VERSION
ARG CARGO_DENY_ARCH
ARG CARGO_DENY_SHA256
ARG DOCKERFILE_SHA256
ADD --checksum=sha256:${CARGO_DENY_SHA256} https://github.com/EmbarkStudios/cargo-deny/releases/download/${CARGO_DENY_VERSION}/cargo-deny-${CARGO_DENY_VERSION}-${CARGO_DENY_ARCH}-unknown-linux-musl.tar.gz /tmp/cargo-deny.tar.gz
# The three components the unit's rust-toolchain.toml lists, at the toolchain the base ships (a mismatch fails the build, not a gate).
RUN set -eu; \
    [ "$(rustc --version | cut -d' ' -f2)" = "${RUST_VERSION}" ]; \
    rustup component add clippy rustfmt; \
    rustup target add thumbv7em-none-eabi; \
    tar -xzf /tmp/cargo-deny.tar.gz -C /tmp; \
    install -m 0755 "/tmp/cargo-deny-${CARGO_DENY_VERSION}-${CARGO_DENY_ARCH}-unknown-linux-musl/cargo-deny" /usr/local/bin/cargo-deny; \
    rm -rf /tmp/cargo-deny* ; \
    [ "$(cargo-deny --version | cut -d' ' -f2)" = "${CARGO_DENY_VERSION}" ]; \
    chmod -R a+rX /usr/local/rustup /usr/local/cargo
LABEL io.prod.service-rust.base-image="${BASE_IMAGE}" \
      io.prod.service-rust.cargo-deny-sha256="${CARGO_DENY_SHA256}" \
      io.prod.service-rust.dockerfile-sha256="${DOCKERFILE_SHA256}"
