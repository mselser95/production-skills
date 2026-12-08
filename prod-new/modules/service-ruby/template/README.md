# <SERVICE>

A Ruby 4.0 service: Rack 3 on Puma, three zones, tracing and metrics from the first request.

## Zones

| Zone | Directory | May use |
| --- | --- | --- |
| core | `lib/svc/core` | the Ruby core library only: pure decisions, no I/O, no clock, no floats |
| orchestration | `lib/svc/orchestration` | core, plus ports (journal, recorder) that the shell implements |
| shell | `lib/svc/shell` | everything: HTTP, config, logs, metrics, tracing, process lifecycle |

`gates/boundary.rb` parses every file with Ripper and refuses any constant, `require_relative`, dynamic
dispatch (`const_get`, `send`, `eval` ...) or global that crosses a zone. `test/architecture` adds the runtime
proof: core loads in a fresh process with no orchestration or shell file. What it cannot catch (Ruby constants
are open): names built from string pieces and resolved by something the denylist does not know, monkeypatching
from a gem, refinements, `method_missing`.

## Run

```
make check-fast     # frozen install, RuboCop, Steep (strict), parser gate, tests + coverage floor
make verify         # check-fast + lock-check + lane coverage
make audit          # bundler-audit, OFFLINE against .advisory-db (fails closed if absent); `make audit-update` refreshes it
make live           # builds the image, runs it non-root and read-only, probes health, drain and exit code
```

Every recipe runs in the pinned Ruby image (`image.lock`) through `gates/in-ruby.sh`;
`IN_RUBY_NETWORK=none` proves lint, types and tests need no network once the gems are installed (the gem cache is a docker named
volume, `IN_RUBY_GEMS`, default `svc-ruby-gems-<image key>`; an absolute path is a bind mount instead). Measured on a laptop: `make verify`
cold (empty volume) about 80 s, warm about 30 s, `IN_RUBY_NETWORK=none make check-fast` warm about 20 s; the container timeout
(`IN_RUBY_TIMEOUT`) defaults to 900 s so a slow cold install has margin. Run bundler only through `gates/in-ruby.sh`: the official image's
`BUNDLE_APP_CONFIG` hides `.bundle/config`, and a bare `docker run ... bundle exec` would re-resolve a drifted lock;
`RUBY_NATIVE=1` skips docker when already inside Ruby 4.0.

## Configuration

Read in one place (`lib/svc/shell/config.rb`), validated at start; an error names the variable, never its value.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SVC_WRITE_TOKEN` | required | bearer token for writes, 16-256 printable characters |
| `SVC_HOST` | `127.0.0.1` | bind address (the image sets `0.0.0.0`) |
| `SVC_PORT` | `8080` | listen port |
| `SVC_REVISION` | `dev` | build revision, the label of `svc_build_info` and the trace service version |
| `SVC_LOG_LEVEL` | `info` | `debug`, `info`, `warn`, `error` |
| `SVC_PUMA_WORKERS` | `0` | Puma worker processes; 0 = one process (see Concurrency) |
| `SVC_PUMA_THREADS` | `5` | Puma threads (min = max) |
| `SVC_DRAIN_DELAY` | `0` | seconds between readiness flipping to 503 and Puma closing the listener |
| `SVC_SHUTDOWN_TIMEOUT` | `25` | seconds Puma waits for in-flight requests before forcing |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | when set, spans are exported over OTLP; unset = no export |

## Surface

`GET /healthz` (process up), `GET /readyz` (503 while draining), `GET /metrics` (Prometheus text),
`GET /v1/balance`, `POST /v1/deposit` and `/v1/withdraw` with `{"id": "...", "amount": "12.34"}` and a bearer token.
W3C `traceparent` is continued; spans: `observability/spans.yaml`; series: `observability/emitted-metrics.yaml`.
Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/ruby.rules.yml`; per-alert runbook: `observability/RUNBOOK.md`.
These promtool cases run only in the scaffolding repository's CI; a generated repo runs them from the unit directory with
`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/ruby.rules.test.yml` (the pin is `observability/image.lock`).

## Recovery

At boot `config/puma.rb` calls `Boot.built`, which builds the service before Puma binds, and `LedgerService` rebuilds its ledger from
`journal.events` with `Core::Ledger.recover`. Only admitted events are ever appended and the admitted-id set is unbounded, so every entry
must apply. The first one that is not an `Event` (nil, a hash, a wrong type), repeats an id, or that the rules refuse (a withdrawal the
balance cannot cover) is corruption: recovery raises `Core::CorruptJournal` naming the entry index and id (never an amount; a malformed
entry has no id to name). The service is never built over a partial or "repaired" ledger.

Failure mode, the same as a bad config: the exception is not rescued, so the process ends before the listener exists (observed: exit
code 1 and the error with its backtrace on stderr, for `ConfigError` and for `CorruptJournal` alike, no `listening` line). During a long
recovery the port refuses connections (observed: refused at 3 s of an 8 s recovery, accepted after): an orchestrator's probe sees
connection refused, not a 503, so give it an initial delay longer than the slowest recovery you expect. The unit tests prove the error
(`Composition.build` raises before an app exists); the exit code and the refused port were observed once with Puma and a corrupt journal
injected from outside the unit, not by a gate.

Not proven: a durable journal adapter (the shipped `MemoryJournal` is process-lifetime, so it cannot be corrupt in a real boot); a crash
between the append and the state advance (the journal is the truth on the next start).

## Concurrency

The ledger and the metrics registry live in the process. Run ONE Puma process per instance
(`SVC_PUMA_WORKERS=0`) and scale threads and replicas. Workers > 0 would shard state and expose per-worker
metrics: move the state behind a durable journal and switch metrics to a multi-process exporter first.

## Gates

Gated: frozen lock with checksums, exact pins, digest-pinned images, lint and format, strict types, zone
boundary, unit + property + contract + architecture tests, line >= 95 % and branch >= 85 % coverage.
NOT gated: mutation testing (the maintained tool is commercially licensed; the coverage floor compensates and
seeded faults in a copy are caught by tests, see PRACTICES.md), OTLP export against a collector, load behaviour.
What the gates are, exactly. `gates/boundary.rb` PARSES every Ruby file with Ripper (zones, the purity allowlist of core and
orchestration, suppression markers in comment tokens, test sources that could exit green); `gates/run_tests.rb` does not trust an exit
code, it fails unless the suite's own summary shows runs and assertions above 0, no failure, error or skip, and coverage at or above the
floors in `gates/coverage_floor.rb`. The hermetic `gates/unit-check.sh` pins every infrastructure file by sha256, allowlists the lock, and
CLOSES THE FILE SET: every file of the unit must be pinned, parsed or in a named class; symlinks, binary or undecodable files and
anything under `vendor/`, `coverage/`, `.steep/` or `test/minitest/` fail. Residuals, not enforced: a dependency that monkeypatches a
value class at load time, refinements from a gem, native extensions run at install (the lock's checksums fix the bytes).
THE CANARY. After the normal run, `gates/run_tests.rb` copies the unit to a private temp directory (gates restored from the parent's own
snapshot), applies ONE fixed behaviour-changing edit to the core (`* 100` becomes `* 101` in `lib/svc/core/amount.rb`, asserted applied), runs
the same suite there through the same machinery and REQUIRES at least one failed test. A suite that stays green on a broken core forges its
verdict or asserts nothing, and is red: this holds, for a forger that does not inspect the core, even if every source rule and the nonce check are bypassed
(test_run_tests_gate.rb proves that with the checks switched off; a forger that DOES inspect the core is what the allowlist is for). It costs one more suite run (about 7 s here). It is ONE seeded fault, not mutation testing: a test that
asserts nothing real is still not caught while another test notices the canary, and there is no mutation step (the Go, Rust, Java and PHP
modules have one; this one does not: follow-up). If the core's amount code changes, change `CANARY` in the pinned `gates/run_tests.rb`
in the template: a canary that no longer applies is red, not skipped. The runner also fails when the suite modified any file of the unit.
THREAT MODEL for the test verdict, in one paragraph. The verdict is protected by three things, in this order of weight: (i) WHAT TEST
CODE IS ALLOWED TO EXPRESS: test sources are held by `gates/boundary.rb` to an allowlist (`gates/test_allowlist.rb`, parsed with Ripper): every
constant must be the unit's own, defined in the same test file, in `test/test_helper.rb` or in `test/support/`, or be on a frozen list (`Minitest::Test`
and pure value classes); no `File`, `Dir`, `Process`, `IO`, `Signal`, `Thread`, `ENV`, `Ripper`, `Kernel`, global variable, backtick, `eval`/`send`/`method`
family, `exit`/`fork`/`system`/`open`, `puts`/`print`, `require` outside the unit and the assertion libraries, or string containing `/proc`, `/dev/fd`
or `/tmp/`. The SHAPE of a test class is part of the same rule: a class or module is defined in exactly ONE test file (a second file reopening
`TestX` to override `capture_exceptions` is refused), a test class defines only `test_*`, `setup`, `teardown` and helpers whose names are not Minitest,
Object or Kernel methods (a frozen list generated from the pinned Minitest, with a drift row), `super` only in `setup`/`teardown`, no nested `def`,
`def self.`, `class << x`, alias or `Minitest::Test` outside a `class X < Minitest::Test` line. File, process, signal, environment and thread needs go
through narrow named operations in `test/support/sandbox.rb`, the one place allowed to touch them, pinned by sha256; its ARGUMENTS are validated too
(paths stay inside the sandbox directory and never follow a symlink, readers see only the manifests, Makefile and test files and NOT `lib/`, environment names
are `SVC_[A-Z0-9_]+` with a one-line value, so a path hidden from the source rule by concatenation or an escape still reaches nothing). (ii) THE CANARY above. What the canary proves, exactly: the suite AS A WHOLE can fail (one edit in `amount.rb`; some test notices). It does not prove
that every test class can fail, and it does not neuter per class (one edit per owner class would cost a suite run each). Per-class neutering is covered by
two independent layers instead: (a) no test may read or change the framework's record of its run (`failures`, `assertions`, `passed?`, `time`, `metadata`,
`@failures`, `@assertions`, `@NAME` ... and the other non-assertion Minitest methods are refused by name), and (b) the child counts, in a frozen
wrapper on `capture_exceptions` installed by the pinned gate before any test file loads, the growth of Minitest's own `failures` at the moment it happens plus every
exception that passes through (whatever its class), and the parent requires: a test that recorded a failure is not reported as a pass, every test went through the
wrapper, and at the end the wrapper is still the owner of `capture_exceptions` and Minitest's mutable tables (`SETUP_METHODS`, `TEARDOWN_METHODS`,
`PASSTHROUGH_EXCEPTIONS`, `SIGNALS`) are frozen. On the source side, dynamic dispatch is refused as a syntax class, not as a list of spellings: a block-pass that is not a
literal `&:name`, string or symbol literals (adjacent ones joined) whose whole content names the framework's state, numeric escapes in strings, and `Minitest::Test::X`
constants. A drift row fails when Minitest grows a method on neither the refused nor the allowed list. Residual, stated: a teardown or helper in a separate class that swallows only ITS OWN
class's failures is exactly what layer (b) catches; code past the pinned allowlist that replaces the wrapper itself is the documented limit. The child also records, before any test file loads, who drives a test (`Minitest::Test#run`, `#time_it`, the class-level `run`, `run_suite`, `run_all_suites`) and the ancestors of `Minitest::Test` up to the wrapper; a changed owner or a module prepended in front of the wrapper makes the run RED naming what moved (`Minitest::Test` itself is not frozen: a frozen class would turn the attack into a `FrozenError` and leave this check without a proof row). (iii) THE SANDBOX: the gate runs in a container with a read-only root, a private
tmpfs, its own pid namespace, no capabilities and no-new-privileges, and the parent requires the end event to carry the pid it spawned. Nothing kept
inside the test process is sealed against code running in it, and a test can detect the canary copy by reading the core; so an attacker who gets
arbitrary Ruby past rule (i) can forge the verdict (a documented limit; there is still no mutation step, a named follow-up). In plain words: a test file that runs arbitrary Ruby past the source allowlist can hide failures, including by keeping coverage up; the runtime layer narrows this and is not a seal. Layer 2 must stay in the gate: it is what stopped a re-spelling of a layer-1 bypass. Mutation testing is a named follow-up and is not done. That is why rule (i) is pinned infrastructure (the pins and the base-ref check in CI cover
`gates/boundary.rb`, `gates/test_allowlist.rb`, `gates/run_tests.rb`, `gates/child_run.rb` and every file of `test/support/`). The parent also requires exit status 0,
exactly two events carrying the run's nonce and pid, the test list EQUAL to the `def test_*` methods it parses itself, every result a pass, and
line and branch coverage read from SimpleCov's result file in a directory it made (random name, passed on an fd).
Residual: a caller that overrides the container wrapper on the command line (`make check-fast IN=true`) runs nothing in the container;
the shipped workflow passes `IN=./gates/in-ruby.sh` explicitly, a developer machine is not a gate.
`gates/unit-check.sh` cannot pin itself. On a pull request the workflow takes the check from the BASE ref and fails when the copy
differs outside its pin table (moved pins are annotated); a pull request that edits the workflow itself is not covered by code and needs
repository settings: CODEOWNERS and a required review on `.github/` and `gates/`. `gates/*` (except the check) and the workflow ARE pinned.
The dependency audit is its own target (`make audit-update audit`; CI runs it in the `verify` job on every pull request and push; there is no scheduled run, and the check refuses one: an advisory published after the last push waits for the next push, and a team that wants a nightly audit adds a schedule in its own repository, knowingly). See `PRACTICES.md` in the module for the reasoning and reversal triggers.

## Changing the unit

Files nobody edits daily are PINNED BY CONTENT (sha256) in `gates/unit-check.sh`: `Makefile`, `unit.mk`,
`Dockerfile`, `.dockerignore`, `.gitignore`, `gates/*`, `.rubocop.yml`, `Steepfile`, `.bundle/config`, `.ruby-version`,
`image.lock` and `.github/workflows/ruby-unit.yml`. A parser cannot close every spelling of "skip this gate"; a hash
can. Files developers edit daily (Gemfile, Gemfile.lock, `lib/`, `test/`, `sig/`, `config/`, observability manifests)
are parsed instead. The commands:

| You want to | Do this |
| --- | --- |
| add a dependency | add `gem 'name', 'X.Y.Z'` (exact) to `Gemfile`; refresh the lock in the pinned image: `docker run --rm -v "$PWD":/w -w /w "$(sed -n 's/^RUBY_BUILD_IMAGE=//p' image.lock)" sh -c 'bundle lock && bundle lock --add-platform x86_64-linux-gnu aarch64-linux-gnu'` and drop any other platform Bundler added with `--remove-platform`; `make check-fast` |
| add a source file | put it under `lib/svc/<zone>/`, a signature in `sig/svc.rbs`, a test under `test/unit/` opening with `# verifies: <capability>/<clause>` and the clause in `production.yaml`; `make check-fast` |
| add an env var | read it in `lib/svc/shell/config.rb` ONLY, document it in the README table above; `make check-fast` (the check compares both) |
| add a metric or a span | declare it in `Metrics::DECLARED` (or use the span name literal) and in `observability/*.yaml`; the contract test compares both ways |
| change pinned infrastructure (Makefile, Dockerfile, gates, lint config, workflow, Ruby version) | change the TEMPLATE (the module), then `bash gates/unit-check.sh --write-pins` (module: `bash scripts/service-ruby-check.sh --write-pins`, which also refreshes the unit's copy) and commit both in one change; a reviewer reads the diff of the pinned file, the pin is only the alarm |
| bump Ruby | new digests in `image.lock` (`docker buildx imagetools inspect`), `.ruby-version`, the Gemfile `ruby` line and the lock's RUBY VERSION, then re-pin as above |
| refresh the advisory database | `make audit-update` |

There is no `rubocop:disable`, `steep:ignore`, `T.unsafe`, `# typed:`, `.rubocop_todo.yml` or baseline: an escape hatch
fails the check; fix the code or change the template. Tracked `vendor/`, `coverage/`, `.steep/`, `.advisory-db/` fail it.
The environment of every gate command is cleared except PATH, HOME, LANG, TMPDIR, BUNDLE_PATH and ADVISORY_DB
(`gates/in-ruby.sh`), so `RUBYOPT`, `BUNDLE_*`, `GEM_HOME` in the caller cannot change a gate.

## What the wrappers remove, and what they do not

- **Containers.** A container a wrapper created is removed on exit, INT and TERM, by the id its `--cidfile` holds (validated as 64 hex digits, the file in a private temporary directory no container mounts); never by name, never with a prune. On INT or TERM the wrapper passes TERM to the docker client and exits 130 or 143; a second signal while the first is being handled ends it at once with the first signal's code.
- **Images (`gates/live.sh`).** `gates/live.sh` (the runtime image it runs) removes the image THIS run built, once it is finished with it, by the id its build wrote to `--iidfile` (validated as `sha256:<64 hex>`) or by the label only this run puts on its build; it never removes an image by name or tag, and never one it did not build. The build is the only step that can be cut short by a signal: under the current builder (BuildKit) an interrupted build leaves no image behind, but its BUILD CACHE stays. Pruning is deliberately never used: a prune would also remove cache and images that belong to other work on the same machine.
- **Clearing the cache by hand.** `docker builder prune` removes the unused build cache of this machine (add `--filter until=24h` to keep what is recent); with the legacy builder, leftover dangling images go with `docker image prune`. Run them yourself, knowing what else the machine builds.
