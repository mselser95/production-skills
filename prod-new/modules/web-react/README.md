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

- Only each package's `test` script (vitest): `make test` at the root and the root CI ts leg.
- NOT run by anything in an assembled monorepo yet: `typecheck` (tsc). The same is true of the design-system packages.
- The packages' own guard suites in this repository (`scripts/tests/web-*-selftest.sh`) are separate and are not
  part of an assembled tree.
