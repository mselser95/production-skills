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
COPY gates/hardening-check.py ./gates/hardening-check.py
RUN cmake --preset release -DSVC_TESTS=OFF && cmake --build build/release --target service
# The binary this stage ships is read here, in the same build: PIE, full RELRO, non-executable stack, stack protector,
# fortify, branch protection and the flags of every translation unit (gates/hardening-check.py, the check `make hardening` runs).
RUN python3 gates/hardening-check.py build/release/service build/release

FROM ${RUNTIME_IMAGE}
COPY --from=build /src/build/release/service /app/service
USER 65532:65532
EXPOSE 8080
ENV SVC_HOST=0.0.0.0
STOPSIGNAL SIGTERM
ENTRYPOINT ["/app/service"]
