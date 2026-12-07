# Runtime image: the slim pinned Ruby image (image.lock RUBY_IMAGE), production gems only, built in a
# build stage that has the compiler, a non-root numeric user, read-only-root-FS friendly (nothing writes
# outside /tmp). Build with:
#   docker build --build-arg RUBY_BUILD_IMAGE="$(sed -n 's/^RUBY_BUILD_IMAGE=//p' image.lock)" \
#                --build-arg RUBY_IMAGE="$(sed -n 's/^RUBY_IMAGE=//p' image.lock)" .
ARG RUBY_BUILD_IMAGE
ARG RUBY_IMAGE

FROM ${RUBY_BUILD_IMAGE} AS build
ENV BUNDLE_FROZEN=true BUNDLE_WITHOUT=development:test BUNDLE_PATH=/app/vendor/bundle BUNDLE_DISABLE_VERSION_CHECK=true
WORKDIR /app
COPY .ruby-version Gemfile Gemfile.lock ./
RUN bundle install --jobs 2 --quiet \
 && rm -rf vendor/bundle/ruby/*/cache vendor/bundle/ruby/*/gems/*/test vendor/bundle/ruby/*/gems/*/spec

FROM ${RUBY_IMAGE}
ENV BUNDLE_FROZEN=true BUNDLE_WITHOUT=development:test BUNDLE_PATH=/app/vendor/bundle BUNDLE_DISABLE_VERSION_CHECK=true \
    BUNDLE_APP_CONFIG=/tmp/bundle RUBY_YJIT_ENABLE=1 MALLOC_ARENA_MAX=2 SVC_HOST=0.0.0.0
RUN groupadd --system --gid 10001 app && useradd --system --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app
WORKDIR /app
COPY --from=build --chown=10001:10001 /app/vendor ./vendor
COPY --chown=10001:10001 .ruby-version Gemfile Gemfile.lock config.ru ./
COPY --chown=10001:10001 config ./config
COPY --chown=10001:10001 lib ./lib
USER 10001:10001
EXPOSE 8080
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s CMD ["ruby","-rnet/http","-e","exit(Net::HTTP.get_response(URI('http://127.0.0.1:8080/healthz')).is_a?(Net::HTTPOK) ? 0 : 1)"]
CMD ["bundle","exec","puma","-C","config/puma.rb"]
