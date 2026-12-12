---
id: service-runtime-choice
cite: ddia2:ch02
edition: 2e
evidence: anecdotal
thresholds: derived
decision: which language runtime a new service is built on, chosen from the runtimes the repository has a born-at-the-standard template for, by latency tail, throughput per core, cold start, team skill and ecosystem
tools: service-go, service-node, service-python, service-rust, service-php, service-dotnet, service-ruby, service-java, service-kotlin, service-elixir, service-scala, service-cpp
related: end-to-end-and-layering, tail-latency-and-fanout, faas-fit-for-data-heavy-workloads
---
## When
Preconditions: A new service is being started, its p99 latency target and peak request rate are written down, and you can name which runtime the owning team already operates in production. [own: the team's operating experience outweighs a benchmark gap, since the on-call burden lands on that team]
Scale: Decide at the first design, before any code; reversing later costs a rewrite of at least the first build, about one to two times the original build effort for a service with a store and a client contract. [own: assuming a rewrite repeats the design work and adds migration and dual running] Numeric bar: a rewrite cost of 1 to 2 times the original build. [own: one to two times the build effort is the card's own rewrite estimate]
## Choose
- State the requirement as a percentile and a rate (p99 under 50 ms at 500 requests per second), then pick the runtime from that, never from a mean. [cite: ddia2:ch02]
- Pick Go for network services with many concurrent connections and a modest p99 target: one binary, cheap concurrency, a short start. [own: assuming the team has no strong prior runtime, Go has the lowest ramp for a first service] [tools: service-go]
- Pick Rust when the p99 must stay flat under load, because there is no collector pause, or when memory use per instance is the cost driver; accept slower builds and a longer ramp. [cite: paper:tail-scale] [tools: service-rust]
- Pick Node when the service is mostly I/O glue and shares types with a TypeScript front end, and keep CPU-bound work off the event loop. [own: one thread runs the JavaScript, so a long computation delays every request in flight] [tools: service-node]
- Pick Python when the service sits next to data or model code in the same language, and accept a lower rate per core, answered by more instances. [own: assuming the interpreter limits one process to about one busy core] [tools: service-python]
- Pick .NET, PHP or Ruby when the team already runs that runtime and its framework: the module gives each the same three zones, so the architecture does not depend on the choice. [own: a team's existing runbooks and hires are worth more than a speed gap that depends on the workload: CPU-bound work can differ by an order of magnitude between runtimes while I/O-bound services differ far less, so measure the service's own profile] [tools: service-dotnet, service-php, service-ruby]
- Pick Java, Kotlin or Scala when the team already operates the JVM: the three templates share one pinned JDK 25 build image and one distroless runtime image, so the choice among them is language and null handling, not operations. [own: three templates on one image make the operating cost identical, assuming the JVM is already run] [tools: service-java, service-kotlin, service-scala]
- Pick Elixir when state is naturally one writer per entity and restart-on-crash is the design; accept a runtime, a toolchain and a patch cadence nobody else in the company runs, and note its recovery is proven only against an in-memory store. [own: supervised single writers fit per-entity serialisation but a new runtime adds one more on-call skill set] [tools: service-elixir]
- Pick C++ only when a measured latency or memory limit rules out the other runtimes and the team can own sanitizers and binary hardening: its template has no third-party dependency, so it ships no dependency audit, and only one CPU architecture was run. [own: manual memory rules and a thin ecosystem multiply review cost, so the measured limit must justify them] [tools: service-cpp]
- Price cold start and image size when the service scales from zero; a runtime with a long start or a large image needs warm instances. [cite: paper:firecracker]
## Avoid
- Choosing by a micro-benchmark of one endpoint; the p99 of the real fan-out path and the team's skill decide. [cite: paper:tail-scale]
- Running a second new runtime in the same quarter as a first one; every runtime adds a base image, a pinned toolchain, a patch cadence and an on-call skill set. [own: each runtime multiplies upgrade and incident work by one more stack]
## Trade-offs
A fast runtime costs build time and hiring effort; a familiar one costs instances. Reverse the choice when the measured p99 or the instance bill misses the written target by 2 x after one tuning round. [own: assuming one tuning round recovers the cheap gains, a 2 x gap is structural]

Reversal trigger: Reopen the runtime choice when p99 latency tail exceeds budget by 2 times on the chosen one or hiring cost for it exceeds 1.5 times a comparable runtime. [own: double the budget cannot be fixed by tuning]

## Failure modes
- The p99 target is missed under load. Detect with a per-endpoint latency histogram and an alert when p99 exceeds the target for 10 minutes.
- Instances sized for peak sit idle. Detect with CPU utilisation per instance below 20 percent over a week.
- The runtime falls out of support. Detect with a scheduled check of the pinned runtime version against the vendor's end-of-life date.
## Alternatives
- Go: the default for concurrent network services, built with service-go. [tools: service-go]
- Rust: flat tail and low memory, built with service-rust. [tools: service-rust]
- Node: shared types with a TypeScript front end, built with service-node. [tools: service-node]
- Python: data and model adjacency, built with service-python. [tools: service-python]
- .NET: built with service-dotnet; PHP: built with service-php; Ruby: built with service-ruby, each when the team already operates it. [tools: service-dotnet, service-php, service-ruby]
- Java: built with service-java, whose JDK 25 build image and distroless runtime image are pinned by digest in its image.lock, when the team already operates the JVM. [tools: service-java]
- Kotlin: built with service-kotlin, which shares service-java's pinned JDK 25 build image and distroless runtime image, treats every compiler warning and every Java nullability annotation as an error, and judges purity on bytecode, when the team already operates the JVM and wants null safety in the language. [tools: service-kotlin]
- Elixir: built with service-elixir, on the BEAM with a supervised single writer per piece of state, whose Elixir and OTP toolchain image and runtime image are pinned by digest in its image.lock, and whose architecture rules read compiled modules, when the team already operates the BEAM or wants lightweight processes and fault isolation. [tools: service-elixir]
- Scala: built with service-scala, which shares service-java's pinned JDK 25 build image and distroless runtime image, locks and checksum-verifies even the Scala 3 compiler and its bridge, treats every compiler warning and every null as an error (explicit nulls), and judges core purity on bytecode, when the team already writes Scala 3 or wants an immutable-ADT domain model on the JVM and accepts Gradle rather than sbt. [tools: service-scala]
- C++: built with service-cpp, which has no third-party dependency, builds and tests with Clang and GCC from images pinned by digest, runs the whole suite under the address, undefined-behaviour and thread sanitizers, reads the hardening of the built binary, and judges core purity on the compiler's own header lists and object symbols, when the team already writes C++23 or needs no runtime beyond libstdc++. [tools: service-cpp]
- Functions-as-a-service or a managed platform runtime: none in tree.
