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
pinned by digest in `image.lock` through `gates/in-php.sh`; `PHP_NATIVE=1` runs in the current environment (only inside an equivalent container; the shipped workflow does NOT set it and runs the pinned image through docker).
Not gated: coverage thresholds other than the mutation score; the shell zone is outside the mutation scope (HTTP behaviour is
covered by example tests and the contract test).

## Runtime model

FrankenPHP in worker mode: the application boots once and serves many requests in one process, with ONE worker thread
(`docker/Caddyfile`, `num 1`) so the in-memory metrics and the in-memory ledger are single and consistent. State leaks
between requests by design: the shell keeps no per-request state in properties (`RequestState` lives in a request attribute),
and the worker exits after `APP_MAX_REQUESTS` requests so a slow leak is bounded. Readiness during drain is a flag file, observed on every request (`tests/Unit/HttpApiTest.php` creates the file and sees the 503): the operator's pre-stop hook runs `touch $APP_DRAIN_FILE`, waits for the load balancer to react, then stops the container. A worker cannot react to SIGTERM itself (no `pcntl`), so there is no automatic flip; on SIGTERM FrankenPHP stops accepting and drains in-flight requests for `grace_period 10s`.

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
| `APP_DRAIN_FILE` | absolute path; while the file exists `/readyz` answers 503 | `/tmp/drain` |

## Adding things

A dependency: add it to `composer.json` as `^X.Y.Z`, run `composer update <name>` in the dev image, commit `composer.lock`;
`make preflight` refuses a stale lock, a framework, a plugin that is not listed as `false`, or a dev version. A zone file:
Core imports nothing outside `App\Core`, Orchestration only Core. A metric or span: add it to `observability/*.yaml`; the
contract test compares both directions.

## Changing the unit

What is pinned, and what pins the pins. Most files are PINNED by sha256 in `gates/unit-check.py` (`Makefile`, `unit.mk`,
`Dockerfile`, `image.lock`, `.gitignore`, the workflow, `docker/*`, `phpstan.neon`, `deptrac.yaml`, `infection.json5`,
`phpunit.xml.dist`, the formatter config, the FrankenPHP stub, and in `gates/` the scripts `in-php.sh`, `image.sh`,
`unit-check.sh`, `policy.php`, `assert-junit.php`, `assert-infection.php`, `base-check.sh`, `repin.sh`, plus
`tests/Support/ZoneScanner.php` and `tests/Architecture/BoundariesTest.php`) and every locked package is pinned by a hash of
its source, dist, version, autoload, bin and plugin class (the LOCK table). `gates/unit-check.py` itself CANNOT be pinned by
itself, so on `pull_request` the workflow runs the BASE ref's `gates/base-check.sh`: it fails when the pull request's copy of
`gates/unit-check.py` differs from the base ref's outside the two tables, then runs the BASE ref's check over the pull request's
tree with the pull request's tables; every moved pin is printed as a `::notice::pin moved` annotation for the reviewer, and a
pinned file edited without moving its pin fails. Residual that code cannot close: a pull request is judged by its OWN
workflow file, so protect `.github/` and `gates/` with CODEOWNERS or a required workflow, and the very first adoption of the
unit has no base copy to compare (the step says so with a notice).

After a DELIBERATE edit of a pinned file or of `composer.lock` run `gates/repin.sh` (in this repository; the module's
`scripts/service-php-repin.sh` is the same thing for the template) and commit the moved pins in the same change.

* Add or bump a dependency: edit `require` / `require-dev` in `composer.json` as `^X.Y.Z`, then
  `PHP_NATIVE=0 gates/in-php.sh composer update --lock <name>`, run `gates/repin.sh` and commit `composer.lock` with the moved LOCK pins. Plugins stay `false` in `allow-plugins`.
* Add a source file: put it under `src/Core`, `src/Orchestration` or `src/Shell` (PSR-4, namespace `App\<Zone>\...`, strict
  types); Core imports nothing outside `App\Core`. Add a test under `tests/Unit`, `tests/Contract` or `tests/Architecture`
  whose first line after `declare(strict_types=1);` is `// verifies: <clause>` with a clause declared in `production.yaml`.
* Add an environment variable: read it in `src/Shell/Config.php` only, validate it there, document it in the table above.
* Add a metric or a span: add it to `observability/*.yaml`; the contract test compares both directions.
* Change a threshold, an image or a tool setting: edit the pinned file, then `gates/repin.sh`.
* The gate script hands the command ONLY `PATH`, `HOME`, `COMPOSER_HOME`, `TMPDIR`, `LANG` (native mode) or nothing (docker
  mode); `PHP_INI_SCAN_DIR`, `PHPRC`, `COMPOSER_*`, `XDEBUG_*` set around `make` do not reach the tools.

## Test and policy gates

* The source policy is enforced with php-parser, never with text matching: `tests/Support/ZoneScanner.php` runs in
  `composer boundaries` (`php gates/policy.php`, after Deptrac) and in `tests/Architecture/BoundariesTest.php`, which proves
  each rule on violating snippets and that every rule has a case. Core and Orchestration are an ALLOWLIST (named pure
  functions, zone classes, exception types; no variable functions or classes, no callable type, no string callables, no output,
  `exit`, include, static state, backticks, floats); the shell may not read the environment outside `src/Shell/Config.php`;
  test files may not `exit`, register shutdown functions, skip, mark incomplete or declare `#[Requires*]`.
* A test run is green only when the RUNNER's report says so: `composer test` deletes `build/junit.xml`, runs PHPUnit with
  `failOnSkipped/Incomplete/Risky/Warning/Deprecation` and strict-about-no-assertions, then `gates/assert-junit.php` requires
  tests > 0, assertions > 0, and no errors, failures or skips in the report (an exit forced by test code leaves no report).
  `composer mutation` likewise requires zero errored, syntax-error and timed-out mutants (`gates/assert-infection.php`).
* Readiness during drain: `/readyz` answers 503 as soon as the file `APP_DRAIN_FILE` exists (the pre-stop hook touches it).
