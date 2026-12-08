# Ledger service (C++23), born at the standard

A units ledger with the same behaviour as the other service templates: deposits and withdrawals with a caller-chosen id,
idempotency through a bounded window, a journal the service rebuilds itself from, health, readiness, metrics, structured
logs, W3C trace context and a graceful drain. The domain is the example; the machinery is the point. Everything runs inside
images pinned by digest (`image.lock`); the unit has NO third-party dependency.

## Layout

| Zone | Path | Rule |
|------|------|------|
| core | `src/core/` | pure: no IO, no clock, no randomness, no global state, no exceptions (`std::expected`), no raw `new`/`delete` |
| orchestration | `src/orchestration/` | `SeenWindow` (`SVC_IDEMPOTENCY_WINDOW`, default 100000, cap 1000000), the journal port and decoder, `LedgerService` (recovery) |
| shell | `src/shell/` | HTTP on POSIX sockets, readiness, metrics, logs, trace context, config (the only `getenv`), SIGTERM drain |

`cmake/sources.txt` is the single list of translation units; `cmake/*.txt` hold the warning and hardening flags. CMake, the
GCC leg and the architecture gate all read those files.

## Decisions (each with what a team gives up)

- **C++23, using only `std::expected`, `std::from_chars` for integers, `std::span`, `starts_with`, `std::ranges` algorithms
  and designated initialisers.** GCC 15 and Clang 21 (with libstdc++) both ship them. The check refuses `<format>`, `<print>`
  and `<generator>`, which the pair does not both ship. Gives up: C++26 reflection and contracts, and teams on an older
  compiler.
- **Two compilers, two images.** `silkeh/clang:21` (Clang 21.1.8, CMake 3.31.6, clang-format, clang-tidy, sanitizer and
  libFuzzer runtimes) builds, tests, analyses and ships; the official `gcc:15` image (GCC 15.3.0) compiles the same
  sources with the same warning lists and runs the same tests (`gates/gcc-leg.sh`). They catch different things: GCC's
  `-Wuseless-cast` failed a planted build that Clang built without a warning (measured). Gives up: the official gcc image
  ships no CMake, so the GCC leg is a direct `g++` invocation over the shared lists, not a CMake build; and `silkeh/clang`
  is a community image: see "Trust decision: the community Clang image" below.
- **CMake presets, Unix Makefiles, no Ninja.** Neither pinned image ships Ninja, and fetching it would be a download outside
  the pins. `CMakePresets.json` has `dev`, `release`, `asan-ubsan`, `tsan` and `fuzz`, each with its own build directory.
  Gives up: Ninja's build speed (the whole build is ~20 s on two cores).
- **Zero third-party dependencies, runtime and test.** The HTTP server is ~300 lines on POSIX sockets, the test harness is 80
  lines in `tests/`. There is nothing to lock, hash, deny-list or audit, so none of that exists, and the check REFUSES the
  first one (`security/third-party.tsv` must stay header-only; no FetchContent, find_package of anything but Threads,
  add_subdirectory, download or submodule; every `#include` is this unit's, the standard library's or the POSIX allowlist).
  Adding a dependency means extending that check in the same change (hash-pinned fetch, deny list, offline proof, audit).
  Gives up: a real HTTP library's coverage (no TLS, no HTTP/2, no keep-alive, no chunked bodies) and gtest's tooling.
- **HTTP/1.1 on POSIX sockets, strict by construction.** One request per connection (`Connection: close`). Limits: request
  line 2048 bytes (414), head 8192 bytes (431), 32 headers (431), body 1024 bytes (413), query 512 bytes (414); methods GET and
  POST only (405); HTTP/1.0 and 1.1 only (505); every transfer coding, chunked included, is refused (501), `Expect` too
  (417); obsolete header folding, a malformed header name or value, a conflicting `Content-Length` (400); lengths and amounts
  parse with `std::from_chars` (overflow is an error, never a wrap); money is `int64` minor units. Read and write deadlines
  on every connection; a bounded accept queue (a full queue is answered 503); a fixed worker pool; SIGPIPE never raised.
  The probes `GET /healthz` and `GET /readyz` do not share that pool, and the probe lane cannot be used to starve them. The
  acceptor hands every new connection to a triage thread that sleeps in `poll()` until a connection arrives, a socket is
  readable or the earliest deadline passes (no idle wake-ups, no blocking call). A connection is a PROBE CANDIDATE only
  when its COMPLETE head (through the blank line, at most 1024 bytes) is already in the kernel buffer and starts with `GET
  /healthz` or `GET /readyz`; the two probe workers then re-parse it with the real parser, serve it only if it is exactly
  `GET /healthz` or `/readyz` with no query, no body and nothing after the head, and never read from the client. Everything
  else, including a probe-looking prefix that never completes (it waits at most 200 ms in triage), goes to the ORDINARY
  lane, where every limit and route rule applies; a candidate the probe workers refuse is handed to the ordinary lane the
  same way.
  Connections still in triage are capped as a whole (256 with the 200 ms wait, plus 32 held only 20 ms, counted in the queue AND
  in the triage thread's own batch); past the cap a connection skips triage, gets one immediate non-blocking look and goes to the
  probe or ordinary lane. A probe worker whose consume of the peeked head comes up short closes the connection (never hands on a
  half-read head), and a connection demoted after `stop()` is closed, not queued.
  The cap is a bounded heuristic, not a guarantee: above it, a probe whose bytes lag its SYN (nothing to see at the immediate look)
  goes to the ORDINARY lane and can wait behind slow clients, and the two-tier wait (200 ms below 256, 20 ms for the 32 above) is one
  counter and one hard cap of 288 with an occupancy-dependent wait, chosen because a single cap with only the immediate look starved
  one real probe in 25 runs of the burst test. The counter is exposed as the gauge `svc_triage_pending`. Under hostile or heavy load
  point the orchestrator's probes at the separate probe listener (`SVC_PROBE_PORT`, `SVC_PROBE_HOST`): that is the real fix, because
  it is not reachable by the clients that cause the load.
  Queue policy: a full probe queue (16) falls back to the ordinary queue, and a full ordinary queue is answered
  `503 busy` inline with one non-blocking send; nothing is closed silently. Measured with 3 flooding threads on 2 cores
  (100,000 to 150,000 complete fake probes in 1.5 s) the worst latency of 30 real probes was 63 to 69 ms, one of the 30 was
  answered 503 once, and 30 of 30 ordinary requests were applied (14 runs: worst latency 48 to 73 ms in 11, about 1.0 to 1.15 s in 3, one SYN retransmit when the kernel backlog overflowed). No per-source limit: behind a proxy or NAT every client
  has the same address, so a per-address cap would be either useless or an outage; resource bounds (queue sizes, 256 pending
  connections, deadlines) are the protection. For a hostile network use the stronger option, which is implemented:
  `SVC_PROBE_PORT` (and `SVC_PROBE_HOST`, default 127.0.0.1) starts a second listener that serves ONLY `/healthz` and
  `/readyz` (everything else is 404); bind it to an address the untrusted clients cannot reach and point the orchestrator
  at it. Off by default.
  EMFILE, ENFILE, ENOBUFS or ENOMEM the acceptor sleeps 100 ms per failure instead of spinning, counts it in
  `svc_accept_errors_total` and logs once per burst.
- **The toolchain image cannot write your repository.** `gates/in-toolchain.sh` mounts the unit READ-ONLY and only `build/`
  writable (in a single-unit repo the unit is the repository root, `.git` included). Each writable mount source must be a
  real directory of the unit: a symlink named `build` (a committed `build -> .` would hand the whole repository to the
  image, because docker follows a symlink in a mount source) is refused by the wrapper before docker runs and by the module
  check (`readable` fails any symlink, also under the names the walk otherwise skips). Rewriting sources is the explicit
  argument `--fix` (only `make fmt` passes it; it adds `src/`, `tests/` and `fuzz/`, never `.git`, `gates/` or a build file);
  an exported `IN_TOOLCHAIN_FIX` is refused, not obeyed. The wrapper has no `timeout docker run`, no removal by name, no
  cidfile and no detached run, and the check refuses all four.
- **Recovery, built to the rules the sibling templates learned** (each has a test and a red control in the selftest):
  a journal entry the core refuses fails recovery naming its index and id, never an amount; replay applies EVERY entry
  whatever the window says; a re-seen id ends at its LAST occurrence in the rebuilt window (live window 1, journal `[a, b, a]`,
  recover with window 3, apply `c`, `d`: `a` is then a duplicate and `b` applies); recovery runs once (a second call, one
  after a command, one after a failure are refused); NOTHING is served before it succeeded, and the guard is the positive
  state `recovered` (readiness is false until then and after a failure; commands and `/balance` answer 503); a journal
  with a repeated, skipped or out-of-order sequence number, a malformed line, an unknown kind or a bad id is a recovery fault
  (the same id in two records is legal: it left the bounded window in between); an unknown event kind is refused on replay
  and on the live path (`Ledger::decide` switches over the closed `Kind` with one `default` that returns `UnknownKind`;
  nothing defaults to a withdrawal). The listener starts BEFORE recovery and answers 503 on everything but `/healthz` and
  `/metrics` until the ledger has recovered.
- **The journal is in memory** (`MemoryStore`), as in the siblings; `SVC_JOURNAL_FILE` loads a text journal at boot
  (`<seq> <deposit|withdraw> <id> <amount>` per line) so recovery is exercised end to end. Appends are not written back.

## Gates (`make check-fast`, `make verify`; every one runs in a pinned image, no network, read-only root, no capability)

| Target | What | Red control (measured) | Time, warm images |
|--------|------|------------------------|-------------------|
| `preflight` | the module check, hermetic, python3 only | the selftest: 228 cases, one mutation per rule | 1 s |
| `toolchain` | compiler and CMake are the versions in `image.lock` | a lock edited by hand fails | 1 s |
| `fmt-check` | `clang-format --dry-run -Werror` against `.clang-format` | mis-spaced declaration | 1 s |
| `compile` | Clang 21, `-std=c++23`, `-Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow -Wnon-virtual-dtor -Wold-style-cast -Wcast-align -Wnull-dereference -Wformat=2 -Woverloaded-virtual -Wdouble-promotion -Wimplicit-fallthrough -Wcast-qual -Wunused -Wundef -Wthread-safety -Wcomma ...` `-Werror`, from clean | unused variable | 19 s |
| `test` | 79 unit, property and socket tests; the runner's summary line is the verdict (zero tests, a failure or a skip is red) | a flipped expectation; a runner printing `0 run` or `1 skipped` | 1 s |
| `architecture` | `gates/arch-check.py`: the compiler's own `-H` include tree per core file plus `nm` over the core's objects, with 26 planted-violation fixtures and a clean control | `<chrono>` in the core; a `getenv` call; a writable global | 10 s |
| `gcc-test` | the same sources and flags with GCC 15.3, `-Werror`, same tests | a `static_cast` to the same type: GCC red, Clang green | 15 s |
| `tidy` | clang-tidy over `src/` (bugprone, cert, concurrency, cppcoreguidelines, misc, modernize, performance, readability), warnings as errors, `.clang-tidy` lists what is disabled and why | a raw `new` in the shell | 78 s |
| `tidy-tests` | the same over `tests/` and `fuzz/` (from the compile databases of the dev and fuzz presets) with `tests/.clang-tidy` listing what it relaxes and why (macro-shaped checks, test scaffolding); a separate step so each stays under two minutes | a raw `new` in a test | 77 s |
| `asan` | the whole suite under AddressSanitizer + UndefinedBehaviorSanitizer + LeakSanitizer, halting on the first report | a leak, a heap overread, a signed overflow | 23 s |
| `tsan` | the whole suite under ThreadSanitizer (8 client threads against a 4-thread pool) | an unsynchronised counter | 20 s |
| `hardening` | release build with `-D_FORTIFY_SOURCE=3 -D_GLIBCXX_ASSERTIONS -fstack-protector-strong -fstack-clash-protection -fPIE`, `-pie -z relro -z now -z noexecstack` `-ftrivial-auto-var-init=zero` and the branch protection of the CPU, then `readelf` ON THE BINARY: PIE, full RELRO, non-executable stack, `__stack_chk_fail`, a `__*_chk` import, the GNU property note (BTI and PAC on aarch64), and `compile_commands.json` for every unit (fortify, `_GLIBCXX_ASSERTIONS`, stack protector, stack clash, trivial init) | no stack protector; no `-z now`; `-no-pie` | 7 s |
| `fuzz` | libFuzzer on the HTTP parser and the journal decoder (with recovery) from checked-in seed corpora, ASan+UBSan, 10 s each | a planted null write on one input byte | 24 s |
| `image` | `docker build --network none` of the Dockerfile; its build stage runs `gates/hardening-check.py` on the binary IT ships (same release preset), so the shipped artifact is read, not a look-alike | `-DSVC_HARDEN=OFF` in the Dockerfile fails the build | 30 s |
| `sbom` | CycloneDX of the toolchain and runtime images and the (empty) third-party ledger | n/a | 0 s |

Measured on a laptop (Apple Silicon, Docker Desktop, two cores per container, images already pulled): `check-fast` about
35 s, `verify` about 3.5 minutes. A cold CI runner adds the three image pulls. The workflow is ONE job (`make verify`) with a
20 minute timeout and a cache of `build/` keyed on the content of the build files, the sources and `image.lock`.

### Sanitizer and fuzzer limits

Every sanitizer ran with the container's default seccomp profile, `--cap-drop ALL` and no ptrace: LeakSanitizer reported a
planted leak, ThreadSanitizer a planted race, and libFuzzer ran 5 to 7 million inputs per target in 10 s, so none needed a
privilege and none was added. The sanitizer runtimes are Clang's; the GCC leg runs no sanitizer. The fuzz corpora are small
seeds and the run is a 10 s smoke, not a campaign.

### Hardening: what is and is not verified

PIE, full RELRO, non-executable stack, stack protector, `_FORTIFY_SOURCE` and the GNU property note are read from the
binary, and the gate reads the SAME binary the Dockerfile ships: the image build runs `gates/hardening-check.py` on its own
release artifact. `-fstack-clash-protection`, `_GLIBCXX_ASSERTIONS` and `-ftrivial-auto-var-init=zero` leave no mark in the
ELF, so for every translation unit of the release preset the gate checks them in `compile_commands.json` only.
`-ftrivial-auto-var-init=zero` is accepted by both pinned compilers (compiled and run with Clang 21 and GCC 15) and was chosen
over `pattern`: the shipped binary should turn an uninitialised read into a deterministic zero (null pointers, no leaked stack
bytes); `pattern` is the better bug-finder and belongs in a debug run, not in what ships. Clang CFI is not enabled (it needs LTO and a
hidden-visibility link).

On aarch64 the branch flag is `-mbranch-protection=standard` (BTI and PAC). The first pass shipped `pac-ret` only, because with
`standard` the service died with SIGILL on its first command. The diagnosis was run in the pinned images, offline: `readelf
-n` shows BTI and PAC on every startup object of the toolchain image and on the runtime image's `libc.so.6`,
`libstdc++.so.6`, `libgcc_s.so.1`, `libm.so.6` and `ld-linux-aarch64.so.1`, and a link with `-z bti-report=error` passes, so
no linked object was unmarked and the runtime libraries are NOT the culprit. A SIGILL handler in a BTI test build put the
fault at `__aarch64_ldadd8_relax`, called from `Metrics::command`: the outline-atomics helpers that `libgcc.a` links statically
have no `bti` landing pad, and `-fno-plt` made the call indirect (`blr` through the GOT), which a BTI binary refuses. Two
fixes were measured: `-mno-outline-atomics` (all tests pass, but every atomic becomes an LL/SC loop, correct and slower under
contention, and the runtime loses LSE selection) and dropping `-fno-plt`. The second is taken: with outline atomics ON and
`-fno-plt` removed the link passes with `-z bti-report=error`, the property note shows `BTI, PAC`, all tests pass and the
binary runs in the distroless image, and nothing depended on `-fno-plt` (with `-z now`, full RELRO, already proven by the
gate, every symbol is bound at load, so `-fno-plt` bought nothing; the module check refuses it back). The helper
symbols stay linked and are called directly.
On x86_64 the flag is `-fcf-protection=full` (IBT, SHSTK); that path was NOT executed here (the proof ran on
aarch64), only CI's x86_64 runner exercises it.

## Trust decision: the community Clang image

`silkeh/clang` is a community image, not an upstream project's: its maintainer, not the LLVM project, decides what it
contains. What the pin by digest gives: the bytes cannot change under the name (a re-pushed tag, a compromised later
release, or a registry swap is not picked up), every gate and the release binary are reproducible against one manifest, and the
version check in `make toolchain` fails when the image is not Clang 21.1.8 and CMake 3.31.6. What it does NOT give: any
statement about who built those bytes, from which sources, or whether the build is reproducible; the image is Debian 13
plus the maintainer's choice of packages, so a malicious or mistaken image pinned today stays pinned. The compiler that
builds the shipped binary is therefore trusted code.

What a team should do before relying on it: mirror the exact digest into its own registry (`docker pull` by digest, `docker
tag`, push; change `CLANG_IMAGE` to the mirror's `name@sha256:` reference, which is the same digest) so the pull no longer
depends on a third party's account, or rebuild an equivalent from upstream: a `debian:trixie` base (official, pinned by
digest) plus `clang-21`, `lld`, `clang-tidy-21`, `clang-format-21`, `cmake` and `libstdc++-14-dev` from the Debian or
apt.llvm.org packages, built in a pipeline that has the network, then pushed to its registry and pinned the same way.
To re-pin: pull the new tag, read the digest (`docker images --digests`), edit `CLANG_IMAGE`, `CLANG_VERSION` and
`CMAKE_VERSION` in `image.lock` together, run `make verify`; the module check refuses a tag without a digest or a version
that disagrees with the tag.

Why no official image was used (checked 2026-12-08 with `docker manifest inspect`): there is no official `clang` or `llvm`
image on Docker Hub (`clang:21` and `llvm:21` do not exist); the official `gcc` image has GCC, `make` and Python but no
CMake, no clang-tidy, no clang-format and no sanitizer-capable Clang, which is why it is used only for the second compiler;
the official `debian` and `ubuntu` images would need `apt` to install the toolchain, and the gates run with `--network none`
and the build is allowed no network beyond pulling pinned images. `silkeh/clang` was the smallest image found that carries
Clang, CMake, clang-tidy, clang-format, lld and the sanitizer and libFuzzer runtimes together.

## Not proven / not provided

- No dependency audit: `osv-scanner` has no C++ source-dependency format and the unit has no dependency to give it. There
  is no `make audit` target and the check refuses one (it would be a claim without a scanner). The SBOM lists the images by
  digest; it is a statement of inputs, not a scan of the binary.
- Only `aarch64` ran. The x86_64 hardening flags, the Linux/x86 sanitizer behaviour and the CI workflow itself were not run.
- Coverage and a mutation score are not claimed. The arch fixtures are not clang-tidy'd (they are planted violations); tests
  and fuzz targets are, with the relaxations listed in `tests/.clang-tidy`.
- The shell (sockets, threads) is covered by loopback tests and one end-to-end run, not by a load or soak test; no TLS, no
  authentication on the write routes, no span exporter.
- The window "before recovery" is covered by tests (a not-yet-recovered service behind the real server); the end-to-end run
  covers ready after a good journal and not ready after a bad one, not the instant in between.
- The check reads the unit; it does not prove that the digests resolve, nor that the flags are what the compilers accept (the
  build gates judge that).
