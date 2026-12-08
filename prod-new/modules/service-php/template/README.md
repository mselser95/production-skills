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

## Recovery

"Boot" here is the worker script: `public/index.php` runs `Service::build` once, before the first `frankenphp_handle_request()`, and
`LedgerService` rebuilds its ledger from `EventLog::all()` there (`Ledger::recover`). Only admitted events are ever appended and the
admitted-id set is unbounded, so every journal entry must apply. The first one that is not a `LedgerEvent` (null, a wrong type), repeats
an id, or that the rules refuse (a withdrawal the balance cannot cover, a balance past the ceiling) is corruption: recovery throws
`CorruptJournal` naming the entry index and id (never an amount; a malformed entry has no id to name). The service is never built over a
partial or "repaired" ledger.

Failure mode, the same as a bad config: the exception is uncaught in the worker script, PHP logs the fatal error to stderr, FrankenPHP
restarts the worker a few times and then stops the whole process with exit code 1 (`failed to initialize workers: too many consecutive
failures`). The listener is never opened. During a long recovery the worker has not reached `frankenphp_handle_request()` yet and the
server is not serving, so the port refuses connections: an orchestrator's readiness or liveness probe sees connection refused, not a 503.
Give the probe an initial delay (the image's `HEALTHCHECK` has `--start-period=5s`) longer than the slowest recovery you expect. A worker
restarted after `APP_MAX_REQUESTS` recovers again from the journal, so a durable log is read once per worker life, not once per request.

Not proven: a durable `EventLog` adapter (the shipped `MemoryEventLog` is process-lifetime, so it cannot be corrupt in a real boot);
the exit code and the refused port were observed once on the runtime image with a corrupt log injected by a bind-mounted
`Service.php`, not by a gate (the unit tests prove `Service::build` throws `CorruptJournal` before a handler exists); a crash between the
append and the state advance (the journal is the truth on the next start).

## Alerts

`observability/alerts/svc.rules.yml` holds three Prometheus alerts on the metrics in `observability/emitted-metrics.yaml` (5xx ratio,
rejected-commands ratio, `svc_build_info` absent), `svc.rules.test.yml` their promtool cases (one firing and one quiet each), and
`observability/RUNBOOK.md` one section per alert. `observability/image.lock` pins the promtool image. The unit check (rule `alert-rules`)
requires every alert to have a runbook section, a test case and a pinned digest. The counters live in one worker and reset when it
recycles; the runbook explains what that does to `rate()`.

The promtool cases run only in the scaffolding repository's CI (`module-rules`); a generated repository does not run them by default. To run them there,
with the image pinned in `observability/image.lock` (digest after the `@`):
`docker run --rm --network none --entrypoint promtool -v "$PWD/observability/alerts:/a:ro" quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /a/svc.rules.test.yml`.
Scope `SvcMetricsAbsent` to your job before loading the rules: it is fleet-wide as shipped.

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
`unit-check.sh`, `policy.php`, `run-tests.php`, `assert-infection.php`, `base-check.sh`, `repin.sh`, plus
`tests/Support/{ZoneScanner,Verdict,TempFiles}.php` and `tests/Architecture/BoundariesTest.php`) and every locked package is pinned by a hash of
its source, dist, version, autoload, bin and plugin class (the LOCK table). `gates/unit-check.py` itself CANNOT be pinned by
itself, so on `pull_request` the workflow runs the BASE ref's `gates/base-check.sh`: it fails when the pull request's copy of
`gates/unit-check.py` differs from the base ref's outside the two tables (exactly one BEGIN/END marker pair each and a strict line grammar inside, parsed by the BASE copy), then runs the BASE ref's check over the pull request's
tree with the pull request's tables; every moved pin is printed as a `::notice::pin moved` annotation for the reviewer, and a
pinned file edited without moving its pin fails. Residuals that code cannot close: moving a package's `dist.reference` to another commit of the SAME repository and repinning passes with notices (the normal upgrade path), so a commit reachable only through a fork's network is not caught; a pull request is judged by its OWN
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
* A test run is green only when the PARENT process says so: `composer test` runs `gates/run-tests.php`, which starts PHPUnit as a
  child, captures its exit status and console from pipes, has it write the JUnit report to a private directory the parent
  created (outside the tree, path not in the environment), and `tests/Support/Verdict.php` requires all three to agree: status 0,
  exactly one `OK (n tests, m assertions)` line and no FAILURES/ERRORS/WARNINGS block, and a report with tests > 0, assertions > 0
  and no errors, failures or skips whose totals equal the console's. Test code cannot forge the console of an earlier failure.
  Test sources also pass an allowlist policy: no dynamic callables (call_user_func, variable functions or methods, `new $c`,
  `Closure::fromCallable`, callbacks that are not closure literals, callable strings), no pcntl, no writes outside
  `TempFiles`, no shutdown functions. Residual: a same-user test process could still read other temp files.
  `composer mutation` requires zero errored, syntax-error and timed-out mutants (`gates/assert-infection.php`).
* Source files: exactly one non-bracketed namespace per file, equal to its path; no function or constant definitions anywhere
  (the allowlist is empty), no `define`/`function_exists`; Core and Orchestration take no OS, PHP-version or path constants
  and no `getTraceAsString`.
* Lock origin: `ORIGINS` in `gates/unit-check.py` lists every locked package with the owner/repo of its source AND dist and its
  autoload files; every locked package must be in the dependency closure of `composer.json`. `gates/repin.sh` never rewrites
  `ORIGINS`; editing it (or any code in the check) FAILS the base-ref check by design, so a new package or origin is a
  maintainer-merged change.
* Monorepo: the shipped workflow gates a unit at the repository root. A unit under `services/<id>` in a MANAGED monorepo (a
  `repo.yaml` at the root, from the monorepo-root module) is run by that module's root workflow `monorepo-ci.yml` through its
  matrix; the hermetic check (`workflow-caller`) then requires `repo.yaml` to list the unit's path and the workflow to exist with
  a `units` job that is not `if: false`. Registration of the kind service-php in monorepo-root (its matrix and `MAKE_KINDS`) is what
  makes that workflow actually run this unit's `make check-fast`/`verify`; until then a nested unit is gated only if someone wires a
  caller by hand. In a repository without `repo.yaml` the check has no inventory to read and says nothing.
* Test sources are an ALLOWLIST (`ZoneScanner::TEST_*`, frozen from what the shipped tests use): every function, class, constant,
  attribute and superglobal must be named there; Reflection, PHPUnit internals (Registry, TextUI), `Spl*File*`, `error_log`, output,
  `exit`, `posix_*`, `pcntl_*`, `getenv` (but `PROP_RUNS`), `$_SERVER`, first-class callables and every dynamic name fail. This layer
  carries the weight against a hostile test. `gates/run-tests.php` is the backstop that notices when something got past it:
  DISCOVERY (the parent parses the test files and every discovered test method must be in the report and passed) and a CANARY (the unit
  is copied, one fixed edit breaks the ledger's deposit rule there, and the same suite must then fail; it adds one suite run, about
  3 s on an idle host, about 100 s under heavy load). Threat model: the canary and discovery are defence in depth; they catch honest
  mistakes (a suite that cannot fail) and clumsy forgeries. A test that can read the core (shipped contract tests do read `src/`
  through `__DIR__`) can detect the canary copy and forge only in the real run; measured here, with the allowlist disabled such a
  test makes the gate print ok. So an attacker who gets arbitrary code past the test-source rule can forge the verdict, which is why
  that rule (ZoneScanner, Discovery, run-tests.php) is pinned infrastructure covered by the base-ref check. Path literals into
  `/proc`, `/dev`, `/sys` and `php://` other than memory/temp are refused in tests.
* The allowlist names CLASSES, never namespace prefixes (only the unit's own `App\`): `Psr17Factory`, OpenTelemetry writers, Eris
  listeners, `DOMDocument`, `simplexml_load_string` with flags, `expectOutputString`/`setOutputCallback` and every file-writing
  method are refused. A test class must extend `TestCase` directly and may use no trait but `Eris\TestTrait`: PHPUnit runs
  inherited and trait methods that discovery cannot see.
* Three layers, each proven alone: (1) the judged child runs in a private COPY of the unit with every write bit removed, caches
  and report in a work directory outside it (a test that writes anywhere in the tree errors; the gate refuses to run as root,
  where write bits bind nothing); (2) the parent loads `Verdict`, `Discovery` and the parser, parses the tests and hashes the gate
  files against the PINS table BEFORE any child starts, and re-hashes before judging, so a changed gate file is red even without
  layer 1; (3) the allowlist above. `tests/Architecture/RunTestsGateTest.php` drives the real `gates/run-tests.php` over hostile
  fixture suites (a suite that cannot fail is red by the canary and green once the canary leg is cut out; a write to the tree; a
  forged judge with layer 1 removed).
* `INFECTION_TIMEOUT` (seconds, 10..600, default 60) sets the per-mutant timeout of `make verify` (`gates/assert-infection.php
  --config` writes the untracked `.infection.run.json5` from the pinned config). On a loaded host raise it, e.g.
  `INFECTION_TIMEOUT=180 make verify`; a timed-out mutant still fails the gate, it is never counted as killed.
* `workflow-caller` in a managed monorepo also runs the root's `scripts/monorepo-ci-matrix.py` and requires this unit's id in its
  output. Until the root registers the kind (php as an allowed service language in `scripts/monorepo_check.py` KINDS and in
  `VERIFY_RUNS_CHECK_FAST` of `scripts/monorepo-ci-matrix.py`) that script refuses the unit and the rule says so.
* Readiness during drain: `/readyz` answers 503 as soon as the file `APP_DRAIN_FILE` exists (the pre-stop hook touches it).

## What the wrappers remove, and what they do not

- **Containers.** A container a wrapper created is removed on exit, INT and TERM, by the id its `--cidfile` holds (validated as 64 hex digits, the file in a private temporary directory no container mounts); never by name, never with a prune. On INT or TERM the wrapper passes TERM to the docker client and exits 130 or 143; a second signal while the first is being handled ends it at once with the first signal's code.
- **Images (`gates/image.sh`, `gates/in-php.sh`).** `gates/image.sh` (the runtime image it checks) and `gates/in-php.sh` (the partial dev image of a build it started; a FINISHED build of the cached `php-unit-dev:<sum>` image is the cache and stays, remove it with `docker rmi` when you want it gone) removes the image THIS run built, once it is finished with it, by the id its build wrote to `--iidfile` (validated as `sha256:<64 hex>`) or by the label only this run puts on its build; it never removes an image by name or tag, and never one it did not build. The build is the only step that can be cut short by a signal: under the current builder (BuildKit) an interrupted build leaves no image behind, but its BUILD CACHE stays. Pruning is deliberately never used: a prune would also remove cache and images that belong to other work on the same machine.
- **Clearing the cache by hand.** `docker builder prune` removes the unused build cache of this machine (add `--filter until=24h` to keep what is recent); with the legacy builder, leftover dangling images go with `docker image prune`. Run them yourself, knowing what else the machine builds.
