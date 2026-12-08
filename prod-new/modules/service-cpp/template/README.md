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
  is a community image (pinned by digest, Debian 13 underneath), not an upstream-official one.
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
| `test` | 70 unit, property and socket tests; the runner's summary line is the verdict (zero tests, a failure or a skip is red) | a flipped expectation; a runner printing `0 run` or `1 skipped` | 1 s |
| `architecture` | `gates/arch-check.py`: the compiler's own `-H` include tree per core file plus `nm` over the core's objects, with 26 planted-violation fixtures and a clean control | `<chrono>` in the core; a `getenv` call; a writable global | 10 s |
| `gcc-test` | the same sources and flags with GCC 15.3, `-Werror`, same tests | a `static_cast` to the same type: GCC red, Clang green | 15 s |
| `tidy` | clang-tidy (bugprone, cert, concurrency, cppcoreguidelines, misc, modernize, performance, readability), warnings as errors, `.clang-tidy` lists what is disabled and why | a raw `new` in the shell | 76 s |
| `asan` | the whole suite under AddressSanitizer + UndefinedBehaviorSanitizer + LeakSanitizer, halting on the first report | a leak, a heap overread, a signed overflow | 23 s |
| `tsan` | the whole suite under ThreadSanitizer (8 client threads against a 4-thread pool) | an unsynchronised counter | 20 s |
| `hardening` | release build with `-D_FORTIFY_SOURCE=3 -D_GLIBCXX_ASSERTIONS -fstack-protector-strong -fstack-clash-protection -fPIE -fno-plt`, `-pie -z relro -z now -z noexecstack` and the branch-protection flag of the CPU, then `readelf` ON THE BINARY: PIE, full RELRO, non-executable stack, `__stack_chk_fail`, a `__*_chk` import, the GNU property note | no stack protector; no `-z now`; `-no-pie` | 7 s |
| `fuzz` | libFuzzer on the HTTP parser and the journal decoder (with recovery) from checked-in seed corpora, ASan+UBSan, 10 s each | a planted null write on one input byte | 24 s |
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

PIE, full RELRO, non-executable stack, stack protector and `_FORTIFY_SOURCE` are read from the binary. `-fstack-clash-protection`
leaves no mark in the ELF; the gate checks it in `compile_commands.json` only. On aarch64 the branch flag is
`-mbranch-protection=pac-ret` (return-address signing, a `PAC` GNU property); `standard` (PAC + BTI) was tried and the
service died with SIGILL on its first command in the runtime image, so BTI is NOT enabled and the cause was not chased. On
x86_64 it is `-fcf-protection=full` (IBT, SHSTK); that path was NOT executed here (the proof ran on aarch64), only CI's
x86_64 runner exercises it. Clang CFI is not enabled (it needs LTO and a hidden-visibility link).

## Not proven / not provided

- No dependency audit: `osv-scanner` has no C++ source-dependency format and the unit has no dependency to give it. There
  is no `make audit` target and the check refuses one (it would be a claim without a scanner). The SBOM lists the images by
  digest; it is a statement of inputs, not a scan of the binary.
- Only `aarch64` ran. The x86_64 hardening flags, the Linux/x86 sanitizer behaviour and the CI workflow itself were not run.
- Coverage and a mutation score are not claimed. Tests, `fuzz/` and the arch fixtures are not clang-tidy'd (the compiler's
  `-Werror` set applies to them).
- The shell (sockets, threads) is covered by loopback tests and one end-to-end run, not by a load or soak test; no TLS, no
  authentication on the write routes, no span exporter.
- The window "before recovery" is covered by tests (a not-yet-recovered service behind the real server); the end-to-end run
  covers ready after a good journal and not ready after a bad one, not the instant in between.
- The check reads the unit; it does not prove that the digests resolve, nor that the flags are what the compilers accept (the
  build gates judge that).
