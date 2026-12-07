# Brief addendum: service (language) modules — lessons from the first review (service-dotnet, 2026-12-07)

The first .NET module was rejected: 23 of 32 bypasses passed its hermetic check and its selftest never ran the shipped wrapper. Every new service module applies these from the first line.

1. The hermetic check DISCOVERS and ALLOWLISTS. Walk the unit; the set of build-relevant files (build scripts, settings, version catalogs, lock/verification files, wrapper files, lint/analysis configs, CI workflow) must EQUAL a pinned list. An extra build file (nested settings, an included fragment, a new subproject, a nested lint config) fails. Every subproject found is checked; no hard-coded project list.
2. Build invocations in Makefile/unit.mk, Dockerfile, gate scripts and the workflow are parsed into argv and matched against a pinned allowlist of commands and flags. Extra properties/flags, `|| true`, `|| :`, a leading `-` on a recipe line, `continue-on-error` fail, case-insensitively.
3. Suppressions are found after stripping comments and strings, in every spelling.
4. Zone graph computed from ALL dependency declarations (split multi-valued entries); no reflection/loading by name and no environment/config access in core; config access in exactly one file.
5. Images: every FROM is `<pinned registry>/<pinned repo>@sha256:<digest in image.lock>`; final stage is the runtime one; no root after the non-root line.
6. Workflow parsed as YAML: minimal top-level permissions, no wider job-level ones; every `uses:` pinned to a 40-hex SHA; no secrets in any spelling; `paths` filter derived from the pinned file list.
7. The selftest exercises the SHIPPED wrapper end to end (clean rc 0; broken rc 1 + message). Wrapper mutants (swallow the failure rc; ignore the directory argument) must turn it RED. A neuter keeps the rule registered and makes it return nothing; unregistering proves nothing.
8. `make verify` whole, the audit target and the image targets are RUN at least once; never-run is reported as never-run.
9. Shutdown test holds a request in flight; config rejects drain > shutdown timeout. A hand-rendered metrics endpoint needs correct exposition for counters, gauges, histograms, with tests; prefer the maintained exporter.
10. The author tries ten bypasses of their own and reports them.

## Second lesson (service-dotnet review 2, 2026-12-07): pin infrastructure by content, parse only what developers edit

Allowlisting by parsing closed the first 23 bypasses and 16 of 24 fresh ones still passed: hand parsers of Makefile, Dockerfile, workflow YAML, shell and build XML cannot be closed one construct at a time (target-specific variables, `; exit 0`, `env: MAKEFLAGS: -i`, `shell: true {0}`, flow-style steps, `-e Property=…` into the build container, `RUN a; sed …`).

11. Infrastructure files nobody has a reason to edit (Makefile, unit.mk, Dockerfile, gates/*, workflow, root build settings, lint config, package-source config, tool manifests, image.lock) are PINNED BY sha256 in the check, computed with the slot tokens normalised. Any edit fails with "pinned infrastructure: change the template and update the pin in the same change". Parsers remain only for files developers edit daily (project files, dependency versions, lock files, sources).
12. Environment is configuration for most build tools (MSBuild properties, GRADLE_OPTS / ORG_GRADLE_PROJECT_*, COMPOSER_*, BUNDLE_*, RUBYOPT, PHP_INI_SCAN_DIR, NODE_OPTIONS): the gate script passes an explicit allowlist of environment names into the build container and clears the rest; a real build with a hostile variable set must stay red on a planted violation.
13. Build outputs and generated-code markers are escapes: any tracked file under the build-output dirs fails; headers/attributes/suffixes that make the analyser skip a file fail.
14. The workflow never skips to green in the single-repo layout: a missing marker file is a failure. Say what protects the gate script and workflow from a PR that edits them (pins + CODEOWNERS/branch protection) and whether it is enforced by code.
15. A mutation threshold met with zero margin is not met: kill the survivors or justify each; set the break value below the achieved score with real margin.
16. README "Changing the unit": the steps and the regenerate command for adding a dependency, a source file, a project, an env var. A gate that blocks day-two work without a documented path gets disabled.

## Third lesson (2026-12-07, third review of service-dotnet): close the file set

Pinning infrastructure and parsing sources still left bypasses, all of one shape: a file the BUILD reads and the CHECK never looks at.

- **Closed world.** Every tracked file of the unit is pinned, parsed, or in a named allowlisted class (docs, test data). Anything else FAILS. Directories the check skips while walking (build output, caches, tool output) must hold NO tracked file: skip-list and "tracked file here fails" are the same list.
- **A file the check cannot read is a FAIL**, never an empty file: undecodable encoding, a symlink, a special file.
- **Ancestors count.** In the monorepo layout the build tool walks UP for convention files (build props/targets/rsp, tool manifests, package-manager config, lint config). Ship a pinned stopper file in the unit where the tool supports one, and scan the ancestors to the repository root for the convention names.
- **The tool's own notion of "generated" or "ignored"** (file-name patterns, header markers) is the list to refuse; take it from the tool's documentation, not from memory.
- **Skips on cited tests.** A test named by production.yaml cannot carry the framework's skip marker.
- Residual, documented not enforced: the check cannot pin itself; re-pinning is self-approving unless the workflow compares the pin table with the base ref and annotates.

## Fourth lesson (2026-12-07, review of service-php): the check that runs is the BASE's, tests cannot exit green, purity is an allowlist

- **The shipped check cannot pin itself**, and three modules stopped there. Do the part code can do: on a pull request the pinned workflow runs the check taken from the BASE ref (`git show <base>:gates/unit-check…` into a temp file) against the PR's tree, and fails if the PR's copy differs from the base's unless the diff is the pin table only — in which case it prints the moved pins as an annotation. What remains (a PR that edits the workflow itself) needs repository settings; README says exactly that and never claims `gates/*` is pinned when it is not.
- **Lock files**: a locked package's source must match the package (owner/repo derived from its name or an allowlist), its version must satisfy the manifest constraint, and a locked package cannot add autoload or install hooks. A hash that is merely present proves nothing.
- **A test run that fails must exit non-zero whatever the test code does**: the runner is configured to fail on skipped, incomplete, risky and warning; test sources may not call exit, register a shutdown handler, or carry the framework's skip or platform-requirement markers.
- **Purity of the core zone is an ALLOWLIST** of permitted functions, classes and language constructs, parsed with the language's real parser; a denylist of impure calls always misses some (time, process, output, randomness, superglobals, dynamic callables, variable variables).
- **Readiness during drain** is asserted by a test that observes it, or the README does not claim it.

## Fifth lesson (2026-12-07, second review of service-php): who writes the verdict, and what a repin may move

- **The verdict never comes from a file the tested process can write.** A test rewrote the report from a shutdown hook and the gate read the forgery. The parent runs the suite as a child and requires three things to agree: exit status, the console summary it captured itself, and a report written where the child cannot reach.
- **Test sources get the same allowlist treatment as the pure core**: no dynamic callables, no process or output hooks. A denylist of literal names is defeated by one indirection.
- **A base-ref comparison that strips "the pin table" must accept exactly one table**, extracted by the same parser that loads it, with a strict line grammar. Stripping by a text range lets a second fake block carry code, and once merged the base check is dead for every later change.
- **A repin may move hashes, never origins.** Which repository a locked package comes from, whether it runs code at load, and whether it is reachable from the declared dependencies live in a reviewed table that the repin command does not rewrite.
- **One namespace or module per file, equal to the one its path implies.** Otherwise a file in the outer zone defines a function inside the core's namespace and shadows a builtin there.
- A threshold in a gate helper needs its own test and mutation; "the selftest is green" said nothing about it.

## Sixth lesson (2026-12-07, third review of service-php, first of service-java): agreement between channels the judged process can all write proves nothing

Three "independent" sources (exit status, console summary, report file) were all forged by one test, twice, once the name denylist was sidestepped. And a unit that fails its own gate right after assembly cannot be registered.

- **Prove the suite can fail.** After the normal run the gate runs the same suite against a private copy with one fixed, behaviour-changing edit to the core (asserted applied) and requires a failure. A suite that stays green on the canary is red: it forges its verdict or asserts nothing. This holds even if every source rule is bypassed.
- **Discovery equality in the parent**: the set of test methods the parent parses from the files must all appear, passed, in the report.
- **Test sources are an allowlist of calls, not a list of forbidden names**: the unit's own code, the assertion API, a short list of pure builtins. A scanner that crashes on new syntax must fail cleanly, naming file and line.
- **The gate script the verdict step executes must not be writable by the tests** (a test rewrote it and the run printed ok).
- **In a monorepo the unit must say who runs its gate, structurally** (the root matrix workflow covering it), and a freshly assembled repository in either layout must pass the unit's own gate — that is a selftest case, with a sibling service present.

## Addendum to the sixth lesson (2026-12-07, fourth review of service-ruby): nothing inside the test process is sealed, and a canary is detectable

One ordinary test file read the nonce out of its own process memory, reopened the verdict descriptor through the process filesystem, daemonised to exit 0, and forged only when the core still had its unpatched text, so the canary copy saw honest tests. Consequences:

- **The load-bearing layer is what test code is ALLOWED to express**: an allowlist of constants and calls (the unit's own code, the assertion API, pure value classes, one pinned temp-dir helper). Process, file, directory, reflection, globals, output and any path literal are refused by construction. Build this first, not last.
- The canary and the parent-side checks are defence in depth and catch honest mistakes (a suite that cannot fail); they do not stop a test that can inspect the core or its own process.
- Run the suite sandboxed anyway (read-only root, own pid namespace, no capabilities), and treat a child that forked or daemonised as red.
- A test of a gate's check must be behavioural (a hostile suite that turns green when the check is gone), not "the patch text did not apply".
- State the threat model in the README: an attacker who gets arbitrary code past the test-source rule can forge the verdict, which is why that rule is pinned infrastructure covered by the base-ref check.

## Seventh lesson (2026-12-07, fourth reviews of service-php and service-ruby, review of service-dotnet): the judged process must not be able to write the tree or the judge

Four modules in one day lost to the same move: a test wrote a file the verdict depends on (the gate script, the wrapper a later lane runs, the class that computes the verdict, the report).

- **Run the tests against a read-only view of the unit**, with caches, coverage and reports in a parent-created location outside the tree. This is the structural fix; build it first.
- **The parent loads its judging code before any child starts** and checks its pinned files' hashes before judging.
- **The allowlist for test code lists classes and methods, never namespace prefixes**: one permitted prefix contained a class that opens any path for writing.
- A rule that claims "the root workflow runs this unit" must run the root's matrix script and find the unit in its output, not just see a job with the right name.

## Eighth lesson (2026-12-07, reviews 3–5 of service-dotnet and service-java): a denylist over TEXT or over PACKAGES loses; decide where names are RESOLVED, and close the world there

What happened, three times in one day: a text allowlist was passed with unicode escapes and a nested namespace (dotnet); a package denylist on main code missed `new PrintStream(variable)` and then `jdk.jshell`, the attach API and `javax.tools` (java); a comment glued two tokens together and hid a declaration from a regex (dotnet). Each fix that added one more pattern was beaten in the next round.

1. The load-bearing rule sits where the toolchain has already RESOLVED the name: a compiler analyzer with a banned-symbol list (dotnet), a bytecode dependency rule (java), the runtime's own record (ruby), and one level lower when it exists — the RUNTIME'S module graph (`--limit-modules`: what is not resolvable cannot be called by any spelling) and disabled attach/agent mechanisms.
2. At every level the rule is an ALLOWLIST enumerated from the shipped code ("main may depend only on these packages and these named types"), never "may not depend on X, Y, Z". Named pinned exceptions (the one class that may exit the process) instead of a looser list.
3. Text rules stay, as defence in depth and for fast feedback, and say so in the README. They are never the only layer for a symbol. A stripper must replace a comment by a SPACE, not by nothing, and every regex that crosses `.`, `::` or `(` allows whitespace there.
4. Each layer is proven ALONE: a real run with the other layers switched off on a copy (asserted off by grep) must still be RED, with the quoted error of that layer. "All rules on → RED" proves nothing about which layer did it.
5. Anything writable during the judged run and consumed later is an attack surface: the classpath being executed, incremental-build state, result files. Mount it read-only or rebuild it from sources before judging; list EXACTLY what stays writable, measured from a run, in the README.
6. What a test may reach in main code is part of the test's power: a main helper that writes files, starts a process, installs an exit hook or evaluates a string gives all of that to every test. Judge main code with the same closed world.
7. The flags that enforce the lower layers live in a pinned build file, and the hermetic check REQUIRES them (one RED case per flag removed). A dependency fetched at check time is another input: the gate runs offline against a warmed cache, and refuses a cold one with the command to warm it.
8. A rule registry counts itself: a marker at the START and at the END of each rule's body; a rule that was filtered, returned early or swallowed an exception is RED. A deleted mutation does not fail — after a merge, diff the mutation LABELS against both parents mechanically.
