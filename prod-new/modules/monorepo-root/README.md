# monorepo-root

The part of a greenfield monorepo that no single service or app owns: the root files two modules
would otherwise collide on. Layout `monorepo` only (in `single` its root files would collide with the
service's own `Makefile`). The manifest cannot express a layout, so `--layout single` still assembles it;
`scripts/monorepo-settings-check.sh` then fails first when there is no `pnpm-workspace.yaml` + `repo.yaml` pair.
Not placed in the assembled repo (`exclude`): this README.

## What it owns (placed at the repository root)

| File | What it is |
|------|------------|
| `package.json` | private; `packageManager: pnpm@10.34.3`, `engines` (node `>=24 <27`, pnpm `>=10.34.3 <13`); scripts only delegate to `make` |
| `pnpm-workspace.yaml` | workspace globs `apps/*` and `packages/*`; the ONE `catalog:` (every version is written here); install policy (below) |
| `.nvmrc` | `26`, inside `engines.node` |
| `tsconfig.base.json` | the strict TypeScript base every TS unit extends; this module is its only owner |
| `Makefile` | `check-fast`, `verify`, `test`, `settings-check`: `settings-check` runs first and is a prerequisite of `check-fast` and `verify` (a red check stops before any unit target is run); the runner then runs the same-named target in every unit of `repo.yaml`, one line per unit, stops at the first failure; no unit logic; `make e2e` (not part of those three) runs the browser tier of the units that have one (no install, no container) |
| `repo.yaml`, `docs/repo-schema.md` | the unit inventory and its schema |
| `scripts/monorepo-settings-check.sh`, `scripts/monorepo_check.py`, `scripts/monorepo-run.sh` | the settings gate, the one `repo.yaml` reader, the Makefile's runner |
| `.gitignore`, `.editorconfig` | `.gitignore` merges by `union-lines` (`root_merge`), so a service that declares the same glob composes |

Workspace settings (keys checked against the option table of pnpm 10.34.3): `catalogMode: strict`,
`engineStrict`, `strictPeerDependencies`, `strictDepBuilds`, `onlyBuiltDependencies: []`,
`blockExoticSubdeps`, `minimumReleaseAge: 10080`, `trustPolicy: no-downgrade`. No `.npmrc` anywhere:
nothing needs it, and the check refuses the file by name. Moving to pnpm 11/12 renames
`onlyBuiltDependencies` to `allowBuilds`; change it and the pin together. The effect of `trustPolicy` and
`blockExoticSubdeps` is set, not demonstrated here.

## What the settings check enforces (`make settings-check`, exit 1, `file:line: rule message`)

The pinned pnpm's `catalogMode: strict` does not refuse a range at install time, so the check is the enforcement.
For the workspace file, file names and `package.json` keys it is a set of ALLOW-lists, not a list of known-bad
constructs; dependency specs are an allow-list too (only the three spec forms below); the remaining value rules
(`packageManager`, `engines`, `minimumReleaseAge`, the exact values of the settings) are exact-match checks:

- `pnpm-workspace.yaml` (rule `root-settings`): the top-level keys are only `packages`, `catalog`, `catalogs`,
  `catalogMode`, `engineStrict`, `strictPeerDependencies`, `strictDepBuilds`, `onlyBuiltDependencies`,
  `blockExoticSubdeps`, `minimumReleaseAge`, `trustPolicy`; any other key (`overrides`, `packageExtensions`,
  `minimumReleaseAgeExclude`, `registry`, an unknown one) is refused at its own line. Each setting has its exact
  value (`minimumReleaseAge` an integer >= 1440). `onlyBuiltDependencies` is a block list of plain package names
  (no `*`, no glob), each with a `# reason: <why>` comment on its own line. `packages` holds only `apps/*` and
  `packages/*`. A duplicate key is refused. `catalog-spec`: every catalog entry is an exact version.
- Files refused by existence anywhere in the repository (only `node_modules/` and `.git/` are not walked; `dist/`,
  `coverage/` and `target/` are): `.npmrc` (except the ROOT one, which rule `scope-pin` holds to registry pins, see "Dependency confusion"), `.pnpmfile.*` / `pnpmfile.*`, `package.yaml`, `package.json5`,
  a nested `pnpm-workspace.yaml` (rule `supply-override`); `package-lock.json`, `npm-shrinkwrap.json`, `yarn.lock`,
  `bun.lock`, `bun.lockb`, `deno.lock`, a nested `pnpm-lock.yaml` (rule `second-lockfile`).
- The root `pnpm-lock.yaml` (rule `lock-integrity`, offline): every `packages:` entry carries `resolution.integrity` as a `sha512-` SRI string; a stripped or sha1/sha256 hash is refused. pnpm checks each downloaded tarball against it (`verify-store-integrity` defaults to true, and the workspace allow-list refuses the key, so it cannot be turned off); `--frozen-lockfile` is how CI installs. See pnpm docs, settings `verify-store-integrity` and `pnpm install --frozen-lockfile`.
- A workspace with at least one `package.json` under `apps/*` or `packages/*` and no root `pnpm-lock.yaml` (rule
  `lockfile-missing`): run `make lock` and commit the result.
- `package.json` keys (rule `pkg-key`), an ALLOW-list per manifest. Root: `name`, `private`, `packageManager`,
  `engines`, `scripts` (what the shipped root has) and the four dependency fields. Workspace package: `name`,
  `version`, `private`, `type`, `description`, `license`, `main`, `module`, `types`, `exports`, `files`,
  `sideEffects`, `scripts`, `engines`, `packageManager`, `bin`, `repository`, `keywords`, `author`,
  `peerDependenciesMeta` (only `{name: {optional: true|false}}`) and the four dependency fields (the
  design-system packages' manifests need the first set; the rest is plain npm metadata with no resolution
  effect). Any other key (`devEngines`, `workspaces`, `dependenciesMeta`, `publishConfig`, `config`, `imports`,
  an unknown one) is refused at its own line; `resolutions`, `overrides`, `pnpm`, `bundledDependencies`,
  `bundleDependencies` are refused with the more specific rule `supply-override`. `devEngines.runtime` is real:
  pnpm 10.34.3 writes `node@runtime:<version>` into the lockfile and downloads it from nodejs.org, outside the
  catalog and `engines.node`. Every value in `dependencies`,
  `devDependencies`, `peerDependencies`, `optionalDependencies` is exactly `catalog:`, `catalog:<name>` (the entry
  must exist: `catalog-missing`) or `workspace:*`, nothing else (`non-catalog-dep`). `catalog:` is valid in
  `peerDependencies` (checked with a scratch install). `packageManager` is `pnpm@X.Y.Z`, optionally with
  `+sha512.<hex>`, and the same string wherever a package states one; a package's `engines` keys are `node` and
  `pnpm` only and equal the root's; the root `engines` equal the shipped values exactly (`pm-engines`). `nvmrc`:
  `.nvmrc` inside `engines.node`.
- `stray-package-json`: a `package.json` anywhere but the root and the workspace packages (`apps/*`, `packages/*`;
  `node_modules/` is not walked) is refused: a service that needs JS tooling becomes a workspace package on purpose.
  `tracked-node-modules`: a file under `node_modules/` that git tracks is refused (`git ls-files`, asked only when the root has a
  `.git`; a tree that is not a git repository cannot tell a committed `node_modules/` from an install, so it gets no finding).
- `ts-typecheck`: a TypeScript unit's `scripts.typecheck` (when present; a missing one is `unit-target`) must be a
  non-empty string that is exactly one of five families: `tsc --noEmit`; `tsc -p <path>` / `tsc --project <path>`;
  `tsc -p <path> --noEmit`; `tsc --noEmit -p <path>` (also `--project` in both); `tsc -b [<path>]` /
  `tsc --build [<path>]` (the build form, optionally followed by ONE project path, and nothing else: `tsc -b --noEmit`
  is valid only in newer compilers and is refused). Runs of spaces and tabs count as one space and the ends are
  trimmed (whitespace is not a finding); a newline is refused. Nothing is chained or piped (`&&`, `||`, `;`, `|`,
  backticks, `$(`: all refused, so `|| true` cannot hide a failure).
  `<path>` is relative and inside the unit: characters `A-Za-z0-9_@.-` and `/`, no empty or `..` segment, no leading
  `-`, not absolute. The compiler word is `tsc`, or `vue-tsc` for a Vue app (the `web-vue` module), with the same five families
  and the same flags (`vue-tsc -p tsconfig.json`); a Vue app is still a TypeScript `app` unit, and React (`web-react`) remains the default frontend of
  a new repository. `""`, `null`, a number, `true`, `exit 0`, `echo skip` are refused. The check does not read the
  unit's `tsconfig.json` (that `strict` and `noEmit` or an `outDir` are set is not checked).
  A flag the grammar does not have goes in `tsconfig.json`, not on the command line: `tsc --incremental --noEmit`
  becomes `"incremental": true` under `compilerOptions`, and `tsc --pretty --noEmit` becomes `"pretty": true`.
  `npx tsc` and `pnpm exec tsc` are refused because `pnpm run` already puts the workspace's compiler on `PATH`.
  `ts-test`: `scripts.test` must be a non-empty string whose exit status is the runner's. Grammar, outside quotes
  (single or double; a backslash escapes the next character): the script is REFUSED when it contains `||`, `;` or a
  newline (the status of a later command can replace the runner's: `a ; b` exits with `b`'s, and so does `a || b` when `a` fails), when its
  last `&&` step is a no-op (`true`, `:`, `exit`, `exit 0`: `vitest run && true` still fails when the tests fail, but the step adds nothing and is refused as noise), or when the whole script is a
  no-op. Refused: `vitest run || exit 0`, `vitest run || :`, `vitest run; true`, `vitest run; exit 0`,
  `vitest run; echo done`, `vitest run || echo failed`, `vitest run && true`. Accepted: `vitest run`,
  `vitest run --coverage`, `tsc -p tsconfig.json && vitest run` (a script of two real steps chains them with `&&`),
  `node -e "a;b"` (the `;` is inside quotes). NOT caught, because the rule refuses failure-swallowing and empty
  scripts, not weak ones: `vitest run --passWithNoTests`, `echo "no tests"`, `node -e ""`, any pipe
  (`vitest run | tee log` exits with the last command's status), any single `&` (`vitest run & true`), a swallow
  hidden in quotes or a subshell (`sh -c "vitest run || true"`, `vitest run && (true)`). Which runner it names is NOT constrained.
- `e2e-image`: a TypeScript unit of kind `app` whose `package.json` has an `e2e` script has a browser tier and MUST have
  `e2e/runner-image`: exactly one line, `<registry>/<path>:<tag>@sha256:<64 lower-case hex>` (one trailing newline allowed,
  nothing else: no second line, no whitespace, no CRLF, no shell metacharacter, a tag AND a digest, the tag is not `latest`;
  one anchored allow-list, the only door the reference passes before it reaches the CI matrix, where it is DATA). A missing,
  unreadable, oversized or malformed file, and a link at ANY part of the path (the file, or its `e2e` directory), is a finding at the file; a `runner-image` in a unit with NO `e2e` script is
  a finding too (a dead declaration); an `e2e` script on a `package` is a finding (only an app has a browser tier).
  `e2e-shards`: the OPTIONAL `e2e/shards` file of a unit with a tier (see "Browser tiers"): one shard name per line,
  `[a-z0-9][a-z0-9-]*` (at most 40 characters), 2 to 8 lines, no blank line, no comment, no duplicate, no CRLF, a link at any part
  of its path refused; a finding at the file with the line number and the reason (`unit web: line 3 of e2e/shards repeats
  'webkit' (first on line 1): a shard runs once`); a `shards` file in a unit with no `e2e` script is a dead declaration.
  `e2e-script`: the `e2e` and `e2e:prepare` scripts (when present, on any TS unit) follow the `ts-test` grammar: no `||`, `;` or
  newline outside quotes, no no-op `&&` tail, not a no-op as a whole, a non-empty string.
- `pkg-name`: every `package.json` (the workspace packages and the root) has a `name` that is a non-empty string of at
  most 214 characters, lower case `a-z 0-9 - . _`, whose first character (and the scope's) is `a-z` or `0-9`
  (so no leading `.`, `_`, `-` or `~`), optionally `@scope/` first (the scope follows the same character rules). `~`
  is refused anywhere (npm refuses it in new names; a workspace-private name has no use for it), and so are the two
  names npm reserves, `node_modules` and `favicon.ico` (core-module names are not checked). The name must also be
  UNIQUE across the root and the workspace packages: a duplicate is one
  finding per offending file, naming the other file (pnpm refuses or mis-resolves two workspace packages of one name
  at install time, far from the cause). A finding is reported at the line of the top-level `"name"` key (a nested key
  of that name written first does not mislead it).
- `repo.yaml` (`repo-yaml`, `unit-path`), `unit-unlisted` (a directory under `apps/`, `packages/`,
  `services/`, or `db/`, that is not in `repo.yaml`), `unit-target` (a unit lacks a mandatory target, or its
  Makefile answers for any target name), `unit-language` (a `swift` app without `Package.swift`, a `dart` app without `pubspec.yaml`, or either with a
  `package.json` at its root: the declared language decides that no pnpm rule applies, so it is checked against the files).

## Mandatory and optional unit targets

| kind | mandatory | optional (a missing one is a `skip` line) |
|------|-----------|-------------------------------------------|
| service | `check-fast`, `verify` | `test` |
| app, package | `check-fast` (the script `typecheck`, `tsc`), `test`; `verify` is derived: `typecheck` then `test` | none |
| database | none | `check-fast`, `verify`, `test` |

A unit's live lane (a real container, minutes) is never a CI target: the leg asks `check-fast` / `verify` only, and `verify` must stay under the two-minute budget. The broker units `kafka` and `pulsar` keep it in their own `make live` (run by hand, in the unit directory, before a release or after a broker config change); `sqlserver` and `oracle` keep it behind `make test`, which also needs an opt-in or a licence acceptance.

One function decides "this unit has target T", used by the check and by `scripts/monorepo-run.sh`: for a service
or database it asks make for its VERDICT and reads the EXIT STATUS, never anything make prints. For each unit and
target: `env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u GNUMAKEFLAGS -u MAKEFILES make -C <unit> -q -- <target>`
with stdout and stderr discarded (the caller's make flags are scrubbed, so a root `make -n`, `-i`, `-k`, `-B` or `-s`
does not change the answer; a call that takes over 20 s is unanswered). GNU make's question mode answers 1 when it
would run something for the target (PRESENT), 0 when it has nothing to do, 2 on an error (no rule for the target, no
Makefile, a syntax error). A 0 is not yet an answer: it means either that make has nothing to run for the target or that
the target is merely up to date (its outputs are fresh), and a verdict about whether a unit HAS a target must not depend on
build state. So an answer of 0 asks a SECOND question, the same command with `-B` added (`make -q -B`, `--always-make`: every
file is considered out of date; same scrubbed environment, output discarded). `-q -B` 1 means make has work for the target
when nothing is up to date, so the rule graph is real: PRESENT, except when a file or directory named like the target
sits beside the Makefile and the rule is not `.PHONY` (the real run would say "up to date" and run nothing: missing, with the hint
`.PHONY: <target>`). `-q -B` 0 means there is nothing to run even with everything out of date: missing. A recipe whose first
line is marked `+` or contains `$(MAKE)` (e.g. `verify:` whose first line is `$(MAKE) check-fast`) is executed by question mode,
and the exit status then varies by version and by build state; when the last question asked answers 2, a THIRD question is asked,
the same command with `-n` in place of `-q` (same scrubbed environment, output discarded): `-n` exit 0 means make has a rule
graph for the target and can plan it, so it is PRESENT; `-n` exit 2 (no rule, a missing prerequisite, a syntax error, no
Makefile, or a `+` / `$(MAKE)` line that fails already under `make -n`) means missing. Missing also covers: `verify: ;`, a name only in `.PHONY`, `verify: other` where
`other` has no recipe, and a target whose name is also a FILE in the unit directory without `.PHONY` ("up to date";
the message adds the hint `.PHONY: <target>`). Any other status, a signal or a timeout (of any question) is missing too, and the
message carries the exit status (`make -q: 2, make -n: 2` for the pair). The `-B` question is asked only when `-q` answered 0, never for
a unit whose targets answer 1 (the three shipped service modules). Prerequisite-only targets (`verify: check-fast lint`, the shape of the service
modules), pattern rules, static pattern rules, included files and double-colon rules are answered by make itself.
One more question per unit asks for a random name no unit can define (`__monorepo_probe_<16 hex>`) and goes through the
same `-q` and `-n` steps, never `-B` (a catch-all whose recipe starts with `$(MAKE)` answers `-q` 2 and `-n` 0 on 3.81, `-q` 1 on 4.3; for every ordinary unit the probe
answers 2 and 2, so each unit costs one extra `make -n` for the probe name, never for a real target): a `-q` answer of 0
or 1, or of 2 followed by `-n` 0, means the unit answers for ANY name (a `%:` rule or `.DEFAULT:`), and the unit is refused (`unit-target`, "answers for
any target name ... targets cannot be verified") by the check and by the runner, whatever its targets are: an explicit
rule cannot be told apart from a catch-all by exit status. Answers are cached per (unit, target) within one run. Every question runs in its own session (process group): when it times out, or when it returns with anything left in
its group (a `+` line that backgrounded a job), the whole group is killed with SIGKILL and reaped, on every path out, including a TERM, HUP or INT sent to the checker or to the runner (the checker's handler kills every live question group, removes its private temp dir and exits 128+n; the runner forwards the signal to its child and exits 128+n). The
random-name probe is asked for each unit (after the list pass and the control question), with a 5 s limit (the other questions get 20 s), so a unit that answers
for any name is refused as a catch-all before any target question is asked of it; a unit on which a question hangs (a forwarding `%: ; +$(MAKE) $@`) is state error, finding "timed out", not a catch-all, and nothing more is
asked of it. Test hooks, not settings: `MONOREPO_QUESTION_TIMEOUT=<seconds>` lowers both limits (a timeout case costs 2 s),
`MONOREPO_QUESTION_LOG=<file>` appends one line per question actually asked. For an
app or package the function reads `package.json` `scripts`: the target `check-fast` is the script `typecheck` (vitest does not type-check, so without it a type error that no test runs ships green), `test` is `test`, and `verify` needs both and runs them in that order, each once (`monorepo_check.py` `TS_STEPS` is the one table the runner, the CI matrix and the settings check read; the packages keep the script names `typecheck` / `test`: three of them (`format`, `api-client`, `ui`) pin those names in their own suites, and the settings check requires both scripts in every TypeScript unit; a unit's own `check-fast` or `verify` script, if it has one, is NOT run by the root. The settings check asks that a `typecheck` script exists (`unit-target`) and that it is a real compiler call and `test` is not vacuous: rules `ts-typecheck` and `ts-test`, grammar in the rule list above). A TS unit without a `typecheck` script is a `unit-target` finding. A unit that lacks a mandatory target makes the runner
FAIL before any unit target is run, and `make check-fast` / `make verify` stop at the settings check first. The inspection asks `make` about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every question after the first carries `-o <each makefile make read>` (--assume-old: no makefile is remade by it, so a makefile being remade can never be the thing that answers). 1) The list pass, always first: `make -C <unit> -q -f <unit makefile> -f <list makefile> <random name>`; the module-owned list makefile, written into a private temp dir, records `$(MAKEFILE_LIST)` in a file by a parse-time `$(shell printf ...)` and declares `.PHONY: <random control name>` with no rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit unanswerable: error, fail closed (a name that does exist is accepted, for example `../common.mk`, which is also what `-o` names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time `$(shell ...)` runs there too). 2) The control question: `make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed makefile> <control name>`; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle. 3) `make -C <unit> -q -o ... <target>`; only if that answers 0 does it ask `make -C <unit> -q -B -o ... <target>` (the same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are fresh); only if the last question asked answered 2 does it ask `make -C <unit> -n -o ... <target>`. The random-name probe for a catch-all (a `%:` rule or `.DEFAULT:`) is asked as question 3 too, with `-o`. Verdict: -q 1 = present; -q 0 and -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the Makefile and the rule is not `.PHONY` (the real run says up to date: idle, with a `.PHONY` hint); -q -B 0 = idle (nothing to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under `-q` make executes the recipe lines marked `+` or containing `$(MAKE)` of the target and of its prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first out-of-date prerequisite whose recipe starts with a plain line; a file target that a `+` line just created may be deleted again). The `-B` question executes the same classes of lines, passed on to sub-makes in question mode as well, but MORE of them, since nothing counts as up to date. Under `-n` make walks the WHOLE recipe, so every `+` / `$(MAKE)` line of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its `+` lines and not its plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk with gen.mk such an included makefile; the same unit with verify: build or a $(MAKE) build line is present; an included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one), except: a recipe made only of `+` / `$(MAKE)` lines that run nothing (`verify:` with `+true`, `+@echo ok`, or `$(MAKE) check-fast` with `check-fast: ;`): 3.81 answers 1 to `-q` (present), 4.3 answers 0 to `-q` and to `-q -B` (idle, fail-closed: such a recipe verifies nothing); `verify: +false` differs too (3.81: `-q` 2 and `-n` 2 = missing; 4.3: `-q` 1 = present) and on both the root `make verify` ends non-zero; an included makefile that is missing and whose rule does not create it (`-include gen.mk` with `gen.mk: ; @true`) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: `-o NAME` restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (`Makefile:: Makefile.in`, `gen.mk:: gen.in`), where 3.81 and 4.3 end; the control with `-o` then times out (5 s), a second control with no `-o` decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was.
The runner runs each unit with stdin from `/dev/null`, reads the whole unit list before running any, refuses a
unit path that is a symlink or resolves outside the repository, announces how many units it will run and
asserts it ran that many.

## Limits

The inspection asks `make` about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every question after the first carries `-o <each makefile make read>` (--assume-old: no makefile is remade by it, so a makefile being remade can never be the thing that answers). 1) The list pass, always first: `make -C <unit> -q -f <unit makefile> -f <list makefile> <random name>`; the module-owned list makefile, written into a private temp dir, records `$(MAKEFILE_LIST)` in a file by a parse-time `$(shell printf ...)` and declares `.PHONY: <random control name>` with no rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit unanswerable: error, fail closed (a name that does exist is accepted, for example `../common.mk`, which is also what `-o` names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time `$(shell ...)` runs there too). 2) The control question: `make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed makefile> <control name>`; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle. 3) `make -C <unit> -q -o ... <target>`; only if that answers 0 does it ask `make -C <unit> -q -B -o ... <target>` (the same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are fresh); only if the last question asked answered 2 does it ask `make -C <unit> -n -o ... <target>`. The random-name probe for a catch-all (a `%:` rule or `.DEFAULT:`) is asked as question 3 too, with `-o`. Verdict: -q 1 = present; -q 0 and -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the Makefile and the rule is not `.PHONY` (the real run says up to date: idle, with a `.PHONY` hint); -q -B 0 = idle (nothing to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under `-q` make executes the recipe lines marked `+` or containing `$(MAKE)` of the target and of its prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first out-of-date prerequisite whose recipe starts with a plain line; a file target that a `+` line just created may be deleted again). The `-B` question executes the same classes of lines, passed on to sub-makes in question mode as well, but MORE of them, since nothing counts as up to date. Under `-n` make walks the WHOLE recipe, so every `+` / `$(MAKE)` line of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its `+` lines and not its plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk with gen.mk such an included makefile; the same unit with verify: build or a $(MAKE) build line is present; an included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one), except: a recipe made only of `+` / `$(MAKE)` lines that run nothing (`verify:` with `+true`, `+@echo ok`, or `$(MAKE) check-fast` with `check-fast: ;`): 3.81 answers 1 to `-q` (present), 4.3 answers 0 to `-q` and to `-q -B` (idle, fail-closed: such a recipe verifies nothing); `verify: +false` differs too (3.81: `-q` 2 and `-n` 2 = missing; 4.3: `-q` 1 = present) and on both the root `make verify` ends non-zero; an included makefile that is missing and whose rule does not create it (`-include gen.mk` with `gen.mk: ; @true`) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: `-o NAME` restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (`Makefile:: Makefile.in`, `gen.mk:: gen.in`), where 3.81 and 4.3 end; the control with `-o` then times out (5 s), a second control with no `-o` decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was. The root does not sandbox make: the units are the repository's own code and are trusted to the
degree `make check-fast` trusts them. No unit TARGET RECIPE is run for `check-fast`, `verify` or `test` when a mandatory
target is missing.

Scope boundary: the root can tell that make WOULD run something for a target; it cannot tell what a recipe does. A unit
whose `verify` recipe is `@:` or `@true`, or whose Makefile defines the rule only under a condition on `MAKEFLAGS` /
`MAKECMDGOALS`, has an owner who wrote a no-op on purpose; that is a review matter, not something this check claims to
catch. One boundary of the same class: the inspection sees a unit as plain `make <target>` would, without the caller's
command-line variables (the scrub removes `MAKEFLAGS`, so `make verify MODE=fast` at the root reaches the inspection as an
environment variable at most, which a `MODE := strict` assignment in the unit overrides, while the real run gets it as a
command-line override); a conditional on such a variable that selects an empty recipe is not seen.

Install scripts: `strictDepBuilds` and `onlyBuiltDependencies: []` govern DEPENDENCIES only. A workspace package's own
`preinstall` / `postinstall` / `prepare` scripts are the repository's own code and DO run on a plain `pnpm install`.
This module's root Makefile and root `package.json` have no install target (they only delegate to `monorepo-run.sh`);
a human or CI that installs should pass `--ignore-scripts` (`pnpm install --frozen-lockfile --ignore-scripts`), as the
live selftest does for its network installs and the root CI workflow's `ts` leg does.
Measured on GNU make 3.81 (macOS), 4.3 (Debian bookworm) and 4.4.1 (Ubuntu 26.04, the CI image): the judgments above, except one known divergence of 4.3: a recipe whose `+` / `$(MAKE)` first lines SUCCEED with nothing to do (`verify:` with `+true`, or `$(MAKE) check-fast` where `check-fast: ;`) answers `-q` 0 there, so it is judged idle = missing (RED, fail closed), where 3.81 judges it present. Not proven: other GNU make versions. Limits of the list pass, the control and `-o`: an included makefile that is a PREREQUISITE of the target counts as old, so `verify: gen.mk` (with `gen.mk` an included makefile that has a rule) is idle. A makefile included only when `MAKECMDGOALS` contains the target is not listed (the list pass uses a random goal): UNUSUAL, not handled; for such a unit the look may remake that makefile, so "no makefile is remade" holds for the makefiles the list pass names, not for those. A target that lives only in a generated makefile is seen after the list pass has generated it (the pass is run first and generates it); a unit whose generation needs a step outside make should run that step first. A makefile rule whose recipe leaves its prerequisite NEWER than the makefile (`Makefile:: Makefile.in` with `@true`, `Makefile.in` newer) ends for plain `make` (the user's own `make verify` runs), but `make -o Makefile` loops on 3.81, 4.3 and 4.4.1 (4.4.1 also when the prerequisite is older): the control with `-o` times out (5 s), a second control with no `-o` settles, and the unit is judged on its target (present for a real `verify`; the unit costs the 5 s of the first control); on 3.81 the second control does not settle either, so the unit stays error with the finding "timed out" there. A makefile rule that really never converges for plain `make` (its recipe changes the makefile every time and leaves the prerequisite newer) is state error with the finding "timed out" on every version (RED, whatever `verify` is, a real one too), and nothing more is asked for it in that run. Measured: on 4.3 and 4.4.1 both controls time out (the one with `-o`, then the one without), 15 s in all with the list pass; on 3.81 the control with `-o` times out (5.0 s) and the control without `-o` answers 1 in 0.1 s, so the first timeout stands: 5.2 s in all with the list pass. An included makefile that is MISSING and whose rule does not create it (`-include gen.mk` with `gen.mk: ; @true`, or a FORCE'd `-include version.mk` whose recipe writes nothing) is the one stated difference between the versions: GNU make 3.81 answers `-q` 1 to every target for it (it wants to remake the makefile), which would judge the target present with nothing to run, so the control catches it first and the unit is error ("the unit's makefiles do not settle"), RED, even for a real `verify`; 4.3 judges the target alone (idle without a recipe, present with one). CI runs 4.4.1.

## The root CI workflow (`.github/workflows/monorepo-ci.yml`)

In a monorepo the workflows a service unit ships under `services/<id>/.github/` are not read by GitHub, and this root workflow
runs a SUBSET of what a unit's own workflows run: on a pull request a Go unit gets `make verify` (which includes `check-fast`
and `e2e`), `make probe-selftests`, `govulncheck ./...`, `make vuln-scan` (grype over the SBOM and base image, judged against `.vuln-allowlist.tsv`) and `gosec -exclude-generated ./...`, each from the unit's directory
at the version the Go template pins; a Python unit gets `make verify`; a Rust unit gets the gates of its own `rust-unit.yml` INSTEAD of the host `make verify` (`make image`, `make fetch`, `make gates`: the pinned gate image, fmt, clippy, build, tests judged by their summary lines, and the cargo-deny audit; `gates` is a superset of `verify`, which is `check-fast` alone, so the tests run once); a TS package gets its package targets. What a
unit's workflows run and this one does not is listed BY NAME under "Pinned exceptions" below, and that list is pinned item by
item by the suite (it compares every workflow file of each unit template, `ci.yaml`, `pr.yaml` and `nightly.yaml` for Go).
Jobs:
`discover` (reads `repo.yaml` through `scripts/monorepo-ci-matrix.py` and emits the matrix; FAILS on an unreadable or invalid
inventory, an unknown language, a duplicate id or path, a unit directory that is missing or a symlink, on zero units, and
on a unit the checker cannot decide for: a Makefile that answers for any target name, one make cannot read or that times
out, or a service without a mandatory target), `root` (`make settings-check`: the workspace and catalog rules of this
README; needs python3 with PyYAML and make, no pnpm, no network), `units` (one leg per unit: the language's toolchain,
then the unit's own targets, then the language's extra gates; a language with no branch FAILS the leg), `e2e` (only when a
unit has a browser tier: see "Browser tiers") and `required`
(`if: always()`; the one required check).

What protects against a skipped unit. `required` needs EVERY other job and tests that each `needs.<job>.result` is
`success`: a failed, cancelled or skipped `discover`, `root` or `units` is red, and `units` is `success` only when every leg
of the matrix succeeded. There is no separate "legs equal units" count: it would compare the discovery output with itself
(the matrix is the only list of units there is), so it could not fail. The one count that exists is the e2e one, and it does
not compare discovery with itself: see "Browser tiers, shards". The matrix is exactly the discovery output (the
selftest refuses a hard-coded one), discovery refuses zero units, and the strategy is `fail-fast: false` so one red unit does not
cancel the other legs' evidence; `required` still fails in that case, because `needs.units.result` is `failure` as soon as one leg failed.

Targets per kind, asked of the checker (`monorepo_check.py`'s `make_target_state` / `unit_has`, the function the root `make`
runner asks; the script does not re-implement it). A service must have its mandatory targets, `check-fast` and `verify`, and runs `verify` (which includes `check-fast`, see below)
(`test` is part of `verify`, and the Go template's own CI never runs it separately); an app or package must have `typecheck` and `test` and runs both, the type check first (its `targets` entries are those script names, `typecheck test`; its `verify` is those two, so it is not emitted: no double run); a database runs whichever of the three its Makefile defines,
possibly none. "Has no such optional target" is a visible skip (a `notice:` line in the discover log); a mandatory
target that is missing, or any unit the checker cannot decide for, fails discovery naming the unit.

Per language, derived from the unit's own single-repo workflows and CHECKED by the selftest (`PARITY`). The suite reads EVERY
workflow file of the unit template (Go: `ci.yaml`, `pr.yaml`, `nightly.yaml`; Python: `python-unit.yml`; Rust: whatever exists)
step by step and CLASSIFIES each command line of each `run:` step: plumbing (a pinned list: `echo`, `exit`, `mkdir`, shell
keywords and tests, checkout, upload/download-artifact, cache), or an ITEM it understands exactly (`make <targets>` with every
target taken and the variables it sets, a `go install <module>@<version>`, a tool installed in the same job and run, `bash
scripts/<x>.sh`, `go test` / `go build`, the uv `venv` and `pip install` lines, a non-plumbing action). A command line it cannot
classify (`make -f` / `-C` / `-n`, `$MAKE x`, `make ${{ ... }}`, `go run`, `npx`, a tool not installed in that job, a job-level
`uses:`) is RED ("unknown step shape: teach the reader or list it"). Each item must then be RUN by the root leg or be a pinned
exception. "The root leg runs it" is BEHAVIOURAL: the suite executes the leg's own scripts for that language against fake
`make` / tools that log every call, and an item counts only when the log shows that call from the unit's directory (an `echo`, a
`make -n`, a heredoc or an `if false` is not a run). A `make` target counts when it was called, or is a prerequisite
(transitively) of a called target in the template's own Makefile (`verify` runs `check-fast`, `e2e`, `fuzz`, `chaos`...), but an
item that carries variables (`make fuzz FUZZTIME=...`) is only the call with those variables. An exception whose item the unit
workflows no longer have, or that the leg now runs, is stale and RED; an item that is neither run nor listed is RED; a tool
version that differs from the unit workflow's is RED. Toolchain SETUP is part of it: Go `actions/setup-go` (same action,
`go-version-file` at the unit's `go.mod`, cache keyed by the unit's `go.sum`, pinned by commit SHA where the template uses the
`v5` tag), Python's `venv` and hash-pinned `pip install -r ci/uv-requirements.txt`; Rust has no unit workflow, so its leg is
pinned against `rust-toolchain.toml` (no version literal in the leg, `--profile` as the file declares); TS has none either, so
it is pinned against the root `package.json` (`packageManager` for pnpm, `.nvmrc` through `setup-node`: the MAJOR it names (`26`), which `monorepo_check` keeps inside `engines.node`; the floating `engines.node` range is not used for the toolchain).

| Language | What a pull request gets in the root leg | Source |
|----------|-------------------------------------------|--------|
| Go | `make verify` (includes `check-fast`, `e2e`, `lint`, `race`, `coverage`, `chaos`, `fuzz`, `acceptance-audit`: the audit measures the unit's changed lines only when the unit has `acceptance/*.yaml` specs, and with none, as scaffolded, prints `0 specs -- nothing to audit yet` and audits nothing) once, `make probe-selftests`, `govulncheck ./...`, `gosec -exclude-generated ./...`, golangci-lint | `ci.yaml`, `pr.yaml` |
| Python | `make verify` (includes `check-fast`, `lock-check`, `test-lanes-cover`, `audit`), after the hash-pinned uv install | `python-unit.yml` |
| Rust | `make image`, `make fetch`, `make gates` IN PLACE OF `make verify` (the unit's gates run in the gate image built from its `image.lock` through `gates/in-rust.sh`, so the runner's Docker engine is the toolchain and no host cargo is installed; the mandatory `check-fast` and `verify` must still exist) | `rust-unit.yml` (compared item by item with the root leg; with the unit at `services/<id>/` it is not read by GitHub) |
| .NET (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-dotnet.sh` in the SDK image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `dotnet-unit.yml` (placed at the root, not compared) |
| Node (service) | `make check-fast` then `make verify` (verify includes check-fast, so discovery emits only `verify`); the Makefile runs pnpm inside a pinned container, so the leg's toolchain is the runner's Docker engine | none exists |
| Swift (app) | `make check-fast` then `make test` (the two mandatory targets of an app, from its Makefile; no `package.json`, not a pnpm unit); the unit's gates run through `gates/in-swift.sh` in the Swift image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `mobile-swift.yml` (placed at the root, not compared) |
| Dart (app) | `make check-fast` then `make test` (the two mandatory targets of an app, from its Makefile; no `package.json`, not a pnpm unit); the unit's gates run through its Makefile in a Flutter image built from a Dockerfile and pinned by `image.lock`, so the leg's toolchain is the runner's Docker engine | `mobile-flutter.yml` (placed at the root, not compared) |
| PHP (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-php.sh` in the PHP image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `php-unit.yml` (placed at the root, not compared) |
| Ruby (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-ruby.sh` in the Ruby image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `ruby-unit.yml` (placed at the root, not compared) |
| Java (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-jdk.sh` in the JDK image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `java-unit.yml` (placed at the root, not compared) |
| Kotlin (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-jdk.sh` in the JDK image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `kotlin-unit.yml` (placed at the root, not compared) |
| Elixir (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-elixir.sh` in the Elixir image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `elixir-unit.yml` (placed at the root, not compared) |
| Scala (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-jdk.sh` in the JDK image pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `scala-unit.yml` (placed at the root, not compared) |
| C++ (service) | `make verify` (includes `check-fast`); the unit's gates run through `gates/in-toolchain.sh` in the Clang and GCC images pinned by its `image.lock`, so the leg's toolchain is the runner's Docker engine | `cpp-unit.yml` (placed at the root, not compared) |
| Redis, Memcached, MongoDB, MySQL (MariaDB), SQLite, ClickHouse, OpenSearch, Cassandra, SQL Server, Kafka, SQS, Ansible, Kubernetes (cache, database, broker, infra units) | `make verify` (includes `check-fast`); the units run in pinned containers (Docker is the leg's toolchain) | none exists |
| NATS, RabbitMQ, Terraform (broker, infra units) | `make check-fast` then `make verify` (their `verify` does not include `check-fast`; Terraform's Makefile is not in the tree yet, so it is treated the same until it lands); pinned containers | none exists |
| TS | the package's `pnpm run` targets, after node (the major in `.nvmrc`) and pnpm (`packageManager`) | none exists |

Discovery emits only `verify` for a service whose template `verify` has `check-fast` as a prerequisite (every service language in `VERIFY_RUNS_CHECK_FAST` of `scripts/monorepo-ci-matrix.py`;
the suite reads each language's Makefile), so `check-fast` is not run twice; a missing `check-fast` is still a discovery failure.

### Pinned exceptions
The root leg does NOT run these, on purpose (the list lives in the selftest; each line is one item of the Go template's workflows):
- `install gitleaks`, `run gitleaks`: a repo-wide secret scan, not a per-unit gate, and the root workflow has no secret-scan job: nothing scans a monorepo pull request for secrets here.
- `install syft`, `run syft`: the SBOM of a built image; the root leg builds none.
- `uses docker/build-push-action`: the image build; the root leg builds no image.
- `script scripts/vuln-scan.sh` (ci.yaml `image-scan`, and the `scan` job of `build-attest.yaml`): grype over the BUILT image's OCI tarball, bound to the attested digest; the root leg builds no image, so there is no tarball to scan (its `make vuln-scan` covers the source SBOM and the base image).
- `uses docker/setup-buildx-action`, and `uses actions/attest` in `build-attest.yaml` (the reusable workflow `ci.yaml`'s `docker-build` job calls): the image's buildkit setup and its digest-bound provenance attestation; the root leg builds no image, so it has no digest to attest.
- `uses docker/login-action`, `uses docker/setup-buildx-action`, `uses docker/build-push-action`, `uses actions/attest` and `script scripts/vuln-scan.sh` in `release-build.yaml` (the push-and-attest workflow only `release.yaml` calls), `uses docker/login-action` (`release.yaml` `verify`), `script scripts/verify-image.sh` (`release.yaml` `verify`), `script scripts/vuln-scan.sh` (`release.yaml` `scan`) and `git merge-base --is-ancestor` (`release.yaml` `gate`): the registry login, the tag-reachability gate, and the post-push verification and scan of the image `release.yaml` pushes to GHCR on a version tag; the root leg pushes no image and has no registry digest to verify.
- `make kill-durability`: SIGKILLs a real container (`scripts/kill-durability.sh`), so it needs a docker daemon and the unit's image, which the root leg does not build.
- `make test-advisory`: advisory in the template (`continue-on-error: true`); this workflow forbids `continue-on-error`, so a blocking run would change its meaning.
- `script scripts/coverage.sh`, `script scripts/changed-line-coverage.sh`: advisory in the template (`continue-on-error: true`), so the root leg does not call them as separate steps. `changed-line-coverage.sh` itself works from a unit directory (it diffs with `git diff --relative`, so paths are relative to the directory holding `go.mod`, as the coverage profile's are; the suite of the template checks a module at `services/a` against the same module at the repository top). It is reached through `make acceptance-audit` inside `make verify`, and that audits something only when the unit has `acceptance/*.yaml` specs; with none (as scaffolded) it prints `0 specs -- nothing to audit yet` and exits 0. So a scaffolded unit has NO blocking changed-line check here, and a unit with specs has one per unit.
- `install actionlint`, `script scripts/verify-standard.sh`: the four-group production-standard probe with actionlint, merged across artifacts; it reads a repository-shaped unit tree (its own `.github/workflows`, which a monorepo unit does not have in a place GitHub reads) and has not been shown to run from a unit directory: NOT run, not proven.
- `go build` (`pr.yaml` `build-binary`), `uses actions/attest`, `script scripts/verify-attestation.sh` (`pr.yaml` `verify-attest`): build provenance of `./cmd/<SERVICE>`; needs `id-token: write` and `attestations: write`, which this workflow (`contents: read`) refuses; the verify step checks that attestation against the unit repo's own `pr.yaml` signer workflow, so with nothing attested it has nothing to verify.
- Schedule-only items of `nightly.yaml`: `make fuzz [FUZZTIME]`, `make chaos [CHAOS_COUNT]`, `go test`, `install gremlins`, `run gremlins`, `make load`, `make soak [SOAK_MINUTES]`, `make sim [SIM_SEED]`. This workflow has no `schedule` trigger and no nightly leg: NOTHING RUNS THESE NIGHTLY IN A MONOREPO (the default-length `fuzz` and `chaos` still run inside `make verify`).
- Python: the `nightly` job of `python-unit.yml` is `make audit`; the audit runs inside `make verify` on every pull request and push, but nothing re-runs it on a clock in a monorepo.
- Rust: `rust-unit.yml` is compared item by item like the Go workflows; its dependency-cache restore and save steps are plumbing (the root leg refetches with `make fetch` every run, which costs time, not a verdict). No other Rust item is excepted.

Python gates run once. `python-unit.yml` is placed at the root by the assembler and has its own triggers (pull request and push
with `paths:` filters relative to the repository root, and a nightly schedule) and a `workflow_call` entry. This root workflow
does not call it and nothing else does. At a monorepo root those triggers can fire (a change to the root `Makefile` or to the file
itself matches), but its guard step finds no Python unit there (no `ci/uv-requirements.txt`) and skips every later step. So a Python
unit's `check-fast` and `verify` run once, from the matrix leg; the nightly audit runs nowhere in a monorepo.

Dependency audit. The root workflow's `audit` job runs `pnpm audit --prod --audit-level=high --json` ONCE for the whole workspace (one lockfile covers every
TypeScript unit), on push and on pull request, and a high or critical advisory fails it; `required` needs it. The JSON must carry `metadata.vulnerabilities`: an unreachable
registry or an error response has no verdict and fails the job with a message, it never reads as clean. NOT audited: development dependencies (`--prod`), advisories below `high`,
and the `swift` and `dart` units (a Swift package or a pub package is outside pnpm, and no advisory scan for either is wired in this workflow; the mobile-swift
module has zero third-party packages, which is its protection). A repository with no `pnpm-lock.yaml` skips the step. It reads the lockfile and installs nothing.

The `ts` leg installs with `pnpm install --frozen-lockfile --ignore-scripts`. Which setting governs: `strictDepBuilds` and
`onlyBuiltDependencies: []` in `pnpm-workspace.yaml` govern the DEPENDENCIES' install scripts only; a workspace package's own
`preinstall` / `postinstall` / `prepare` are not covered by them (see "Install scripts"), so the command-line flag is what keeps
them from running in CI.

Security: every action pinned by commit SHA, `permissions: contents: read`, no `pull_request_target`, no secret, no
`continue-on-error` anywhere, `persist-credentials: false` on every checkout (the `units` checkout also sets `fetch-depth: 0`: the units job fetches full history, and its run step resolves a base commit from the pull request base or the push's previous head), `concurrency` per ref, the unit path validated
again in the leg before use, no `${{ }}` in a `run:`.

Design, in five lines. (A) The root workflow runs `make` per unit itself, with one toolchain step per language; (B) calling each unit's
reusable workflow was refused: only `python-unit.yml` is reusable and at the root (Go's and Rust's sit inside the unit and are not `workflow_call`),
and a `uses:` must be static, so a matrix cannot choose it. A is the only design that runs ALL languages today without editing the pinned Go template,
with one matrix and one aggregate. The cost: the Python toolchain step (hash-pinned uv) repeats `python-unit.yml`'s, and
`python-unit.yml` stays for the single layout. The Go leg installs the golangci-lint and govulncheck the Go template pins and passes `CHANGED_LINE_COVERAGE_BASE`.

No path filter in this version, on purpose (the selftest refuses `paths` / `paths-ignore`): a filter is how a unit gets silently skipped; a later change can add a tested one.
A monorepo with no unit yet has a red root workflow (discovery refuses zero units): add the first unit, or do not enable the check until then.
Needs PyYAML on the runner's `python3` (the module already requires it). Tested by `scripts/tests/monorepo-root-ci-selftest.sh`; it has not run on GitHub.

## Browser tiers

A TypeScript unit of kind `app` HAS a browser tier iff its `package.json` has a script named `e2e`. The contract, which the web
app of a repository implements and this root only runs (a mobile app, `mobile-react-native`, is a TypeScript `app` with NO `e2e` script: its device lane is opt in and has no
runner image, so the root discovers it as `typecheck` and `test` only):

- `e2e/runner-image` in the unit directory: exactly one line, a container image reference pinned by digest
  (`<registry>/<path>:<tag>@sha256:<64 hex>`; a registry port, when present, is 1-65535 with no leading zero). The CI job runs IN that image. Rules `e2e-image` and `e2e-script` above.
- optionally a script `e2e:prepare`; when present it runs first (`pnpm --dir <unit> run e2e:prepare`) and builds what the tier needs
  from other workspace packages.
- optionally `e2e/shards`, a tier that has outgrown one run: one shard name per line (`[a-z0-9][a-z0-9-]*`, 2 to 8 lines, no blank
  line, no comment, no duplicate; rule `e2e-shards`). See "Browser tiers, shards" below.
- the tier is `pnpm --dir <unit> run e2e`, as a NON-root user, on a workspace installed with `pnpm install --frozen-lockfile --ignore-scripts` at the root (the CI job runs that
  install; `make e2e` does not, and expects an existing install).
  The root sets no variable of its own (in particular none that stops a runner from downloading browsers: the image already has
  them); the unit's scripts and config say what else they need.

What CI does. `discover` writes three more outputs next to `matrix` (whose bytes do not change): `e2e`, `{"include":[{id,path,image,
prepare,shard,label}]}` for the units that have a tier (one entry per unit, or per (unit, shard) for a unit with `e2e/shards`),
`has_e2e`, `true` or `false`, and `e2e_legs`, the number of entries. The job `e2e` runs only when `has_e2e` is `true` (an
empty matrix is an error on the platform, so with no tier the job is skipped, not run empty), one leg per entry named
`e2e <label>` (`<id>`, or `<id>/<shard>`),
`fail-fast: false`, 15 minutes, in `container: image: ${{ matrix.image }}` with options `--user 1001 --ipc=host` (non-root uid,
host IPC for the browser). It checks out without credentials, validates the unit path, installs pnpm at the root `packageManager`
version with the image's npm under a prefix in `$RUNNER_TEMP` (writable by uid 1001; that prefix's `bin` goes on `GITHUB_PATH`; node
is read from the image, not set up), installs the workspace frozen and without lifecycle scripts, then runs prepare when the matrix
says so and the tier. Every matrix value reaches a script through `env:`, never interpolated in `run:`. `required` needs `e2e` and
accepts `success`, or `skipped` ONLY when `HAS_E2E` is exactly `false`; a failure, a cancellation, a skip while it is `true` and an
empty or unknown `HAS_E2E` are red. The selftest pins the job's shape and allows exactly these relaxations of its general rules:
one job-level `if` (on `e2e`, that expression); a step-level `if` exists only in `units` (the language selector), in no other job; job `e2e` has an exact allow-list of job keys, of `strategy` keys and of step keys (`name`, `uses`, `with`, `run`, `env`), and no job has `services`, `defaults` or a `runs-on` other than the one runner label; the `HAS_E2E` env of `required`, and a `container:` block only with image
`${{ matrix.image }}` and exactly those options.

`make e2e` runs, through `monorepo-run.sh`, the tier of every unit that has one (prepare, then `e2e`; the first failing script stops the
run and fails it; a unit with `e2e/shards` runs prepare once and then every shard, see below). It is NOT part of `check-fast`, `verify` or `test`, and it starts no container and installs nothing (it expects the workspace already installed with `pnpm install`): it needs the unit's tooling and
browsers where it runs, and when they are absent the unit's own tooling fails (the root adds nothing, and does not read
`e2e/runner-image`: `settings-check` does). With no unit that has a tier it prints a notice and exits 0. A service or database is never
asked for an `e2e` make target here.

### Browser tiers, shards

A tier can outgrow one run (a unit may refuse to start once its derived time limit passes a ceiling). The unit then says so, in the
unit, and discovery reads it with no guess about the app's source: `e2e/shards`, one shard name per line, 2 to 8 lines, grammar
`[a-z0-9][a-z0-9-]*` (at most 40 characters), nothing else (no blank line, no comment, no duplicate; one trailing newline at most).
No file: one run, exactly as before. With the file the tier runs once per shard and the shard name reaches the unit's `e2e` script as
`--project=<name>`; what a name MEANS is the unit's (for the supported runner, a browser project).

What the UNIT must guarantee: the shards PARTITION the tier, every test in exactly one shard. This is a DUTY, not something CI checks: a
browser project (or any group of tests) that is not named in `e2e/shards` silently stops running in CI. The unit MUST have a check of its
own that its shards cover every test exactly once; CI cannot see the unit's test set. What CI proves: every declared shard RAN and PASSED.

Arguments. The run step is `pnpm --dir "$UNIT_PATH" run e2e "--project=$SHARD"` (no `--`): measured with pnpm 10.34.3 in a scratch workspace,
the words after the script name are appended to the script's LAST command (`echo first && printf ...` ran `printf ... --project=x`),
and pnpm itself does not read them; `run e2e -- --project=x` hands the script a literal `--` first, which most CLIs read as "end of
options". A script `tsc -p e2e/tsconfig.json && playwright test` therefore gets the argument on `playwright test`, as wanted; a script that
ends in a command which does not take `--project` is the unit's to fix. `e2e:prepare` runs once per leg before the shard (each leg is its own
machine), and a leg with an empty shard runs `pnpm --dir "$UNIT_PATH" run e2e` as always.

The guard. `needs.e2e.result` is the platform's aggregate over the legs it CREATED: `failure` when any failed, `cancelled` when cancelled,
`skipped` when none ran. It cannot see a leg that was never created (a discovery or matrix defect), and a job-level `if` cannot
use the matrix, so a single leg cannot be skipped. So `required` has a second step that asks the platform for this run's jobs
(`gh api repos/<repo>/actions/runs/<id>/attempts/<n>/jobs`, which needs `actions: read` on that ONE job, never write) and compares SETS: the
expected names are exactly `e2e <label>` for every entry of the matrix discovery emitted (read from the `e2e` output as data), the actual
names are the jobs of this run attempt whose conclusion is `success`. It fails unless every expected name is there, and prints which legs
are missing and which are not successful; a job that merely starts with `e2e ` and is not expected cannot stand in for a missing leg.
`e2e_legs` is a cross-check (it must equal the number of expected names). It also fails on a non-numeric
`e2e_legs`, on `has_e2e` false with legs emitted, and on `has_e2e` true with none. What it does not see: that the unit's shards
partition its tests; a leg whose job succeeded while the unit's script ran nothing (the unit's grammar rules refuse the known ways); more
than 256 legs (the platform refuses the matrix); an API that lists fewer jobs than ran (the step then fails closed). Re-runs are UNVERIFIED: the guard reads only the jobs listed for the
current attempt, so if "Re-run failed jobs" leaves the legs that already succeeded out of that list the guard reports them missing; then use
"Re-run all jobs". This was not tried on a real runner.

`make e2e`: a unit with shards runs prepare once, then `pnpm --dir <unit> run e2e --project=<shard>` for EVERY shard in file order
(a failed shard does not stop the others, as in CI), and the unit fails when any failed, so a unit that refuses to start unsharded
is usable. Units run in repo.yaml order; the first failed unit stops the run.

The job's `pnpm install --frozen-lockfile` needs a committed root lockfile, and the existing rule `lockfile-missing` demands
one for any workspace with JS packages: a unit with a tier in a repository that never ran `make lock` is red at `settings-check`
before the job could fail. The suite does not and cannot check the hosting platform's runner uid, nor what the platform mounts into a
job container (the workspace, `$HOME`, `$RUNNER_TEMP`); `--user 1001` is a statement about the platform that only a run there proves.

The job's shape is pinned by that suite: the timeout, the exact step list (names, order, the `env` values of each step, `uses` only on the
checkout, no `GITHUB_ENV` write, one `GITHUB_PATH` append), so a change to the job is made in the workflow AND in the suite: in the `E2E_STEPS` table (step names, order and per-step `env`), the pinned
timeout and the per-step env mapping in `static()`, and the checkout rule (in each of `discover`, `root`, `units` and `e2e`, step 0 is the SHA-pinned checkout, its `with` is exact, apart from `fetch-depth: 0` in `units`, and no other step may use a checkout; a new job is not covered until it is added to that list). The suite checks the shape of a pinned action reference (40 hex plus a version comment), not that the SHA is the commit of that version. The
mutants quote workflow text as their anchors, so a reworded step needs its mutants' anchors updated ("the edit changed nothing" is the failure you will see). The CI suite
reads the workflow with a plain YAML load, so a duplicate key is read last-wins there; what the hosting platform does with a duplicate key was not measured.

NOT validated: the `e2e` job has NEVER run on the hosting platform. It is checked by the static suite
(`scripts/tests/monorepo-root-ci-selftest.sh`, with mutants), by the steps' scripts run against fakes, and by actionlint where
installed, and nothing else; the behaviour of the container options, of uid 1001 on the runner and of the image there is unmeasured.

## Adding a unit

Create its directory (`services/<name>`, `apps/<name>`, `packages/<name>`, or `db`) and add one entry
to `repo.yaml`. Nothing else in this module changes. The unit brings its own `Makefile` (service) or
`package.json` scripts (app, package) and takes dependency versions from the catalog.

## The lockfile

No `pnpm-lock.yaml` is shipped: a lockfile names the design system's scope (`@<scope>/tokens`), so a
pre-generated one would be wrong for every scope but one. The lockfile is GENERATED, once, when a
repository is scaffolded: run `make lock` (`pnpm install --lockfile-only --ignore-scripts`; needs the registry;
catalog versions are at least 7 days old at that moment) and commit the result. `make lock-check`
(`pnpm install --frozen-lockfile --lockfile-only --ignore-scripts --offline`) fails when the lockfile is missing
or no longer matches the workspace manifests; measured, it needs neither network nor a package store (a cold
cache is enough), because a frozen install resolves nothing. It is a separate target, NOT a prerequisite of
`verify`: a fresh scaffold has no lockfile until `make lock`, and a repository of Go, Rust or Python units may
have no pnpm. The settings check refuses any lockfile other than the root one (`second-lockfile`) and reports
a workspace with JS packages and no root `pnpm-lock.yaml` (`lockfile-missing`), so a fresh scaffold is RED on
`check-fast` until `make lock` has run and its result is committed.

`make lock-verify` (the root job's last, fatal step; NETWORK) proves what `--frozen-lockfile` trusts: for every locked `name@version`, the registry's own manifest
for it (integrity, publish age against `minimumReleaseAge`), and for every snapshot edge, that the manifest DECLARES that dependency and the locked version satisfies the
declared range (an `npm:` alias resolves to the aliased package). A peer-suffix member of a snapshot key must be a direct edge to the same `name@version` (the edge value
may carry its own nested suffix, which is that snapshot's own business) or a peer of a dependency that pnpm bubbled up into the key: declared as a peer by a package in the
snapshot's reachable subtree and resolved there to the same `name@version`. A name declared as both a dependency and a peer must satisfy BOTH ranges (the
lock's own key never picks the looser one). It does NOT prove that pnpm would resolve the same graph today (no re-resolution), advisories (that is the `audit` job), or tarball contents beyond the
integrity string. It prints every finding up to 40 and the real total (`showing 40 of N`). Its selftest carries the two real peer shapes, minimised from locks of the web-vue and mobile assemblies.

## Dependency confusion (rules `scope-unscoped`, `scope-mixed`, `internal-dep-range`, `workspace-dangling`, `scope-pin`, `install-script`)

The lockfile check proves WHAT is installed. This section is about WHERE a name could be fetched from. An internal package name
(`@scope/ui`) that the public registry could also serve is a dependency-confusion hole: if the workspace link breaks (a typo, a
renamed package, a semver range the workspace does not satisfy), the package manager can quietly fetch a same-named package an
attacker published. Six rules close it, all offline and in `make check-fast` (well under a second). Two entry points read the same function: `make settings-check` (`monorepo_check.py check`) runs the rules a hand-built tree can already meet, and `monorepo_check.py scope` (STRICT) is run by `monorepo-run.sh` before every target, so `make check-fast` and `make verify` stop on it with no unit run. Strict adds `scope-unscoped`, the missing pin and `workspace-dangling`, and applies only to a tree that has opted into scoping (some member is scoped, or a root `.npmrc` exists): a tree whose members are ALL unscoped and which has no `.npmrc` is not judged, which is the limit of that rule (every assembled repository has scoped members and the pin).

- `scope-unscoped` / `scope-mixed`: every workspace package (`apps/*`, `packages/*`) is named `@<one scope>/<name>`. An unscoped
  name is claimable by anyone on the public registry; a scope can be reserved by its owner (npm docs, "About scopes", and the
  registry's own guidance on scoped packages as the way to keep internal names out of the public namespace). One scope per repository.
- `internal-dep-range`: a dependency on a workspace package is exactly `workspace:*` (any field), never a semver range, `latest`
  or `catalog:`. pnpm's `workspace:` protocol makes the install fail instead of falling back to the registry when no workspace
  package matches (pnpm docs, "Workspace protocol"); a plain range falls back whenever the setting `linkWorkspacePackages` is
  off (its default) or the range is not satisfied by the workspace copy. The workspace allow-list refuses the key
  `linkWorkspacePackages`, so nobody flips it, and `resolutionMode` (default `highest`; `time-based` / `lowest-direct` change which
  version a range picks, they do not stop a range from reaching the registry) is refused the same way: neither can be used to
  paper over a range. `workspace-dangling` (strict) is the other half: `workspace:*` that names no member, or a dependency inside the internal
  scope that no member provides, would be an unclaimed internal name.
- `scope-pin`: the ROOT `.npmrc` pins every internal scope with `@scope:registry=https://<registry>/` (pnpm docs, ".npmrc",
  `<scope>:registry`: every package of that scope is fetched from that registry and no other). The file may hold nothing but those
  lines and comments (anything else is `supply-override`, as is an empty file): no `registry=` (a global redirect), no token or other URL-scoped key, no `${...}` (pnpm ignores
  environment expansion in a committed registry URL, since 10.34.2, so a placeholder would silently not pin), no second pin of one scope.
  The `design-system` module (which every other scope-carrying module requires: `web-react`, `web-vue`, `mobile-react-native`) places the
  `.npmrc`, with its SCOPE slot substituted like the package names; a second module placing the same file would collide the moment
  one of them loses its slot. The shipped registry is the public one: if the scope is not on a private registry, reserve it
  (create the org) on the public registry before the first publish, or change the URL to your registry.
- `install-script`: no package.json `preinstall`/`install`/`postinstall`/`prepare`/`pack`/`publish` hook in any manifest, and a locked
  dependency whose lock entry says `requiresBuild: true` must be an `onlyBuiltDependencies` entry (already a reviewed list: a plain
  name with a `# reason:` comment; pnpm docs, `onlyBuiltDependencies`, blocks every install script that is not listed). CI installs with
  `--ignore-scripts`, and `strictDepBuilds: true` makes pnpm fail rather than skip a build it was not told to run.

Scope of the claim: these rules read the files in the repository. They do not prove that the scope is reserved on a registry, nor that the
registry honours the pin; the pin is what tells pnpm where to look, the reservation is what stops anyone else answering there.

## Not here

A root-level `pnpm install` (only the `ts` legs of the root workflow install, with `--frozen-lockfile --ignore-scripts`; the settings
check runs in `make check-fast`, `make verify` and the workflow's `root` job), a secret-scan job, image build and SBOM jobs, a scheduled
(nightly) run, the root
`production.yaml` v2 `units:` stanza (a later step generates it from `repo.yaml`), the tools a unit
uses (eslint, vitest config), Docker.

Tested by `scripts/tests/monorepo-root-{rules,matrix,tail}-selftest.sh` (three parts of one suite, sharing `scripts/tests/lib/monorepo-root-fixture.sh`, run side by side by the selftest pool; needs python3 with PyYAML). The default run is hermetic
(no pnpm, no network) and is what CI runs; `MONOREPO_LIVE=1`, set by a human with pnpm 10.34.3 and the registry,
adds the live pnpm cases.
