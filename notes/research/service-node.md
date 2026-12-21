# Research note: service-node (TypeScript on Node.js service, 4th service language)

Date 2026-12-04. Fetched 2026-12-04 unless marked UNVERIFIED. Shape copied from
`origin/master:prod-new/modules/service-python` (Makefile `check-fast`/`verify`, `observability/{emitted-metrics,spans}.yaml`,
`tests/architecture`, `tests/contract`); toolchain copied from `monorepo-root` and `web-react`.

## 0. What the repo already fixes (stay consistent)

Read from origin/master (`git show`):
- `monorepo-root/package.json`: `packageManager pnpm@10.34.3`, `engines node >=24 <27`. `.nvmrc` = `26`.
- `monorepo-root/pnpm-workspace.yaml`: `catalogMode: strict`; catalog pins EXACT versions: `typescript 7.0.2`, `vitest 5.1.1`,
  `zod 4.6.7`, `fast-check 4.10.3`, `@types/node 26.6.6`. Policy: `engineStrict`, `strictPeerDependencies`, `strictDepBuilds`,
  `onlyBuiltDependencies: []` (each entry needs a `# reason:` comment), `blockExoticSubdeps: true`, `minimumReleaseAge: 10080`,
  `trustPolicy: no-downgrade`. `monorepo-settings-check.sh` ALLOW-lists the keys: a new key (overrides, `minimumReleaseAgeExclude`,
  `allowBuilds`, a registry) is refused, and a catalog entry must be an exact version.
- `monorepo-root/tsconfig.base.json`: nodenext, es2023, `strict`, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`,
  `noImplicitOverride`, `noFallthroughCasesInSwitch`, `noUncheckedSideEffectImports`, `noImplicitReturns`, `verbatimModuleSyntax`,
  `isolatedModules`, `erasableSyntaxOnly`, `allowImportingTsExtensions`, `noEmit`, `skipLibCheck:false`.
  This is already the Node type-stripping profile (see 3). The service `tsconfig.json` extends it as web-react's does.
- web-react: tests are `vitest run`; `typecheck` is `tsc -p tsconfig.json`; zod is the validation library (api-client README
  lines 86-134: only `import { z } from 'zod'`, strict objects, no `as`).
- ESLint: NOT a pinned dependency anywhere. `api-client/README.md:338-353` documents a flat-config selector set
  (`@typescript-eslint/consistent-type-assertions: assertionStyle never`) and says "NOT VALIDATED: ESLint is not a pinned
  dependency". Prettier and Biome: no mention. So lint/format stack is a NEW decision (see 6).
- service-python contract: `observability/emitted-metrics.yaml` (name, type counter|gauge, closed `labels`, `note`) and
  `spans.yaml` (name, `emitted_by` file + symbol, `attrs`, `note`) compared with the code and a real `/metrics` scrape in BOTH
  directions; spans are call-site checked only, "no exporter wired yet". Metric names `svc_*`; build info gauge `svc_build_info{revision}`.
  Python recorder is hand-rolled Prometheus text, stdlib only.

## 1. Sources (all fetched)

| URL | Taken from it |
|---|---|
| https://nodejs.org/en/about/previous-releases | v26 Lithium LTS, v24 Krypton LTS, v22 Jod LTS, v25 and v20 EOL. The page's last column is "Last updated", NOT end of life (the fetch summary guessed wrongly), so dates come from the schedule below. |
| https://raw.githubusercontent.com/nodejs/Release/main/schedule.json | v24: lts 2025-10-28, maintenance 2026-10-20, end 2028-04-30. v26: start 2026-05-05, lts 2026-10-28, maintenance 2027-10-20, end 2029-04-30. v22: end 2027-04-30. v27: start 2027-04-22, end 2030-04-30. |
| https://nodejs.org/dist/index.json | latest: v26.14.0 (2026-11-30), v24.23.0 (2026-11-30), v22.23.5 (2026-11-11). |
| https://nodejs.org/docs/latest-v26.x/api/typescript.html | Type stripping is on by default and Stable since v25.2.0 / v24.12.0; erasable syntax only; tsconfig ignored; imports need `.ts`; `type` imports required; no `.tsx`; `node_modules` refused; `--experimental-transform-types` removed in v26. |
| https://nodejs.org/en/learn/getting-started/security-best-practices | Server timeouts (`headersTimeout`, `requestTimeout`, `timeout`, `keepAliveTimeout`, `maxRequestsPerSocket`, agent `maxSockets`), request smuggling (no `insecureHTTPParser`), `crypto.timingSafeEqual`, lockfile + `--ignore-scripts`, dependency cooldown, prototype pollution (schema validation, `Object.hasOwn`), `--permission` model, no experimental features in prod, run Scorecard. |
| https://cheatsheetseries.owasp.org/cheatsheets/Nodejs_Security_Cheat_Sheet.html | Allowlist/schema input validation; do not resume after `uncaughtException`; error listeners on emitters; no stack traces to clients; structured logging with redaction and control-char sanitising; Helmet; per-route body limits; `trust proxy` never `true`; `--permission`; ReDoS; no `eval`/`exec` on input; `npm audit`. |
| https://github.com/ossf/scorecard/blob/main/docs/checks.md | 19 checks. Those the module can satisfy in a generated repo: Pinned-Dependencies, Token-Permissions, Dangerous-Workflow, Dependency-Update-Tool, SAST, Vulnerabilities, Security-Policy, SBOM, Signed-Releases, License, Binary-Artifacts, CI-Tests. |
| https://pnpm.io/settings/dependency-resolution | `minimumReleaseAge` unit is MINUTES (default 1440; repo 10080 = 7 days), applies to transitive deps, strict resolution fails when not satisfiable; `trustPolicy: no-downgrade` fails an install whose package has weaker trust evidence (provenance/trusted publisher) than an earlier release; `blockExoticSubdeps` default true. `trustLockfile` default false: keep it false. |
| https://pnpm.io/settings | Lists `audit.level`, `audit.ignore`. Also lists `allowBuilds` under build settings, while this repo uses `onlyBuiltDependencies`: UNVERIFIED whether pnpm 10.34 or 12.26 renamed it. The settings check pins the repo's spelling; do not change it from this module. |
| https://opentelemetry.io/docs/languages/js/ | Traces and metrics Stable, logs Development; supports active and maintenance LTS Node. |
| https://nodejs.org/api/http.html (first 100k chars) | `server.close()` since v19 also closes idle connections; `closeAllConnections()` kills active ones, call it AFTER `close()`. Default timeouts were not on the fetched part: UNVERIFIED (recollection: headersTimeout 60s, requestTimeout 300s, keepAliveTimeout 5s); the template sets every one explicitly, so the defaults do not matter. |
| https://typescript-eslint.io/users/configs/ | `strict-type-checked` and `stylistic-type-checked` presets; not under semver; needs `parserOptions.projectService`. |
| npm registry `latest` metadata (curl) | Versions and engines in section 2; peer ranges in 6. |

## 2. Pinned versions

Node (support window from schedule.json, today 2026-12-04):
- v26 "Lithium": LTS from 2026-10-28, maintenance 2027-10-20, EOL 2029-04-30. v24 "Krypton": maintenance since 2026-10-20, EOL 2028-04-30.
  v22 EOL 2027-04-30. This matches `engines >=24 <27` and `.nvmrc 26`.
- **Pick Node 26 (Lithium)** for the image and CI; the engines range keeps 24 valid. Latest patch 26.14.0.
- Image: `node:26-bookworm-slim`; index digest fetched from the Docker Hub API on 2026-12-04:
  `sha256:c54438ba7af5c051f986abcbd084d07111a0c442343f3c27941806a4dddcb57c` (manifest-list digest, tag last pushed 2026-12-01).
  The module's `image.lock` must still re-resolve and pin by digest at generation time; this is a recorded starting value, to be pinned.
  Runtime stage: distroless or the slim image, non-root `node` user, `--init` or `tini`-less (Node as PID 1 handles SIGTERM itself, see 5).
- npm `latest` on 2026-12-04 (engines in brackets). Catalog entries need EXACT versions and age >= 7 days: re-check each date before pinning.

| package | version | note |
|---|---|---|
| typescript | 7.0.2 (catalog) / 6.0.3 | see the conflict in 6 |
| @types/node | 26.6.6 (catalog; registry has 26.6.11) | |
| zod | 4.6.7 (catalog) | |
| vitest | 5.1.1 (catalog; registry 5.1.2) | needs node ^22.12 or ^24 or >=26 |
| fast-check | 4.10.3 (catalog; registry 4.11.0) | |
| pino | 10.4.0 | |
| eslint | 10.16.0 | node ^20.19 or ^22.13 or >=24 |
| typescript-eslint | 8.74.0 | peer `typescript >=4.8.4 <6.1.0` |
| prettier | 3.10.2 | |
| dependency-cruiser | 18.9.0 | node ^22 or ^24 or >=26 |
| @opentelemetry/api | 1.10.0 | |
| @opentelemetry/sdk-metrics | 3.1.2 | node >=22.15 |
| @opentelemetry/sdk-trace-base | 2.12.0 | |
| @opentelemetry/exporter-prometheus | 0.302.0 | |
| @opentelemetry/sdk-node | 0.302.0 | experimental-line version, node >=22.15 |
| fastify | 5.12.8 (candidate, see 4) | |
| hono | 4.13.23 (not chosen) | |
| osv-scanner | v2.7.1 (GitHub release) | |
| pnpm | repo pins 10.34.3 (latest release is 12.26.0, outside engines `<13` but newer than the repo pin; not this module's call) | |

## 3. TypeScript: tsconfig and running it

- tsconfig: extend `../../tsconfig.base.json` (web-react does). Service overrides only `include` and `lib: ["es2023"]` (no `dom`).
  Strict set is already the maximum useful one; add nothing that Node type stripping forbids.
- **Decision: run the TypeScript natively with type stripping (Node 26), and use `tsc --noEmit` only as the type gate.** Reasons:
  stripping is Stable on 24.12+ and 25.2+ (typescript.html), the base already sets `erasableSyntaxOnly`, `verbatimModuleSyntax`,
  `allowImportingTsExtensions`, `noEmit`; so there is no build step, no emitted JS to diverge from the source, no tsx dependency,
  and stack traces keep their line numbers (stripping keeps positions).
- Consequences the template must handle: relative imports end in `.ts`; use `import type`; no enums, no parameter properties,
  no runtime namespaces (use `as const` objects and explicit fields); path aliases via `package.json` `"imports": {"#app/*": ...}`
  not `paths`; `.tsx` unsupported (n/a for a service). A gate that runs `node --check`-style import of every `src/**/*.ts` entry
  through real Node proves stripping works, because `tsc` alone accepts code Node rejects (enum with `erasableSyntaxOnly` off).
- Entry: `node src/main.ts` (container `CMD ["node","src/main.ts"]`). Production dependency set is installed with
  `pnpm install --frozen-lockfile --prod`; sources are copied as-is. Stripping refuses TS inside `node_modules`, so every dependency
  must ship JS (all chosen libraries do).
- UNVERIFIED: a `tsc 7` compile of this exact tsconfig and a Node 26 import of the template were not run (host-safety budget).

## 4. HTTP framework: node:http vs Fastify vs Hono

- **Decision: `node:http` with a thin router, no framework** in the template (mirrors service-python, whose `http_server.py` is
  stdlib), with `zod` for every body/query. Reasons: (1) zero runtime dependencies on the request path means a smaller
  supply-chain surface, which the whole supply-chain section depends on; (2) the Python and Go templates are also stdlib-first;
  (3) every hardening knob Node documents is on `http.Server` (`headersTimeout`, `requestTimeout`, `keepAliveTimeout`,
  `maxRequestsPerSocket`, `closeIdleConnections`) and a framework only wraps them; (4) the service has the same 3 routes as the
  Python template (health, ledger commands, `/metrics`); (5) hexagonal inbound adapter is naturally "decode, call one use case,
  map outcome".
- Fastify 5 (candidate if the routes grow): validated schemas, built-in pino, `@fastify/helmet`; but 15 direct deps
  (avvio, find-my-way, ajv-compiler, ...) and a second validation system next to zod (JSON Schema/ajv). Hono 4: no pino, targets
  edge runtimes; its multi-runtime abstraction is unused here. Neither is wrong; the choice is a size/surface trade-off.
- The router must: cap body at a fixed byte limit before parsing (OWASP: per-route limit), require `content-type: application/json`,
  reject duplicate or unknown keys (zod strict objects, repo rule), parse with `JSON.parse` then zod (no prototype pollution: zod
  rebuilds the object), return a fixed error envelope without stack traces, send `Cache-Control: no-store`, `X-Content-Type-Options:
  nosniff`, no `x-powered-by`. `trust proxy` is not applicable: the service reads no forwarded header.
- Mirror service-python's `test_http_bounds/hardening/strictness` tests: oversize body, slow headers, wrong content type,
  unknown field, duplicate JSON key, invalid UTF-8.

## 5. Validation, logging, observability, shutdown

**Validation:** `zod` 4.6.7 (already in the catalog, rules in api-client README). Config parsed once at startup into a frozen
typed object (like `platform/config.py`): env is read in ONE file; everything else gets the value injected. Money is a string or
`bigint` of minor units, never `number` (the ledger domain stays integer, as in Python `money.py`).

**Logging:** `pino` 10.4.0, JSON to stdout, `redact` paths for `authorization`, `cookie`, `*.token`, `*.password` (OWASP: never log
secrets, sanitise control chars; pino escapes them in JSON). One logger injected, never imported in domain/app (log from
adapters or through a `Logger` port). Level from config. UNVERIFIED: pino 10 option names (`redact`, `base`) were not re-read from docs.

**Observability, same contract as service-python:**
- Keep the contract files identical in schema: `observability/emitted-metrics.yaml` (`name,type,labels,note`) and
  `observability/spans.yaml` (`name,emitted_by,attrs,note`), same names (`svc_build_info`, `svc_commands_total{command,outcome}`,
  `svc_ledger_balance_minor`, spans `svc.deposit`, `svc.withdraw`) so a dashboard or alert written for one language works for all.
- The app depends on a `Recorder` port (`counter(name, labels)`, `gauge(name, value, labels)`, `span(name, attrs, fn)`), exactly
  Python's `NullRecorder`/`MetricsRecorder`. Default adapter: in-process Prometheus text renderer (no dependency), served on `/metrics`.
  This keeps the contract test hermetic and bidirectional: it greps `recorder.counter("…")` calls in `src/` against the YAML and
  scrapes a real `/metrics`.
- OpenTelemetry is a second adapter behind the same port: `@opentelemetry/api` 1.10.0 in the adapter, and a startup module that
  builds `MeterProvider` (sdk-metrics 3.1.2) with `PrometheusExporter` (0.302.0) or an OTLP exporter, and a `NodeTracerProvider`
  (sdk-trace-base 2.12.0). Prefer these small SDK packages over `sdk-node` (0.302.0, experimental-line, pulls auto-instrumentation).
  Traces and metrics are Stable, logs are Development (opentelemetry.io), so do not wire OTel logs; pino stays the log path.
  Use the API only: libraries and the app call the no-op API when no SDK is registered, so the port adapter costs nothing off.
- Metric naming: OTel to Prometheus translation appends `_total` to counters and may add unit suffixes; the OTel adapter must
  create instruments whose translated name equals the YAML name (e.g. instrument `svc_commands` becomes `svc_commands_total`). The
  contract scrape test catches a mismatch. UNVERIFIED which exporter option disables suffix addition in 0.302.0.
- Span rule as in Python: every span name in code is in `spans.yaml` and `emitted_by` names a file containing the name; in v1 the
  spans are call-site-checked and an exporter is optional. Add `span.recordException` only with the error class, never message text
  that can hold user data.
- Resource attributes: `service.name`, `service.version` from `SVC_REVISION`; build-info gauge as in Python.

**Graceful shutdown** (Node http docs, OWASP "do not resume after uncaughtException"):
1. SIGTERM and SIGINT handler (once): set `ready=false` so `/readyz` returns 503, wait `SHUTDOWN_DRAIN_MS` for the load balancer.
2. `server.close()` (stops accepting and, since v19, closes idle keep-alive connections), then wait for in-flight requests, with a
   deadline `SHUTDOWN_TIMEOUT_MS`.
3. On deadline: `server.closeAllConnections()` AFTER `close()` (docs: avoids a race), flush OTel (`provider.shutdown()`), `process.exit(1)`.
4. Close outbound adapters (pools) after the server, then exit 0.
5. `uncaughtException` and `unhandledRejection`: log once, start the same shutdown, exit non-zero. Never continue.
Mirror `tests/unit/test_shutdown.py`: second signal does not double-run; in-flight request completes; a stuck request is cut at the
deadline; `/readyz` flips before `close()`.
Health: `/healthz` (process alive, no dependency check) and `/readyz` (dependencies reachable and not draining).
Node permission model: run with `--permission --allow-fs-read=<app dir>` once the service is dependency-light (OWASP and Node docs
recommend it); the template makes it a documented opt-in because network flags depend on the Node minor. UNVERIFIED on 26.14.

## 6. Lint, format, architecture test

Findings that drive the decision:
- `typescript-eslint` 8.74.0 peer range is `typescript >=4.8.4 <6.1.0` (npm metadata, both `typescript-eslint` and
  `@typescript-eslint/parser`). The repo catalog pins `typescript 7.0.2`. With `strictPeerDependencies: true` the install FAILS.
- The npm `typescript@7.0.2` manifest has a `bin` (`tsc`) but no `main` and only platform packages as optional dependencies: it
  is the native compiler, with no JavaScript API that typescript-eslint can load. UNVERIFIED by running; read from registry metadata.
- Proposed resolution (needs a human ratification because it adds a catalog entry): a named catalog
  `catalogs.lint: { typescript: 6.0.3 }` (6.0.3 is the newest 6.0.x, published 2026-04-16, so older than 7 days) used ONLY by the
  service's lint toolchain (`"typescript": "catalog:lint"`), while the type gate calls the 7.x compiler through an alias
  `typescript-native: catalog:` -> `npm:typescript@7.0.2` run as `node_modules/typescript-native/bin/tsc`. `monorepo-settings-check`
  already accepts `catalogs`; the alias form is UNVERIFIED against that check.
- Fallback if that is rejected: type gate with TS 6.0.3 for the service only (still matches `strict` list; the flags in the base are
  accepted by 6.0).

Decision (consistent with repo: vitest + zod + ESLint flat config already assumed in api-client README):
- **ESLint 10.16.0 + typescript-eslint 8.74.0, flat config `eslint.config.mjs`**, presets `strictTypeChecked` and
  `stylisticTypeChecked`, `languageOptions.parserOptions.projectService: true` (typescript-eslint docs). Warning from the docs:
  `strict-type-checked` is not under semver, so pin the exact version (catalog does) and review on every bump.
- Extra rules (the api-client README's): `consistent-type-assertions {assertionStyle:'never'}`, `no-floating-promises`,
  `no-misused-promises`, `switch-exhaustiveness-check`, `no-restricted-globals`/`no-restricted-syntax` for `fetch` outside the
  outbound adapter, `no-restricted-imports` for `node:fs`, `node:net`, `node:child_process` inside domain/app, `no-eval`,
  `no-implied-eval`, `no-new-func`. Add `eslint-plugin-security` only if OWASP's suggestion is wanted: UNVERIFIED version and it is noisy.
- **Formatter: Prettier 3.10.2** (`prettier --check .`). Biome 2.6.10 is a valid single-tool alternative, but it would be a
  second lint engine beside type-aware ESLint (Biome has no typescript-eslint type-aware rules), and the repo has neither. Prettier
  does only formatting, so no overlap with ESLint. `.editorconfig` already exists in monorepo-root; Prettier reads it.
- Hexagonal layout `src/`: `domain/` (pure: no imports except itself; no `node:*`, no clock, no `Math.random`, no float money),
  `app/` (use cases + `ports.ts`), `adapters/inbound/` (http), `adapters/outbound/` (memory store), `platform/` (config, clock, ids,
  recorder, shutdown), `main.ts` (composition root). Same zones and rules as `test_boundaries.py`.
- **Architecture test: `dependency-cruiser` 18.9.0** (`.dependency-cruiser.cjs`) as the dependency-direction gate, plus a small
  vitest fitness test that re-implements the Python AST checks that depcruise cannot express (no `Date.now`/`new Date()` or
  `Math.random` in domain/app unless via the injected clock; `process.env` only in `platform/config.ts`; no `number` money field).
  Why depcruise over `eslint-plugin-boundaries` (7.4.5): it also detects cycles (`no-circular`), orphans, and does reachability
  (`reaches`) rules, and it runs as its own command so the gate fails loudly when its config is empty. Each rule's forbidden test
  must be proven non-vacuous: the tests in section 9 plant a violating import and expect exit non-zero.
- Rules: domain imports nothing; app imports only domain and `ports`; inbound never imports outbound; outbound never imports app or
  inbound; platform never imports app or adapters; no circular; no `node_modules` import in domain/app except an explicit allowlist.

## 7. Testing

- **Runner: vitest 5.1.1** (already in the catalog and used by every TS package; consistent with the repo). `node:test` would be
  zero-dependency but the repo has no `node:test` precedent and vitest gives coverage and `test.each`. Use `vitest run` with
  `pool: 'forks'`. Needs node ^22.12 or ^24 or >=26: fine.
- Property tests: `fast-check` 4.10.3 (catalog) mirrors Hypothesis in `test_ledger_properties.py`: balance never negative,
  idempotent replay, deposit then withdraw conserves. A fixed seed in CI (`FC_SEED`) so a red run is reproducible, as the Python
  "ci" profile.
- Tiers, CI-hermetic status: unit and property (hermetic); contract = observability and manifest equivalence (hermetic, starts the
  server on port 0 and scrapes `/metrics`); architecture (hermetic); HTTP bounds/hardening via a real socket on loopback (hermetic);
  real container integration is N/A for the template (memory store). Failure injection: a store that throws, a clock that goes
  backwards, a recorder that throws (the request must still answer), SIGTERM under load.
- Coverage: `@vitest/coverage-v8`, thresholds as a gate: UNVERIFIED version; not in the python template ("Coverage ... NOT implemented"),
  so keep it listed as a non-gate to match.

## 8. Supply chain

- pnpm only (`packageManager` pin, `engineStrict`). `pnpm install --frozen-lockfile` in CI. The service package uses `catalog:`
  for every third-party dependency and `workspace:*` for siblings; the settings check rejects anything else.
- `minimumReleaseAge: 10080` (7 days, in MINUTES), `trustPolicy: no-downgrade`, `blockExoticSubdeps: true`, `strictDepBuilds: true`
  with `onlyBuiltDependencies: []`. None of the chosen packages needs a postinstall (vitest uses esbuild/rolldown: if its platform
  binary needs a build, add it WITH a `# reason:` comment; UNVERIFIED which of the dev tools will require it).
- Audit: `pnpm audit --audit-level=high` (needs network; `audit.level` and `audit.ignore` settings exist) AND `osv-scanner` v2.7.1
  over `pnpm-lock.yaml` (OSV is also what Scorecard's Vulnerabilities check uses). Follow service-python's `gates/audit.py`:
  fail CLOSED when the scan cannot reach the database, and waivers in a checked-in file with an expiry date.
  UNVERIFIED: `osv-scanner scan -L pnpm-lock.yaml` flags were not run.
- Provenance: `pnpm publish --provenance` / npm trusted publishing apply only to published packages; a service is not published to npm,
  so provenance here means (a) `trustPolicy: no-downgrade` for what we CONSUME, and (b) for what we SHIP: container image built in CI
  by digest, `actions/attest-build-provenance` (SLSA) and an SBOM (Scorecard `Signed-Releases`, `SBOM`). UNVERIFIED: action version.
- CI workflow hygiene from Scorecard: top-level `permissions: contents: read`, actions pinned by commit SHA, no `pull_request_target`
  checkout of PR code, a Dependabot/Renovate config (Dependency-Update-Tool), `SECURITY.md`.
- Runtime: non-root, read-only root filesystem, no shell in the final image if distroless, `NODE_ENV=production`, inspector disabled
  (Node doc: DNS rebinding).

## 9. Proposed module layout and per-file gate and mutation

`prod-new/modules/service-node/{module.json,template/}`; slots `SERVICE`, `OWNER` (no `PACKAGE`: path is `services/<SERVICE>`).
`unit_kind: service`, `unit: {kind: service, language: node}`. Gates are run through `make check-fast` / `make verify` in a pinned
`node:26` container; no step over 1 minute (repo rule).

| file | gate | mutation that turns it RED |
|---|---|---|
| `package.json` (`type: module`, engines, scripts, `catalog:` deps) | settings check + install | put `"zod": "^4"` instead of `catalog:` |
| `tsconfig.json` (extends base) | `tsc --noEmit` | set `"strict": false` override and use an implicit any; a gate test asserts the effective flags |
| `eslint.config.mjs` | `eslint .` + a selftest that lints a planted `as` cast and a floating promise | delete the preset line |
| `.prettierrc` / `.prettierignore` | `prettier --check .` | add a misformatted line |
| `.dependency-cruiser.cjs` | `depcruise src` + selftest planting a domain to adapters import | remove the `domain-pure` rule |
| `src/main.ts` (composition root) | boot test + `node src/main.ts` smoke | import a file with an enum: Node fails with ERR_UNSUPPORTED_TYPESCRIPT_SYNTAX |
| `src/domain/*.ts` (ledger, money, errors) | unit + fast-check + architecture | add `Math.random()` or a `number` money field |
| `src/app/{ledger-service,ports}.ts` | unit with fakes + architecture | import an adapter |
| `src/adapters/inbound/http-api.ts`, `http-server.ts` | unit + bounds/hardening/strictness tests on a loopback socket | raise the body limit; drop `Cache-Control: no-store`; accept unknown keys |
| `src/adapters/outbound/memory-store.ts` | unit | return the live array instead of a copy |
| `src/platform/{config,clock,ids}.ts` | config tests; architecture "env only here" | read `process.env` in `app/` |
| `src/platform/recorder.ts` (Prometheus text) | contract test both directions | emit an undeclared metric; rename a label |
| `src/platform/otel.ts` (OTel adapter) | contract test over the OTel path with in-memory readers | instrument name that translates to a different series name |
| `src/platform/shutdown.ts` | shutdown tests (flip readiness, deadline, double signal) | remove `closeAllConnections` after deadline: the stuck-request test hangs |
| `observability/emitted-metrics.yaml`, `spans.yaml` | contract test (code vs manifest vs scrape) | add a listed-but-never-emitted metric |
| `tests/**` lanes | lanes-cover gate: every test file in exactly one lane | add a test file outside all lanes |
| `gates/audit.*` + `gates/audit-waivers.txt` | `make audit` (network, fail closed) | point the DB at an unreachable host: must FAIL, not pass |
| `production.yaml`, `Makefile`, `unit.mk` | governed-repo verify | drop a target the standard needs |
| `Dockerfile` (digest-pinned, non-root, `CMD node src/main.ts`) | hadolint-style check + a build-and-run test | change the base to a tag without digest |
| `.github/workflows/node-unit.yml` | actionlint + pin check (Scorecard-style) | unpin an action or add `pull_request_target` |
| `README.md` ("Gates": what is and is not gated) | readme test (as web-react `readme.test.ts`) | mention a gate that does not exist |

## 10. Papers and standards (one line each)

- Node.js security best practices and OWASP Node.js cheat sheet: timeouts, body limits, error handling, redaction, Helmet-equivalent headers.
- OpenSSF Scorecard checks: pinning, token permissions, SAST, dependency tool, signed releases, SBOM: workflow and repo hygiene gates.
- SLSA provenance (UNVERIFIED, not fetched): the image attestation target.
- 12-factor (config in env, logs to stdout, disposability): UNVERIFIED, not fetched; shapes config and shutdown.
- OpenTelemetry semantic and Prometheus compatibility specs (UNVERIFIED, not fetched): metric name translation rule in section 5.

## 11. NOT provable locally

- Registry-dependent steps: `pnpm audit`, osv-scanner database fetch, release-age check (need network and a real registry).
- Provenance attestation and signing of the image (needs a GitHub runner with OIDC); Scorecard score itself (needs the hosted repo).
- A real OTLP collector or Prometheus scraping the service (compose could run one; the template proves only the in-process contract).
- `--permission` flag behavior on the pinned Node minor, and TS 7 plus typescript-eslint interop (see 6): needs a run, not done here.
- Load, slowloris at scale and event-loop lag under traffic.

## 12. UNVERIFIED summary

Not run: tsc 7 on the tsconfig; Node 26 stripping of the template; the `typescript-native` alias passing `monorepo-settings-check`;
pino 10, OTel exporter option names; Prometheus suffix handling; osv-scanner flags; Node http default timeout values; pnpm `allowBuilds`
vs `onlyBuiltDependencies`; SLSA/12-factor/OTel-spec pages (not fetched); the image digest is the Hub index digest, not re-resolved
with `docker`.
