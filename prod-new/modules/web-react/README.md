# web-react

Two framework-free TypeScript packages, assembled into a monorepo as `packages/<id>`:

- `format`: display formatting of numbers and values.
- `api-client`: a typed HTTP client that validates responses with a schema.

## Use

- Needs the `monorepo-root` module (workspace, catalog, root Makefile and CI). It does NOT need `design-system`:
  no package here depends on it, and the module assembles with the root alone.
- One slot, `SCOPE` (npm scope without the leading `@`), the same slot `design-system` declares; give it once and
  it applies to both. Package names become `@<SCOPE>/format` and `@<SCOPE>/api-client`.
- The module declares both packages as units, so the assembled `repo.yaml` lists them
  (`kind: package`, `language: ts`).
- Its third-party dependencies (`zod`, `fast-check`) have lines in the root module's catalog.

## What an assembled monorepo runs for these packages

- Each package's `typecheck` script (tsc) and its `test` script (vitest), the type check first: root `make check-fast`
  runs `typecheck`, `make test` runs `test`, `make verify` runs both, and the root CI ts leg runs both, once each
  (vitest does not type-check). The same holds for the design-system packages. A package without a `typecheck` script
  is a finding of the root settings check.
- The packages' own guard suites in this repository (`scripts/tests/web-*-selftest.sh`) are separate and are not
  part of an assembled tree.
