# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The Flutter toolchain image of this unit: Debian (pinned by digest) plus Google's own Flutter archive (pinned by sha256).
# Build only through gates/in-flutter.sh --build-image (it passes the three build args from image.lock). The Android SDK, a JDK and
# Xcode are NOT in this image on purpose: see the README ("What was built").
ARG BASE_IMAGE
FROM ${BASE_IMAGE} AS fetch
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
ARG DEBIAN_INRELEASE_SHA256
# apt reads a DATED snapshot of Debian's signed archive over https (image.lock), and the InRelease index apt fetched is pinned by sha256 and checked
# before anything is installed. `Check-Valid-Until "false"` is needed only because a dated snapshot is necessarily past its validity window; it is
# safe HERE because the hash pin below fixes the exact signed index, so an attacker cannot serve an older (or any other) one.
# The slim base has no CA bundle, so the very first update cannot verify TLS: it runs with peer verification off, and carries no trust, because
# its InRelease is checked against the pin before ca-certificates is installed from it. Every later fetch verifies TLS.
RUN rm -f /etc/apt/sources.list.d/debian.sources \
 && printf 'Types: deb\nURIs: https://snapshot.debian.org/archive/debian/%s/\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n' "$DEBIAN_SNAPSHOT" > /etc/apt/sources.list.d/debian.sources \
 && printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99snapshot \
 && apt-get -o Acquire::https::Verify-Peer=false -o Acquire::https::Verify-Host=false update \
 && echo "$DEBIAN_INRELEASE_SHA256  $(ls /var/lib/apt/lists/*_dists_trixie_InRelease)" | sha256sum -c - \
 && apt-get -o Acquire::https::Verify-Peer=false -o Acquire::https::Verify-Host=false install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && apt-get update \
 && echo "$DEBIAN_INRELEASE_SHA256  $(ls /var/lib/apt/lists/*_dists_trixie_InRelease)" | sha256sum -c -
RUN apt-get install -y --no-install-recommends xz-utils && rm -rf /var/lib/apt/lists/*
ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz /flutter.tar.xz
# World-writable on purpose: the container runs as the CALLER's uid (any), and the tool writes stamps and a lock under bin/cache. The container is
# removed after every run, so the writable layer is never shared.
RUN tar -xJf /flutter.tar.xz -C /opt && rm /flutter.tar.xz && chmod -R a+rwX /opt/flutter

FROM ${BASE_IMAGE}
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
ARG DEBIAN_INRELEASE_SHA256
# apt reads a DATED snapshot of Debian's signed archive over https (image.lock), and the InRelease index apt fetched is pinned by sha256 and checked
# before anything is installed. `Check-Valid-Until "false"` is needed only because a dated snapshot is necessarily past its validity window; it is
# safe HERE because the hash pin below fixes the exact signed index, so an attacker cannot serve an older (or any other) one.
# The slim base has no CA bundle, so the very first update cannot verify TLS: it runs with peer verification off, and carries no trust, because
# its InRelease is checked against the pin before ca-certificates is installed from it. Every later fetch verifies TLS.
RUN rm -f /etc/apt/sources.list.d/debian.sources \
 && printf 'Types: deb\nURIs: https://snapshot.debian.org/archive/debian/%s/\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n' "$DEBIAN_SNAPSHOT" > /etc/apt/sources.list.d/debian.sources \
 && printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99snapshot \
 && apt-get -o Acquire::https::Verify-Peer=false -o Acquire::https::Verify-Host=false update \
 && echo "$DEBIAN_INRELEASE_SHA256  $(ls /var/lib/apt/lists/*_dists_trixie_InRelease)" | sha256sum -c - \
 && apt-get -o Acquire::https::Verify-Peer=false -o Acquire::https::Verify-Host=false install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && apt-get update \
 && echo "$DEBIAN_INRELEASE_SHA256  $(ls /var/lib/apt/lists/*_dists_trixie_InRelease)" | sha256sum -c -
LABEL org.opencontainers.image.title="mobile-flutter toolchain" \
      dev.flutter.version="${FLUTTER_VERSION}" \
      dev.flutter.archive.sha256="${FLUTTER_ARCHIVE_SHA256}"
RUN apt-get install -y --no-install-recommends bash git curl unzip xz-utils zip libglu1-mesa && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 1000 --create-home --shell /bin/bash flutter
COPY --from=fetch --chown=1000:1000 /opt/flutter /opt/flutter
USER 1000:1000
ENV PATH=/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:${PATH} \
    FLUTTER_SUPPRESS_ANALYTICS=true CI=true
# Everything the Flutter tool downloads or builds on first use is verified (image/precache-verify.sh runs the first-use commands itself, and takes the
# sha256 of the delta of bin/cache, modes included, no timestamps; a file outside the expected set, a vanished file or a missing directory fails the
# build). The first flutter command already fetches the web SDK, so a check that only wrapped `flutter precache` would see nothing.
# CACHE_BUST only lets a test force a from-scratch run.
COPY precache-verify.sh /usr/local/bin/precache-verify.sh
ARG CACHE_BUST=
ARG PRECACHE_TREE_SHA256
RUN --network=none /usr/local/bin/precache-verify.sh "$PRECACHE_TREE_SHA256"
