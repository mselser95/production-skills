# service-php: practices and decisions

Researched 2026-12-07. Facts that depend on a date carry it; the sources are the PHP supported-versions page, each tool's
own release metadata (Packagist, as resolved into `composer.lock`) and what was actually built and run in this module's proof.

## Release and support window

PHP 8.6.0 was released 2026-11-19. Active support runs to 2028-12-31, security fixes to 2030-12-31 (php.net, supported
versions). 8.5 is supported to 2029-12-31 and 8.4 to 2028-12-31, 8.3 and 8.2 are in security-only mode. The template pins the
newest branch (`php: ~8.6.0`, `config.platform.php: 8.6.0`) because a new service has the longest road ahead of it. Reversal
trigger: a required extension or tool that does not build on 8.6 and has no date; then pin 8.5 in `image.lock` and
`composer.json` together. Two real 8.6 findings from the build, both confined to the dev image: `pcov` and the Xdebug release
did not compile against 8.6.0, so coverage comes from Xdebug built from a pinned commit of its master branch (runtime image
carries neither); PHP-CS-Fixer 3.95 declares support up to 8.5 and runs on 8.6 behind `setUnsupportedPhpVersionAllowed(true)`.
Both are named in the config comments and go away when the tools catch up.

## Runtime model: FrankenPHP worker mode (chosen) versus php-fpm behind a web server

Chosen: FrankenPHP worker mode, one image, one process tree. Why: one artifact to pin and scan instead of two (fpm plus
nginx or Caddy); the application boots once and serves requests from memory, which makes the PSR-15 pipeline cheap; graceful
stop is the server's (`grace_period`), not a signal dance between two processes; the official image is based on the official
PHP image so the extension set and the ini story are the ones PHP documents.

What it costs, stated so nobody finds it later. State leaks between requests: anything in a static property, a singleton or a
reused object outlives the request. The template keeps per-request state in a request attribute (`RequestState`), forbids
static properties and `global` in the domain zones (checked), recycles the worker after `APP_MAX_REQUESTS` requests, and
treats the in-memory ledger and metrics as process state on purpose (production.yaml: durability none). Metrics are per
worker memory, so the Caddyfile pins ONE worker thread (`num 1`); with several workers each would expose its own counters.
Shutdown: SIGTERM stops accepting and drains in flight requests within `grace_period 10s`; the PHP side has no hook to flip
readiness before that, so the orchestrator's pre-stop delay owns "stop sending traffic first" (README says so). Health and
readiness are plain routes answered by the app (`/healthz` always 200, `/readyz` 503 once draining); metrics are `GET /metrics`
in Prometheus text rendered from the OpenTelemetry SDK's in-memory reader.

php-fpm behind a web server would give: process-per-request isolation (no leaks by construction), a mature pool manager with
`pm.max_children`, and several workers whose memory is not shared. It would cost: two processes in one container or two
containers, a FastCGI hop, an fpm status page and an exporter for pool metrics, and per-request bootstrap. Reversal trigger:
the service needs more than one concurrent request per replica AND cannot move its metrics to OTLP push (or a shared store),
or a library that leaks state across requests cannot be replaced; then switch the Dockerfile's runtime stage to php-fpm plus a
web server and keep `src/` unchanged (the PSR-15 handler is runtime-neutral; only `public/index.php` is runtime code).
RoadRunner and Swoole were not chosen: RoadRunner needs a Go binary managed beside PHP, Swoole is an extension with its own
coroutine semantics that PSR-7 libraries do not assume.

## Micro stack on PSR interfaces versus a full framework

Chosen: PSR-7/17 (`nyholm/psr7`, `nyholm/psr7-server`), PSR-15 (a 25-line `Pipeline`, four middlewares, a closed route table),
PSR-3 (`psr/log` with a JSON-lines logger), wiring by hand in one composition root (`src/Shell/Service.php`). A PSR-11
container was left out: eight objects do not need one, and an explicit root is greppable. Why: the standard demands three zones
whose core imports nothing, and a framework's value (ORM, routing DSL, DI container, templating) lives in exactly the zone that
must not import it. The dependency set is 7 production packages plus their few transitive ones, small enough to audit.
Reversal trigger: the service grows past about 25 routes, needs a database layer with migrations, authentication flows or
queues; then adopt Symfony components behind the shell zone (the check's forbidden-dependency rule is the line to change on
purpose, with a spec entry).

## Language and tooling

* `declare(strict_types=1)` in every file under `src`, `tests`, `public`, `stubs`; PHP-CS-Fixer enforces it (risky rules on)
  and the module check parses every file for it.
* Static analysis: PHPStan at `level: max` with `phpstan-strict-rules`, `phpstan-phpunit` and `phpstan-deprecation-rules`
  (the extension installer is not allowed to run, the neon includes are explicit), `checkImplicitMixed`,
  `checkBenevolentUnionTypes`, no baseline, no ignored errors (the check refuses both). Psalm was not added: two analysers
  at max disagree about generics and double the suppression surface; PHPStan's rule extensions earn their place because
  strict-rules removes loose comparisons and dynamic calls, and the PHPUnit extension types the data providers and mocks.
* Formatting: PHP-CS-Fixer in check mode (`@PER-CS3x0`), chosen over PHP_CodeSniffer because the same tool applies the fix.
* Architecture: Deptrac (`--fail-on-uncovered`: a class in no layer fails) AND a php-parser policy (`tests/Support/ZoneScanner.php`,
  run by `php gates/policy.php` in `composer boundaries` and proven by the architecture test on violating snippets, one per
  rule): Core and Orchestration are an ALLOWLIST of named pure builtins, zone classes and exception types, with no variable
  function, class, method or variable, no callable type, no string that names a function or class, no output, `exit`, include,
  backtick, static state or float; the shell reads the environment only in `Config.php`; test files cannot exit, skip or
  register a shutdown function. The hermetic module check does NOT parse PHP: it pins these scripts by sha256 and verifies
  that the composer scripts run them; PHP questions are answered by PHP's own parser, inside the gate.
* Tests: PHPUnit 12 with `failOnWarning/Risky/Deprecation/Notice/EmptyTestSuite`, three lanes (unit, contract, architecture).
  Property tests use `giorgiosironi/eris` (QuickCheck-style, generators and shrinking; resolved 1.4.0 works with PHPUnit 12,
  most recent maintained option at the time; `innmind/black-box` is the alternative if Eris stalls). Run count: 100 locally,
  20 under mutation (`PROP_RUNS`).
* Mutation testing: Infection with `--min-msi=90 --min-covered-msi=95` over the domain zones (`src/Core`, `src/Orchestration`);
  the shell is outside the mutation scope because its behaviour is covered by example and contract tests and mutating it
  tripled the run time for little signal (first run: 337 mutants, 75 % covered MSI, 4 minutes; after scoping and strengthening
  the tests: 63 mutants, 98 % covered MSI, about 70 s including the coverage run).
* Composer hygiene: `composer.lock` committed and checked against `composer.json`'s content hash by the module check;
  `composer validate --strict`; `composer install` without `--no-scripts` is refused by the make-invocation allowlist;
  production image `composer install --no-dev --classmap-authoritative`; `composer audit --locked --abandoned=fail` in
  `verify`; platform pinned; every locked plugin is listed in `allow-plugins` as `false` (none runs); constraints are caret
  floors, the lock holds the exact versions, and `*`, `dev-*`, `repositories` and any `config` key outside an allowlist fail.
* OpenTelemetry: `open-telemetry/api` + `open-telemetry/sdk` give the tracer, the W3C trace-context propagator (continues the
  caller's `traceparent`, answers with the request span's own), and a meter provider whose in-memory reader feeds `/metrics`.
  The native `opentelemetry` extension would add automatic instrumentation of framework and library calls through hooks and
  lower overhead; it is not installed because the template has no instrumented libraries and every extra extension is image
  surface. No OTLP exporter is wired (it adds an HTTP client and protobuf); the `SpanExporterInterface` seam is where it goes.

## Production php.ini (`docker/php-prod.ini`, parsed by the check against a table)

`expose_php=0`, `display_errors=0` and `log_errors=1` to stderr, `error_reporting=E_ALL`, `memory_limit=128M`,
`max_execution_time=30`, `zend.assertions=-1`, `allow_url_fopen/include=0`, `disable_functions` for process execution and
introspection. OPcache: `validate_timestamps=0` (the image is immutable, so file stat calls are waste and a stale-cache bug
class disappears), 64 MB, `jit=disable` and no `preload`: JIT helps CPU-bound loops and does little for an I/O-bound HTTP
service while enlarging the attack and debugging surface, and preloading couples startup to class-map order and breaks with
worker restarts; turn either on only with a benchmark of this service in hand.

## Container image

`dunglas/frankenphp:1-php8.6-alpine` and `composer:2` by manifest-list digest in `image.lock` (the check requires
`repo:tag@sha256:<64 hex>` with the exact repo); stages composer, dev, vendor, runtime (final); runtime installs nothing but
the locked production tree, creates uid 10001, removes the file capability of the binary so it runs as non-root on port 8080,
and is built to run with a read-only root filesystem (`--read-only --tmpfs /tmp --tmpfs /data:uid=10001 --tmpfs /config:uid=10001`). Only
`mbstring` (dev stage, PHPUnit needs it) and the pinned Xdebug (dev stage) are added to the base.
