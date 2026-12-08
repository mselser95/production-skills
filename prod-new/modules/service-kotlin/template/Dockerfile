# Two stages. Build: the pinned JDK image, dependencies from the lock with checksum verification.
# Runtime: the pinned distroless Java image (no shell, no package manager) as its non-root user.
# Build with: docker build --build-arg JDK_IMAGE="$(sed -n 's/^JDK_IMAGE=//p' image.lock)" \
#                          --build-arg RUNTIME_IMAGE="$(sed -n 's/^RUNTIME_IMAGE=//p' image.lock)" .
ARG JDK_IMAGE
ARG RUNTIME_IMAGE
FROM ${JDK_IMAGE} AS build
WORKDIR /src
COPY gradlew settings.gradle.kts build.gradle.kts gradle.properties gradle.lockfile settings-gradle.lockfile buildscript-gradle.lockfile ./
COPY gradle ./gradle
COPY src/main ./src/main
RUN ./gradlew --no-daemon --console=plain installDist

FROM ${RUNTIME_IMAGE}
WORKDIR /app
COPY --from=build /src/build/install/<SERVICE>/lib /app/lib
USER nonroot
EXPOSE 8080
ENV SVC_HOST=0.0.0.0
STOPSIGNAL SIGTERM
# Container-aware heap, exit on OOM so the orchestrator restarts a clean process, no JIT surprises.
ENTRYPOINT ["/usr/bin/java", "-XX:MaxRAMPercentage=75", "-XX:+ExitOnOutOfMemoryError", "-XX:+UseSerialGC", "-Djava.security.egd=file:/dev/urandom", "-cp", "/app/lib/*", "service.shell.MainKt"]
