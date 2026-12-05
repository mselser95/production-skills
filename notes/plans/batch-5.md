# Batch 5: the rest of phase 1 (base: master 1c4f646)

Validated with master's `scripts/plan-dag.py`: OK tasks=14 waves=6 max_width=5.

## Docs decision: the gallery becomes the docs site. Storybook is not adopted.

Facts on master:
- `packages/ui/src/components/` has 22 components, and each has `packages/ui/test/rows/<Name>.rows.tsx`.
  A rows file is a story in all but name (`{component, state, render}`). `apps/gallery/src/discover.ts` already
  finds them by glob and serves each row at its own address.
- The gallery already has the browser tier: Playwright, axe (`e2e/support/a11y.ts`), contrast
  (`e2e/support/contrast.ts`), focus, RTL and media specs. `packages/tokens` exports
  `contrastPairs`/`contrastRatio`, checked by `test/contrast.test.ts`.
- There are no `*.stories.*` files and no changesets on master.

Why the gallery and not Storybook 10:
- **Dependency weight.** Storybook adds hundreds of transitive packages to a `catalogMode: strict` catalog
  that pins exact versions, with `minimumReleaseAge: 10080`. Its many packages move in lockstep, so each bump
  waits 7 days across the whole set. Storybook bundles esbuild, whose postinstall conflicts with
  `onlyBuiltDependencies: []` and `strictDepBuilds`. The catalog's allow-list (`monorepo-settings-check.sh`)
  would need a new reasoned exception.
- **Supply chain.** `blockExoticSubdeps` and `trustPolicy: no-downgrade` apply to every one of those packages.
  The gallery needs nothing that is not already in the catalog (vite, react, playwright, axe).
- **Time budget.** A Storybook build takes tens of seconds, which breaks the 15 s per-check budget and the 1 min
  CI budget. The gallery's vite build and vitest checks already fit.
- **No new coverage.** Storybook's test-runner and a11y addon would repeat what the gallery's tier already does.

Plan for the same sections:
- **Foundations:** Color with contrast ratios, Type, Spacing, Tokens.
- **Components:** one page per component, built from its rows file.
- **Patterns:** Form, DataList (DataTable + Pagination + EmptyState) and AppShell (AppBar + Menu).
- **Contrast check:** the Color page shows exactly `contrastPairs`, and each pair meets its threshold. This is a
  unit test, plus the browser contrast probe on the docs pages.
- **Story-coverage gate:** every component exported from `ui/src/index.ts` has a rows file with at least one row,
  and vice versa. It goes RED when a rows file is deleted (the selftest mutation is in T-ds-wire-batch5).
- **Changesets:** the `.changeset/` file format, which stays compatible with `@changesets/cli`, plus a checker
  with no dependencies (`changeset-check.mjs`). It fails when a `packages/*/src` change ships without a
  changeset. Docs pages are discovered (`src/docs/**/*.page.tsx`), so the three section tasks never touch a
  shared registry.

## Flows finding

No spec format declares flows: `_shared/formats/acceptance-spec.md` has only `surface`, `matrix` and `cases`.
The only flow declaration is `prod-new/modules/web-react/apps/web/e2e/flows.yaml` (F1 to F6, `- id:` blocks).
`e2e/support/flow-coverage.ts` closes that file against `@flow:<id>` tags in every viewport project.

This batch adds a minimal optional `flows:` block to the acceptance spec. Each flow has `id`, `title`,
`screen` and `cases: [AC-..]`, in the same plain layout so it parses without a YAML library.
`acceptance-coverage.sh` checks that block's shape and that its AC references exist. A new
`spec-flow-coverage.ts` checks that the spec flows equal the `flows.yaml` ids. `flow-coverage.ts` already
checks `flows.yaml` against the tags, so together they close spec flows against tagged Playwright tests in
both directions.

## Demo finding

`demos/` holds only `INDEX.md` (43 table rows, each a separate public `mselser95/*-demo` repo) and
`validate-demo.sh`. The script clones the demo by name, runs `run-demo.sh`, and expects each declared control
to exit 1. It has a clone-source override.

T-demo-e2e builds `demos/prod-new-monorepo/` in-tree:
- It assembles monorepo-root, design-system, web-react and a Go service with `scripts/assemble.py` into scratch.
- It runs the generated repo's full gate in the 2-CPU container and expects FAIL 0.
- It declares one control per new gate: story coverage, foundations contrast, spec flows, and changeset. Each
  control must exit 1.

## Waves

1. T-changesets, T-docs-shell, T-flow-format, T-num-followups, T-story-coverage
2. T-docs-components, T-docs-foundations, T-docs-patterns, T-flow-gate-web
3. T-docs-e2e, T-flow-gate-selftest
4. T-ds-wire-batch5 (wiring: selftests, READMEs, weights, mutation baseline, Makefile)
5. T-demo-e2e
6. T-demo-index (wiring: INDEX row, validate-demo local source)

## Needs owner input

- **Storybook.** The plan does not adopt it. If the owner wants Storybook proper, it brings a large new
  dependency tree and an esbuild build-script exception.
- **`@changesets/cli` for publishing.** It is a dependency; only the format and the checker are planned.
- **Where the demo lives.** It can be in-tree (planned) or a new public repo, which is an outward action.
- **The demo's `pnpm install` needs a populated store or network.** It is a demo, not a hermetic gate. This is
  unverified.
