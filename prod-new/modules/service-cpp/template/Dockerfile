# Two stages. Build: the pinned Clang image, the release preset (hardening flags), no tests. Runtime: the pinned distroless
# cc image (libstdc++ and libgcc, no shell, no package manager) as its non-root user.
# Build with: docker build --build-arg CLANG_IMAGE="$(sed -n 's/^CLANG_IMAGE=//p' image.lock)" \
#                          --build-arg RUNTIME_IMAGE="$(sed -n 's/^RUNTIME_IMAGE=//p' image.lock)" .
ARG CLANG_IMAGE
ARG RUNTIME_IMAGE
FROM ${CLANG_IMAGE} AS build
WORKDIR /src
COPY CMakeLists.txt CMakePresets.json ./
COPY cmake ./cmake
COPY src ./src
RUN cmake --preset release -DSVC_TESTS=OFF && cmake --build build/release --target service

FROM ${RUNTIME_IMAGE}
COPY --from=build /src/build/release/service /app/service
USER 65532:65532
EXPOSE 8080
ENV SVC_HOST=0.0.0.0
STOPSIGNAL SIGTERM
ENTRYPOINT ["/app/service"]
