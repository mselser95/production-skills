# syntax=docker/dockerfile:1
# The Flutter toolchain image of this unit: Debian (pinned by digest) plus Google's own Flutter archive (pinned by sha256).
# Build only through gates/in-flutter.sh --build-image (it passes the three build args from image.lock). The Android SDK, a JDK and
# Xcode are NOT in this image on purpose: see the README ("What was built").
ARG BASE_IMAGE
FROM ${BASE_IMAGE} AS fetch
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
# apt reads a dated snapshot of Debian's signed archive (image.lock), so the same packages come every build; the archive keyring still verifies them.
RUN rm -f /etc/apt/sources.list.d/debian.sources \
 && printf 'Types: deb\nURIs: http://snapshot.debian.org/archive/debian/%s/\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n' "$DEBIAN_SNAPSHOT" > /etc/apt/sources.list.d/debian.sources \
 && printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99snapshot
RUN apt-get update && apt-get install -y --no-install-recommends xz-utils ca-certificates && rm -rf /var/lib/apt/lists/*
ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz /flutter.tar.xz
# World-writable on purpose: the container runs as the CALLER's uid (any), and the tool writes stamps and a lock under bin/cache. The container is
# removed after every run, so the writable layer is never shared.
RUN tar -xJf /flutter.tar.xz -C /opt && rm /flutter.tar.xz && chmod -R a+rwX /opt/flutter

FROM ${BASE_IMAGE}
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
# apt reads a dated snapshot of Debian's signed archive (image.lock), so the same packages come every build; the archive keyring still verifies them.
RUN rm -f /etc/apt/sources.list.d/debian.sources \
 && printf 'Types: deb\nURIs: http://snapshot.debian.org/archive/debian/%s/\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n' "$DEBIAN_SNAPSHOT" > /etc/apt/sources.list.d/debian.sources \
 && printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99snapshot
LABEL org.opencontainers.image.title="mobile-flutter toolchain" \
      dev.flutter.version="${FLUTTER_VERSION}" \
      dev.flutter.archive.sha256="${FLUTTER_ARCHIVE_SHA256}"
RUN apt-get update && apt-get install -y --no-install-recommends bash git curl unzip xz-utils zip ca-certificates libglu1-mesa && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 1000 --create-home --shell /bin/bash flutter
COPY --from=fetch --chown=1000:1000 /opt/flutter /opt/flutter
USER 1000:1000
ENV PATH=/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:${PATH} \
    FLUTTER_SUPPRESS_ANALYTICS=true CI=true
RUN git config --global --add safe.directory /opt/flutter \
 && flutter config --no-analytics --no-cli-animations >/dev/null \
 && dart --disable-analytics >/dev/null \
 && flutter precache --web --no-android --no-ios --no-linux --no-macos --no-windows --no-fuchsia \
 && flutter --version
# `flutter precache` downloads the web SDK and the engine artefacts over https with no hash of its own. The sha256 of the whole downloaded tree
# (the file hashes, sorted by path, hashed again) is recorded in image.lock and checked here: a changed artefact fails the build.
ARG PRECACHE_TREE_SHA256
RUN cd /opt/flutter/bin/cache \
 && actual="$(for d in flutter_web_sdk artifacts; do find "$d" -type f; done | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1)" \
 && test "$actual" = "$PRECACHE_TREE_SHA256" || { echo "precache tree hash is $actual, image.lock says $PRECACHE_TREE_SHA256" >&2; exit 1; }
