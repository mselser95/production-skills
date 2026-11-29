# web-react

Two framework-free TypeScript packages, assembled into a monorepo as `packages/<id>`, and one application as `apps/web`:

- `format`: display formatting of numbers and values.
- `api-client`: a typed HTTP client that validates responses with a schema.
- `apps/web` (unit `web`, `kind: app`): the smallest real web application over these two packages and the design-system
  `ui` and `theme` packages (one account screen, built with vite).

## Use

- Needs the `monorepo-root` module (workspace, catalog, root Makefile and CI) AND the `design-system` module: the app
  depends on `@<SCOPE>/ui` and `@<SCOPE>/theme` (`workspace:*`). The dependency is declared in `module.json`
  (`requires: ["monorepo-root", "design-system"]`): without the root the assembler exits 1 with
  `module web-react requires module monorepo-root, which is not selected`, and without design-system with
  `module web-react requires module design-system, which is not selected`; both write nothing.
- One slot, `SCOPE` (npm scope without the leading `@`), the same slot `design-system` declares; give it once and
  it applies to both. Package names become `@<SCOPE>/format`, `@<SCOPE>/api-client` and `@<SCOPE>/web`.
- The module declares the two packages and the app as units, so the assembled `repo.yaml` lists them
  (`kind: package` and `kind: app`, `language: ts`). It places `packages/**` and `apps/**` at the repository root.
- `zod`, `fast-check`, `vite` and `@vitejs/plugin-react` are the four entries this module ADDS to the root module's catalog
  (`@types/node`, `typescript`, `vitest`, `react`, `jsdom` and the testing-library entries were already there). An assembly
  WITHOUT web-react still carries those four entries, unused; neither the root settings check nor the workspace's
  `catalogMode: strict` objects to an unused catalog entry.

## What an assembled monorepo runs for these units

- Each package's and the app's `typecheck` script (tsc) and its `test` script (vitest), the type check first: root `make check-fast`
  runs `typecheck`, `make test` runs `test`, `make verify` runs both, and the root CI ts leg runs both, once each
  (vitest does not type-check). The same holds for the design-system packages. A package or app without a `typecheck` script
  is a finding of the root settings check. That is all those targets run: no production build and no browser run (the browser tier is its own job, below).
- The app's `typecheck` and `test` need NO other unit built first: its one import of the generated stylesheet
  (`@<SCOPE>/theme/css`, in `src/main.tsx`) is declared in `src/css.d.ts`, and no test imports `main.tsx`; the other
  workspace packages export their TypeScript sources. Only the app's `build` script (`vite build`, not a root gate target)
  needs the theme package's `build` to have run first, because `./css` points at the generated `dist/theme.css`: run
  `pnpm --filter @<SCOPE>/theme build` before `pnpm --filter @<SCOPE>/web build`.
- The packages' own guard suites in this repository (`scripts/tests/web-*-selftest.sh`) are separate and are not
  part of an assembled tree.

The app also has a browser test tier (the script `e2e`, with `e2e/` and `playwright.config.ts`, placed with the rest of `apps/web`).
The unit DECLARES its tier with three pieces: the script `e2e`, the file `e2e/runner-image` (one line, the browser test runner's
official container image, pinned by digest) and the script `e2e:prepare` (it builds the theme package the app imports). The
monorepo root's CI job and its `make e2e` target run the tier from those pieces: `pnpm --dir apps/web run e2e:prepare`, then
`pnpm --dir apps/web run e2e`. ONLY the CI job installs the workspace first (`pnpm install --frozen-lockfile --ignore-scripts`) and runs
the two scripts in that image, as a non-root user; `make e2e` installs nothing, expects an existing install, starts no container and
runs the same two scripts wherever it is invoked, so the browsers must already be there
(inside that image, or installed by the developer), and without them it fails with the runner's own message. This holds only together with the
root module that carries the job and the target, and the two land together. That CI job has never run on the hosting platform
(it was only measured in a container). The root targets `make check-fast`, `make test` and `make verify` still run the type check
and the unit tests only, and the app's `typecheck` does not cover `e2e/`: the `e2e` script type-checks it with its own
`e2e/tsconfig.json` before it runs the tier.
