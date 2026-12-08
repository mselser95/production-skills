# Two stages. Build: the pinned Elixir/OTP image, dependencies from mix.lock (Hex verifies each package against the
# lock's checksums). Runtime: the slim image of the same Elixir/OTP release, as a non-root user.
# Build with: docker build --build-arg ELIXIR_IMAGE="$(sed -n 's/^ELIXIR_IMAGE=//p' image.lock)" \
#                          --build-arg RUNTIME_IMAGE="$(sed -n 's/^RUNTIME_IMAGE=//p' image.lock)" .
ARG ELIXIR_IMAGE
ARG RUNTIME_IMAGE
FROM ${ELIXIR_IMAGE} AS build
ENV MIX_ENV=prod
WORKDIR /src
COPY mix.exs mix.lock image.lock ./
COPY gates/install-tools.sh ./gates/install-tools.sh
RUN sh gates/install-tools.sh && mix deps.get --only prod --check-locked
COPY lib ./lib
RUN mix release --path /out

FROM ${RUNTIME_IMAGE}
WORKDIR /app
COPY --from=build /out /app
USER 65532:65532
EXPOSE 8080
ENV SVC_HOST=0.0.0.0 HOME=/tmp
STOPSIGNAL SIGTERM
ENTRYPOINT ["/app/bin/service"]
CMD ["start"]
