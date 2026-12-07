# <SERVICE>

A PHP 8.6 service born at the production standard: three zones (`src/Core`, `src/Orchestration`, `src/Shell`), PSR-15 over
FrankenPHP worker mode, OpenTelemetry traces and metrics, health and readiness, config validated once at start. The example
capability is a units ledger (deposit, withdraw, balance) so every gate has something real to guard. Owner: <OWNER>.

## Gates

`make check-fast` (cheap): hermetic structure check (`preflight`), `composer install` from `composer.lock`, `composer validate
--strict`, PHP-CS-Fixer (check mode), PHPStan at level `max` (strict rules, PHPUnit and deprecation extensions, no baseline),
Deptrac (the zone graph), PHPUnit (unit with property tests, contract, architecture). After the install nothing needs the
network: `IN_PHP_NETWORK=none make stan test` is a supported run.

`make verify` (presubmit): check-fast, Infection (MSI 90, covered MSI 95 on the domain zones), `composer audit --locked`
(network, fails closed), and the runtime image (builds from the lock, runs as uid 10001). Every recipe runs in the PHP image
pinned by digest in `image.lock` through `gates/in-php.sh`; `PHP_NATIVE=1` runs in the current environment (CI).
Not gated: coverage thresholds other than the mutation score; the shell zone is outside the mutation scope (HTTP behaviour is
covered by example tests and the contract test).

## Runtime model

FrankenPHP in worker mode: the application boots once and serves many requests in one process, with ONE worker thread
(`docker/Caddyfile`, `num 1`) so the in-memory metrics and the in-memory ledger are single and consistent. State leaks
between requests by design: the shell keeps no per-request state in properties (`RequestState` lives in a request attribute),
and the worker exits after `APP_MAX_REQUESTS` requests so a slow leak is bounded. On SIGTERM FrankenPHP stops accepting and
drains in-flight requests for `grace_period 10s`; the worker has no hook to flip readiness first, so `/readyz` turns 503 only
once the worker is draining (`register_shutdown_function`); put the orchestrator's own pre-stop delay in front of it.

## Endpoints

`GET /healthz` liveness, `GET /readyz` readiness, `GET /metrics` Prometheus text, `GET /v1/balance`,
`POST /v1/deposit` and `POST /v1/withdraw` (`Authorization: Bearer <APP_AUTH_TOKEN>`, body `{"id": string, "amount": int}`).
A request's `traceparent` header is continued and answered; spans go to the injected exporter (no network exporter is wired,
add `open-telemetry/exporter-otlp` behind the same `SpanExporterInterface`).

## Configuration

Read in one place (`src/Shell/Config.php`), validated at start; an error names the variable and never the value.

| Variable | Meaning | Default |
|---|---|---|
| `APP_AUTH_TOKEN` | bearer token for writes, 16 to 256 bytes, required | none |
| `APP_REVISION` | build revision, the `revision` label of `svc_build_info` | `dev` |
| `APP_MAX_BODY_BYTES` | request body limit (413 above), 1 to 1048576 | 4096 |
| `APP_MAX_REQUESTS` | requests per worker before it restarts, 1 to 1000000 | 1000 |

## Adding things

A dependency: add it to `composer.json` as `^X.Y.Z`, run `composer update <name>` in the dev image, commit `composer.lock`;
`make preflight` refuses a stale lock, a framework, a plugin that is not listed as `false`, or a dev version. A zone file:
Core imports nothing outside `App\Core`, Orchestration only Core. A metric or span: add it to `observability/*.yaml`; the
contract test compares both directions.

## Changing the unit

Most files are PINNED by sha256 in the check (`Makefile`, `unit.mk`, `Dockerfile`, `image.lock`, `.gitignore`, `gates/*`, the
workflow, `docker/*`, `phpstan.neon`, `deptrac.yaml`, `infection.json5`, `phpunit.xml.dist`, the formatter config, the
FrankenPHP stub): a parser cannot close every construct of make, Dockerfile and YAML, a hash closes all of them. Any edit
fails `make preflight` with "pinned infrastructure". After a DELIBERATE edit run `scripts/service-php-repin.sh` and commit
the changed pin in the same change; the diff of that one script output is the review surface (protect `gates/`, the workflow
and `scripts/` with CODEOWNERS and branch protection; the code cannot enforce that part).

* Add or bump a dependency: edit `require` / `require-dev` in `composer.json` as `^X.Y.Z`, then
  `PHP_NATIVE=0 gates/in-php.sh composer update --lock <name>`, commit `composer.lock`. Plugins stay `false` in `allow-plugins`.
* Add a source file: put it under `src/Core`, `src/Orchestration` or `src/Shell` (PSR-4, namespace `App\<Zone>\...`, strict
  types); Core imports nothing outside `App\Core`. Add a test under `tests/Unit`, `tests/Contract` or `tests/Architecture`
  whose first line after `declare(strict_types=1);` is `// verifies: <clause>` with a clause declared in `production.yaml`.
* Add an environment variable: read it in `src/Shell/Config.php` only, validate it there, document it in the table above.
* Add a metric or a span: add it to `observability/*.yaml`; the contract test compares both directions.
* Change a threshold, an image or a tool setting: edit the pinned file, then `scripts/service-php-repin.sh`.
* The gate script hands the command ONLY `PATH`, `HOME`, `COMPOSER_HOME`, `TMPDIR`, `LANG` (native mode) or nothing (docker
  mode); `PHP_INI_SCAN_DIR`, `PHPRC`, `COMPOSER_*`, `XDEBUG_*` set around `make` do not reach the tools.
