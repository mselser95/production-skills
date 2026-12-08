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
  text itself from a closed, declared registry: counters, gauges and ONE histogram (request duration, `_bucket` with
  `le` ending in `+Inf`, `_sum`, `_count`), each exposition rule covered by a test and a property (buckets are monotone
  and end at the count). Why not the maintained `prometheus-client`: the registry is process-local and closed on purpose
  (an undeclared series raises, and `observability/emitted-metrics.yaml` is compared with it both ways); the client's
  value is its multi-process store, which this template does not use (one Puma process per instance). Reversal: workers > 0,
  summaries, exemplars or native histograms: swap in `prometheus-client` behind `Shell::Metrics`.
- Logs: one JSON object per line on stdout, fields as data.

## Container
- Official `ruby:4.0` build image (compiler for puma/nio4r) and `ruby:4.0-slim-bookworm` runtime, both pinned by
  digest in `image.lock`; non-root numeric uid 10001; runs with a read-only root FS and a tmpfs `/tmp`.
- `MALLOC_ARENA_MAX=2` bounds glibc arena fragmentation; jemalloc cuts memory further but needs an apt package
  (an unpinned layer), so it is the documented opt-in. Bootsnap is not used: it needs a writable cache directory
  and saves little for a small codebase.

## Infrastructure pinned by content (second review lesson)
- The files nobody edits (Makefile, `unit.mk`, Dockerfile, `gates/*`, lint, type and coverage configs, `.bundle/config`,
  `.ruby-version`, `image.lock`, the workflow) are pinned by sha256 inside the check. Hand parsers of Makefile, Dockerfile and
  workflow syntax are kept as a second, cheaper signal with named messages, but the control is the hash: every
  construct a parser misses (target-specific variables, `; exit 0`, `MAKEFLAGS: -i`, `RUN a; sed ...`) changes a byte.
  Parsers remain for what developers edit: Gemfile, Gemfile.lock, sources, observability manifests.
- Update path: `bash gates/unit-check.sh --write-pins` (module: `scripts/service-ruby-check.sh --write-pins`). The pin is an alarm
  for review, not a substitute for it. What protects the check script and the workflow from a PR that edits them: the pins
  cover the workflow and every gate script but NOT the check itself (a file cannot hash itself); the check is protected by
  CODEOWNERS and branch protection, which are NOT enforced by code in this module, plus the assembled-unit parity the
  orchestrator runs (the unit's copy must equal the module's).
- Environment is configuration for Ruby tools. Every gate command runs under `env -i` with PATH, HOME, LANG, TMPDIR,
  BUNDLE_PATH and ADVISORY_DB only. This also fixed a real defect found while proving it: the official image sets
  `BUNDLE_APP_CONFIG`, which silently moves Bundler's app config away from `.bundle/config`, so `BUNDLE_FROZEN` in that file had
  NOT been in force in the first pass's runs. With the environment cleared, frozen mode is active, and a gem cache built under
  the old environment no longer satisfies it (a fresh frozen install is the proof).

## Audit, shutdown, seeded faults
- `make audit-update` fetches ruby-advisory-db into `IN_RUBY_ADVISORY`; `make audit` is offline (`--no-update`) and fails closed
  when the database is missing. The `verify` job runs both on every pull request and push. There is no nightly job and no scheduled trigger (the check refuses one): an advisory published after the last push is not caught until the next one. A team that wants a nightly audit adds a schedule in its OWN repository, knowingly.
- `test/unit/test_shutdown_inflight.rb` starts the real Puma configuration, holds a 2 s request in flight, sends SIGTERM and
  asserts: readiness flips to 503 while the listener is still open, the in-flight request completes with its body, the process
  exits 0, and new connections are then refused.

## Third and fourth review lessons: close the file set, parse with the real parser, tests cannot exit green
- **The check does not lex Ruby.** The first versions found comments with a quote heuristic; `# rubocop:disable all` after a
  heredoc holding an apostrophe, `%q(it's)` or `?'` hid suppressions. Now two independent layers: (1) the hermetic check scans RAW
  TEXT for suppression markers (a comment is text, so a superset scan cannot miss one; the price is a false RED for a marker inside a
  string, which a selftest case documents), and blanks only full-line comments for its second-signal zone rules; (2) `gates/boundary.rb`
  parses with Ripper (stdlib, runs in the pinned image through `make check-fast`) and reads COMMENT TOKENS, so quoting cannot matter.
  Decision for the module selftest (ps-ci, no Ruby): the parser-backed rules are exercised by `test/architecture/test_boundary_gate.rb`
  (hostile units built in a temp dir, run through the real gate, inside `make check-fast`), not by the shell selftest.
- **Purity of core and orchestration is an allowlist**: constants (the unit's own namespace plus named value classes; `::X` only for
  those), receiverless calls (named Kernel helpers plus methods the zone itself defines, attr_* and Struct/Data members), a denylist
  only for reflection names, no top-level definitions at all (every zone file is `module Svc` / `module <Zone>` and literal
  require_relative lines), and `require_relative` resolved with realpath so a symlink cannot launder a target. Residual (documented, not
  enforced): a dependency that monkeypatches a value class at load time, refinements loaded from a gem, `method_missing` inside an
  allowlisted class. `test_boundaries.rb` adds the runtime proof that core loads alone.
- **Tests cannot exit green**: test sources may not name exit, exit!, abort, at_exit, after_run, skip, prepend, class_eval, SimpleCov,
  SystemExit, any Minitest constant but Minitest::Test, override the runner entry points, or define a class that exists elsewhere;
  `test/minitest/` plugin files and `*_plugin.rb` are refused. And `gates/run_tests.rb` does not trust an exit code: it runs the suite
  in a child, then fails unless the child's own summary shows runs > 0, assertions > 0, failures = errors = skips = 0 and line and
  branch coverage at or above the floors in the pinned `gates/coverage_floor.rb`. A run that ends before reporting has no summary and fails.
- **Closed world**: every file in the unit (git: tracked plus not-ignored; outside git: the whole tree) is pinned, parsed, or in a named
  class (`CLASSES` in the check). Symlinks (file or directory), special files, NUL bytes, undecodable files and anything under
  vendor/ coverage/ .steep/ at any depth fail; `config.ru` and `config/puma.rb` are pinned by content, any other file under `config/` fails.
  Not covered by a test: a FIFO or device file (the check refuses it by `lstat`, but reading one elsewhere in the check would block rather
  than pass, and no case plants one).
- **Signatures**: top-level `.rbs` declarations only under Svc, Rack, OpenTelemetry (`class Integer` with an `untyped` method is refused)
  and the number of `untyped` is ratcheted at today's count (31 in `sig/svc.rbs`, 7 in the stubs): lowering is free, raising needs a pin move.
- **The base's check decides**: on a pull request the pinned workflow takes `gates/unit-check.sh` from the BASE ref, fails when the PR's
  copy differs outside the pin table, and prints each moved pin as an annotation. What it cannot do: a PR that edits the workflow itself.
  That needs repository settings (CODEOWNERS on `.github/` and `gates/`, required review); README says so and does not claim otherwise.
  Lock files: a locked gem must come from rubygems.org with a checksum and the locked version must equal the Gemfile pin; this template
  does not inspect a locked gem's install hooks (native extensions run at install; the install is a container with the network and no
  secrets, and the lock's checksums fix the bytes). Residual, stated.
- **Gem cache is a named docker volume** (mounted at the image's own `/usr/local/bundle`): a bind-mounted macOS directory failed a native
  extension install ("Operation not permitted" on `install -m 0755 ... .so`) in 1 of 2 cold installs. The default name is keyed on the image digest, so a
  second run needs no network (`IN_RUBY_NETWORK=none make check-fast` passes warm). `BUNDLE_FROZEN=true` is in the gate's environment
  allowlist: the official image's `BUNDLE_APP_CONFIG` hides `.bundle/config`, so a bare `docker run ... bundle exec` is NOT frozen and
  re-resolves a drifted lock silently; through `gates/in-ruby.sh` the same drift is a failure and the lock is left untouched.

## Fifth review lesson: who writes the verdict
- The runner's verdict is not text. `gates/run_tests.rb` spawns the suite with a pipe (fd 3) and a nonce pipe (fd 4); the reporter in
  `gates/child_run.rb` signs one JSON record; the parent requires exit 0, the nonce, a test list equal to the `def test_*` set found with Ripper,
  all passes, and coverage from SimpleCov's result file in a parent-made directory (never stdout). A forged console summary, a redefined
  `assert`, a swallowed exception list or an early exit each leave a missing record, a different test set or a failing result.
- Test sources get the allowlist treatment (no dynamic callables, no process or output hooks, `rescue` only for named environment errors).
  Residual, stated: nothing here shows a test CAN fail. A test that asserts nothing real is caught only by mutation testing, which this
  template does not have (commercial licence), so test review is the control. Seeded faults in a copy (PRACTICES, earlier section) are
  evidence, not a gate.
- Receiver calls in core and orchestration are a closed method set, generated from the shipped zones and frozen. Names that shadow a Kernel
  method are refused, because the receiverless allowlist includes the zone's own `def` names.
- Lock: `BUNDLED WITH` pinned to the image's Bundler (image.lock BUNDLER_VERSION), `BUNDLE_VERSION=system` in the gate environment
  (reproduced: with a lock saying 2.3.27 and one altered checksum, Bundler 4.0.20 downloads 2.3.27 and installs; with `system` it reports the
  checksum mismatch), and the gem volume key includes the lock hash so an altered checksum cannot ride a warm cache.
- The base-ref comparison accepts exactly one pin table with a strict line grammar. A repin moves hashes only; origins (rubygems.org
  remote, lock sections) are checked by rules, not by the table. Every zone file holds the one module its path implies.

## Sixth review lesson: agreement between channels the tests can reach proves nothing
- Three layers, in this order of weight: (1) the CANARY (gates/run_tests.rb): after the normal run the unit is copied privately, the core is
  broken by one pinned edit, the same suite runs, and at least one test must fail. A forged verdict, a test that overwrote the report, a
  suite that asserts nothing about the core: green on the canary, hence red. Proven with the source rules AND the nonce check switched off
  (test_run_tests_gate.rb, cases forged_verdict and asserts_nothing, each with a neuter variant that must go green). Measured cost: about 7 s on top
  of a 10 s suite. (2) A channel the parent controls (NOT a seal: code running in the test process can reach it): nonce, pipe and reporter are locals of one lambda,
  the coverage directory has a random name and travels on an fd, the parent needs exactly [start, end] events with the nonce and the pid it spawned, and fails the run when
  a test modified a file of the unit. (3) The test-source ALLOWLIST (seventh lesson). Residual, stated: the canary is one seeded fault; a test that asserts nothing real is not caught while any
  other test notices the canary.
- Calls in the zones: no symbol built at run time (`:"x#{y}"`, `to_sym`, `intern`), and a symbol handed to a dispatcher (reduce, inject, map, send,
  then, tap ...) must be an operator (`+ - * / <=> max min`).
- Not built here: mutation testing (a follow-up; the sibling Go, Rust, Java and PHP modules have one).

## Seventh review lesson: a denylist of test-code constructs is not a control; an allowlist of what test code may express is
- A test file that reads /proc/self/maps and /proc/self/mem for the nonce, rebuilds the declared set with Ripper, writes a signed all-pass event to
  /proc/self/fd/3, writes coverage into a /tmp directory, prints the summary and leaves with exit!, turned a broken core green, while behaving honestly
  on the canary copy (it forges only when the core is unpatched). Nothing kept inside the test process is sealed against code running in it, and a test
  can detect the canary, so test code must not be ABLE to express it. Threat model, one paragraph: the verdict is protected by (i) what test code is
  allowed to express (allowlist, gates/test_allowlist.rb, enforced by gates/boundary.rb), (ii) the canary, (iii) the sandbox (read-only root, private tmpfs,
  own pid namespace, cap-drop ALL, no-new-privileges, pid check on the events). Arbitrary Ruby that gets past (i) can forge the verdict; so (i) is pinned
  infrastructure (the pins and the CI base-ref check) and so is test/support, the only place that touches files, processes, signals, ENV and threads.
- Allowlist: a constant a test names is the unit's, defined in the same file or in test_helper/support, or on the frozen list; no global, backtick, eval/send/method
  family, exit/fork/system/open, puts/print, no string with /proc, /dev/fd or /tmp/, require only of the unit, support and assertion libraries. The shipped tests
  were REWRITTEN to meet it (File/Dir/Process/Signal/ENV/Thread/Timeout/Open3/TCPSocket/YAML moved into narrow named Sandbox operations, none of which runs a
  caller-supplied command or hands out a handle).
- Hand-break tests are behavioural: test_run_tests_gate.rb disables ONE named check (a driver prepends an override; a renamed method fails loudly) and a
  hostile suite must turn green; nonce, pid, set, canary, tree each have one, and the coverage floor has pure-function rows.
- The dispatcher rule is boundary.rb's own: a String or a variable as the method name of reduce/inject/public_send/send is refused in core and orchestration.
- What this does NOT close: an allowlist is a parser rule; a gem that monkeypatches at load time, or a bug in the allowlist, still lets a test forge. The
  mutation step is still a follow-up.

## Eighth review lesson: the allowlist must cover the SHAPE of test code and the ARGUMENTS of the sandbox, not only names
- A test file that reopened `TestAmount` and `TestHttpApp` (classes of other files) and overrode `capture_exceptions` to return nil for the three failing
  tests turned a broken core green with no forging and no canary detection: the clash check ran in the gate process, which never loads the tests. Fix: Ripper
  over ALL test files together (a class or module is defined in exactly one file) plus a shape allowlist per test class (only test_*, setup, teardown and
  helpers that are not Minitest/Object/Kernel methods; super only in setup/teardown; no nested def, def self., class << x, alias; `Minitest::Test` only as a
  superclass), with the name list generated from the pinned Minitest and a drift row that fails when the gem version moves.
- Sandbox arguments: Server is private to the support file and its environment is SVC_[A-Z0-9_]+ with one-line values; symlink targets must resolve inside the
  sandbox, writes use NOFOLLOW and refuse a realpath outside it; readers see only a frozen list (production.yaml, Makefile, unit.mk, observability manifests,
  the test files) and never lib/, so a test cannot recognise the canary copy; the span-name contract gets a narrowly named operation, not the files.
- Probed: raise Interrupt / SystemExit / SignalException and exit 0 from a test never turn the run green (no signed verdict); a write into gates/ is caught by the
  tree digest (the unit is mounted read-only at /src and run from a writable copy, so the digest, not the mount, is what catches a write into the copy).
- Residual, stated: arbitrary Ruby past the pinned allowlist can still forge the verdict (documented limit); no mutation step (named follow-up).

## Ninth review lesson: the canary is one edit; per-class neutering needs its own layers
- `def teardown; failures.clear; super; end` in a test class's own file turned a broken `authorized?` green: the canary edits only `amount.rb`, which another class
  covers, so it still saw a failure. Two independent layers now, each proved alone: the source gate refuses every name that reads or rewrites Minitest's record of
  a run (STATE_CALLS, FRAMEWORK_IVARS), and the child counts a failure when it is raised, so the parent's `recorded == reported` check is red for a test that
  raised and reports a pass (mutant `record` in test_run_tests_gate.rb). The rule families of the source gate are neutered in test_gate_neuter.rb (the bash
  neuter script cannot run Ruby): each hostile file is red with the rule on and not reported by that family with exactly that method off.
- The README says what the canary proves (the suite as a whole can fail) and what it does not (every class); per-class neutering is the two layers.

## Tenth review lesson: refuse the class, not the spelling
- `raise NotImplementedError` in the lib plus a teardown spelled `%i[failures].each { |s| itself.then(&s).clear }` evaded both layers: the token denylist saw no
  ident, and the child rescued only StandardError and Minitest::Assertion. Fix at the class: (1) the child's frozen wrapper adds the growth of Minitest's own
  `failures` (measured at the call, so a later clear cannot undo it) to every exception that passes, records that every test went through the wrapper, and the
  parent checks the wrapper is still seated and Minitest's tables frozen; (2) the source gate refuses dynamic dispatch by node shape (block-pass other than a literal
  `&:name`, literal contents naming framework state, numeric escapes, `Minitest::Test::` chains); (3) a drift row for STATE_CALLS. Each layer is proved alone with a
  hermetic fixture and the other switched off through a driver that prepends an override on one named method.
- Side effect, wanted: the A2 absorb files are now also red for the runner alone (the overriding test never went through the wrapper).
- Residual, stated: code past the pinned allowlist that replaces the wrapper before it runs; no per-class canary; no mutation step.

## Eleventh review lesson: a check on who owns one method is not a check on the run
- A module prepended to `Minitest::Test` that overrides `run`, calls `capture_exceptions { nil }` and swallows the real body keeps the wrapper seated and called
  (`ran` 1, nothing recorded), so the owner-of-`capture_exceptions` check passes; on a broken lib it was stopped only because branch coverage fell below the floor.
  Fix: the child also records, before any test file loads, the owners of what drives a test and the ancestors of `Minitest::Test` up to the wrapper, and the parent
  is red naming what moved (`protocol_problems`, switchable as mutant `protocol`). Proved with the runner alone (layer 1 not involved): an overridden `run` and a
  bare prepend are RED, honest is green, and with only that check off the `run` row is green.
- `Minitest::Test` is not frozen on purpose: a prepend onto a frozen class raises `FrozenError`, which hides the attack from the check that is meant to name it.
- Residual, stated: arbitrary Ruby past the allowlist can hide failures (including by keeping coverage up); layer 2 narrows this and is not a seal, and it must stay
  in the gate. Mutation testing is a named follow-up, not done.
