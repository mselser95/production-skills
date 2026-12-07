# Three stages from ONE pinned base (image.lock PHP_IMAGE): `dev` runs the gates (adds mbstring for PHPUnit
#), `vendor` resolves the production dependency set from the lock, `runtime` is the
# service: FrankenPHP in worker mode, non-root, read-only root filesystem friendly.
# Build: docker build --target runtime \
#   --build-arg PHP_IMAGE="$(sed -n 's/^PHP_IMAGE=//p' image.lock)" \
#   --build-arg COMPOSER_IMAGE="$(sed -n 's/^COMPOSER_IMAGE=//p' image.lock)" .
ARG PHP_IMAGE
ARG COMPOSER_IMAGE
FROM ${COMPOSER_IMAGE} AS composer

FROM ${PHP_IMAGE} AS dev
# mbstring: PHPUnit requires it. Coverage driver: Xdebug built from a PINNED commit of its master branch, because
# no release and no pcov built against PHP 8.6.0 on 2026-12-07 (PRACTICES.md). Gates only; the runtime stage has
# neither. Replace with `xdebug` (a release) as soon as one builds.
ARG XDEBUG_COMMIT=61a5212380bbd6f4f173ac4b869ba43fc8f5168f
ARG XDEBUG_SHA256=8631c07be81319b21ddf1c345d4ffe6340f32566544b63b5b7617f76cc4b760f
RUN wget -qO /tmp/xdebug.tgz "https://codeload.github.com/xdebug/xdebug/tar.gz/${XDEBUG_COMMIT}" \
 && echo "${XDEBUG_SHA256}  /tmp/xdebug.tgz" | sha256sum -c - && rm /tmp/xdebug.tgz \
 && install-php-extensions mbstring xdebug/xdebug@${XDEBUG_COMMIT}
ENV XDEBUG_MODE=off
# Gates only: a killed property-test mutant reports a very large failure and exhausted the CLI default of 128M, which
# Infection counted as an ERRORED mutant (an unknown, not a kill). The runtime stage keeps its own php.ini.
RUN echo "memory_limit=512M" > /usr/local/etc/php/conf.d/zz-dev.ini
COPY --from=composer /usr/bin/composer /usr/local/bin/composer
ENV COMPOSER_ALLOW_SUPERUSER=0 COMPOSER_NO_INTERACTION=1 COMPOSER_HOME=/tmp/composer
WORKDIR /app

FROM ${PHP_IMAGE} AS vendor
COPY --from=composer /usr/bin/composer /usr/local/bin/composer
WORKDIR /app
COPY composer.json composer.lock ./
COPY src ./src
RUN composer install --no-dev --no-interaction --no-progress --no-scripts --prefer-dist --classmap-authoritative

FROM ${PHP_IMAGE} AS runtime
RUN addgroup -S -g 10001 app && adduser -S -u 10001 -G app -h /nonexistent -s /sbin/nologin app \
 && setcap -r /usr/local/bin/frankenphp \
 && mkdir -p /data/caddy /config/caddy && chown -R app:app /data /config
COPY docker/php-prod.ini /usr/local/etc/php/conf.d/zz-prod.ini
COPY docker/Caddyfile /etc/frankenphp/Caddyfile
WORKDIR /app
COPY --from=vendor --chown=root:root /app/vendor ./vendor
COPY --chown=root:root composer.json ./
COPY --chown=root:root src ./src
COPY --chown=root:root public ./public
ENV SERVER_NAME=:8080 XDG_DATA_HOME=/data XDG_CONFIG_HOME=/config
USER app
EXPOSE 8080
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s CMD ["php","-r","exit(@file_get_contents('http://127.0.0.1:8080/healthz')===false?1:0);"]
CMD ["frankenphp","run","--config","/etc/frankenphp/Caddyfile"]
