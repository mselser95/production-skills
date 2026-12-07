# Ruby service practices (service-ruby)

Researched 2026-12-07 against ruby-lang.org, the OpenTelemetry Ruby docs and the gems' own documentation; the
decisions are the template's, the reasons are ours.

## Ruby version and JIT
- Ruby 4.0 (4.0.10 at the time of writing) is in normal maintenance; 3.4 is also normal; 3.3 is legacy
  (end of life expected 2027-03-31); 3.2 is end of life. The template pins 4.0.x in `.ruby-version`, the Gemfile,
  the lock and `image.lock`; the check refuses any disagreement.
- YJIT is production-ready since 3.2. The image enables it (`RUBY_YJIT_ENABLE=1`) because a request-serving process
  is long-lived and pays the warm-up once; it costs memory (code cache, roughly tens of MB), so on a memory-tight
  pod measure first. ZJIT exists in 4.0 and is experimental: not used.
- Reversal: pin the previous minor if a gem in the lock refuses 4.0, or if a security fix lands in the older branch only.

## Framework: plain Rack 3 with a hand-written route table (not Rails API, not Roda)
- A service template needs routing, strict bodies and middleware; Rack gives all of it with one runtime
  dependency, and the route table is 10 lines the type checker can see. Rails API mode brings the Rails dependency
  tree (dozens of gems, autoloading by constant name, which the zone gate cannot see through), Zeitwerk
  conventions and an ORM by default.
- Roda is the best small router (and is fine); it was not chosen because a route tree DSL hides handlers from the
  type checker and adds a gem for what a `case` does.
- Reversal trigger: more than about 20 routes, or the need for sessions, an ORM with migrations, background jobs
  or a mailer. Then Rails API mode, with the zone rule moved to packwerk (below).

## Application server: Puma 8
- Threads suit I/O-bound handlers: `SVC_PUMA_THREADS` min = max (default 5; the GVL means CPU-bound work gains
  nothing from more). Workers (`SVC_PUMA_WORKERS`) = number of cores for CPU use, with `preload_app!` for
  copy-on-write; the template defaults to 0 workers because its state and its metrics registry are per-process.
- Graceful shutdown: SIGTERM makes Puma stop accepting and finish in-flight requests within `force_shutdown_after`
  (`SVC_SHUTDOWN_TIMEOUT`). The template wraps it: it flips `/readyz` to 503 first, waits `SVC_DRAIN_DELAY` so the
  load balancer stops sending, then hands over to Puma's own handler. Phased restart (`SIGUSR1`) is a cluster-mode
  feature (workers > 0) and needs the state to live outside the process.
- Alternatives: Falcon (fiber scheduler; pick it for very many slow upstream calls), Unicorn (process-only, needs a
  buffering proxy), Passenger (app-server module). Reversal: sustained thread starvation with I/O-heavy handlers.

## Source hygiene
- `# frozen_string_literal: true` is the first line of every Ruby file, enforced by RuboCop AND by the hermetic check
  (it parses; it does not grep one spelling) AND by an architecture test.
- Typing: RBS + Steep, strict diagnostics over `lib/`. Chosen over Sorbet because RBS is the Ruby core team's own
  format (the stdlib ships signatures), signatures live outside the code (no runtime dependency, no `sig` blocks
  in files), and Steep reads plain Ruby. Sorbet's reversal trigger: a team that wants gradual typing with a
  runtime checker and editor tooling more than separate signature files. Enforced: `D::Ruby.strict`, zero
  diagnostics. Third-party surface is declared in `sig/stubs` with only what the code touches; no `rbs collection`
  (it fetches from git at install time, which would break the offline guarantee).
- Lint and format: RuboCop with `rubocop-minitest` and `rubocop-performance`, `NewCops: enable`; the only disabled cop
  is Style/Documentation. Standard was rejected because the template needs the extensions and explicit limits.
  `rubocop-rails` is absent on purpose.

## Zone boundaries
- packwerk is built for Rails/Zeitwerk constant autoloading and needs that layout; this template has none.
  The gate is `gates/boundary.rb`: Ripper parses every file, it checks `require_relative` targets and every
  constant against a per-zone allowlist, refuses reopening another zone's constants, `const_get`/`send`/`eval`
  and globals in core and orchestration, floats, and `ENV` anywhere except `config.rb`.
- It cannot catch: constants built from string pieces and resolved through a call outside its denylist, monkeypatching
  from a gem, refinements, `method_missing`, `ObjectSpace`. The architecture test adds a runtime proof (core loads
  in a fresh process with no shell file in `$LOADED_FEATURES`). Reversal: Rails/Zeitwerk adoption, then packwerk.

## Tests
- Minitest (ships with Ruby; plain methods the provenance test can map to ids) over RSpec (a DSL and a second
  dependency tree). Property tests: `prop_check` (maintained, shrinking). The coverage floor is SimpleCov, lines
  >= 95 and branches >= 85, enforced on every run.
- Mutation testing: `mutant` is the only mature Ruby tool and its licence requires a paid subscription for
  commercial code (free only for qualifying open source), so it cannot be a template default. Compensation: the
  branch coverage floor plus properties that assert algebraic laws (conservation, idempotency, replay).
  Reversal: a team that holds a mutant licence adds `mutant-minitest` and a score threshold to `verify`.

## Bundler
- `Gemfile.lock` is committed with a CHECKSUMS section (Bundler 4 writes it); the check requires a sha256 for
  every spec and equality with the GEM section. `BUNDLE_FROZEN=true` in `.bundle/config`, `Dockerfile` and
  `ENV`; exact `X.Y.Z` pins in the Gemfile; a single `https://rubygems.org` source; no git, path or plugin
  sources. PLATFORMS is exactly `aarch64-linux-gnu` and `x86_64-linux-gnu` so precompiled native gems resolve and the
  lock never drifts per developer machine. `BUNDLE_WITHOUT=development:test` in the runtime image.
- `bundler-audit` needs `ruby-advisory-db`, a git checkout. `make audit` runs OFFLINE with `--no-update` against
  `.advisory-db` and fails closed if absent; `make audit-update` refreshes it (network).

## Observability
- Traces: `opentelemetry-sdk` + OTLP exporter (traces are a stable signal). Metrics: the OpenTelemetry Ruby metrics
  SDK is still marked Development in the official status table, so it is not used. The template renders Prometheus
  text itself from a closed, declared registry (counters and gauges only; histograms are NOT implemented and are
  the reason to swap in the maintained `prometheus-client` + multi-process store when you need them).
- Logs: one JSON object per line on stdout, fields as data.

## Container
- Official `ruby:4.0` build image (compiler for puma/nio4r) and `ruby:4.0-slim-bookworm` runtime, both pinned by
  digest in `image.lock`; non-root numeric uid 10001; runs with a read-only root FS and a tmpfs `/tmp`.
- `MALLOC_ARENA_MAX=2` bounds glibc arena fragmentation; jemalloc cuts memory further but needs an apt package
  (an unpinned layer), so it is the documented opt-in. Bootsnap is not used: it needs a writable cache directory
  and saves little for a small codebase.
