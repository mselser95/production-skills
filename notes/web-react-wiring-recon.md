# Recon: wiring web-react packages into an assembled monorepo (2026-11-28, tree 2255da8, read-only scout)

Facts (file:line as reported by the scout; verify before relying on a line number).

- `prod-new/modules/web-react/` has NO `module.json` and no module README. Packages `format`, `api-client`: name `@ds-scope/<id>`
  (slot literal `ds-scope`, as design-system), scripts `test: vitest run`, `typecheck: tsc -p tsconfig.json`, deps all `catalog:`
  (`zod` runtime in api-client; `fast-check`, `@types/node`, `typescript`, `vitest` dev), no `workspace:*`, tsconfig extends
  `../../tsconfig.base.json`. `ds-scope` also occurs in READMEs and a few src/test lines.
- Manifest schema (`scripts/assemble.py:248-249`, unknown key = exit 2 at :627-629): `id, source, placement, requires, conflicts,
  unit_kind, exclude, root_merge, strict_slots, slot_allow, slots, unit_slot, unit, units`. `units` entries exactly
  `{id, kind, language, path}`, path `packages/<id>` (:673-698). design-system: `slots.SCOPE={literal: ds-scope}`,
  `unit_kind: package`, `placement {"packages/**": "root"}`, `exclude ["README.md"]`.
- Workspace: globs `apps/*`, `packages/*`; catalog has no `fast-check`, no `zod`. `monorepo_check.py` has NO unused-catalog rule;
  `pm-engines` requires a package's `engines` to equal the root's (`node` AND `pnpm`): web-react manifests declare only `node`.
- Pins that must follow, `scripts/tests/monorepo-assembly-selftest.sh`: module lists :47-52 and assemblies :203-213; alone loop
  :111-113 and `slots_for` :54-58; `inv_ok` exact unit set (8 units) :284-299; check-fast unit ids :322-327; F4 catalog invariant
  :345-359 runs on `$D` = root + design-system + python and FAILS on a catalog entry no assembled package uses; leftover-literal
  greps :219-225; scratch copy list :402; mutations :425-447. `monorepo-root-selftest.sh` inlines copies of tokens/theme manifests
  (not coupled). Golden digests cover only the three service modules (no change).
- Gates for a TS package unit today: only the `test` script is mandatory and run (`make test` at the root →
  `pnpm --dir packages/<id> run test`; root CI ts leg runs `test` only). **`typecheck` (tsc) is run by nothing** in an assembled
  monorepo or in root CI, for design-system packages too. `check-fast`/`verify` are optional and absent for packages.
- web selftests: `pending_catalog` logic turns into a real check once the catalog has the line (no edit needed); the live
  recipes inject missing lines in scratch only. api-client README names the zod catalog line (selftest :238).
- No dependency between api-client, format and design-system (only a text "seam" check on the decimal grammar).
- App unit: `kind: app`, `language: ts`, path `apps/<id>`, mandatory target `test` (`monorepo_check.py:33-36`).

Open: do two modules declaring slot `SCOPE` with the same literal merge cleanly; which assembly gets web-react (F4);
whether tsc should become a gate for package units (it should: decide how — a `check-fast` script per package picked up by
the optional-target detection, or `test` = typecheck + vitest).
