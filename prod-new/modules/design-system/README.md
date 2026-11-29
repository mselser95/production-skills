# design-system module

Brand-neutral design tokens, a typed theme contract and React components. Tokens and theme stay framework-free; React
lives only in `packages/ui`, where it is a PEER dependency (the consuming app supplies it).

```
packages/tokens   DTCG JSON sources, alias resolver, CSS + JSON + typed TS emitters, contrast helpers
packages/theme    typed theme contract over CSS variables, light and dark themes filled from the tokens
packages/ui       React components over the theme contract (first one: Button); react and react-dom are peers
```

This module contributes PACKAGES, not a repository root. `module.json` places `packages/**` at the repository's
`packages/` (placement `root`); the root `package.json`, `pnpm-workspace.yaml` (with the version catalog),
lockfile, `tsconfig.base.json` and `.gitignore` belong to the monorepo-root module. Every third-party dependency here is
`catalog:` and the sibling is `workspace:*`; the versions live in monorepo-root's `pnpm-workspace.yaml`.
The dependency is declared in `module.json` (`requires: ["monorepo-root"]`): without the root the assembler exits 1 with
`module design-system requires module monorepo-root, which is not selected` and writes nothing.
It is no longer a standalone workspace: assemble it with monorepo-root (`--layout monorepo --module monorepo-root
--module design-system`), then in the assembled repo `pnpm install`, `pnpm -r typecheck`, `pnpm -r test`,
`pnpm -r build` (or the same per package). At the root, `make check-fast` runs each package's `typecheck`, `make test` its `test`,
`make verify` both, and the CI ts leg both, once each. Requires Node >=24 <27 and pnpm 10.34.3 (pinned there).

The root `pnpm-lock.yaml` is not shipped (it would name one scope): in a monorepo, run `make lock` at the root after assembly
(monorepo-root's README, "The lockfile"). The manifest DECLARES the three packages as units (`units`: ids `tokens`, `theme` and `ui`,
kind `package`, language `ts`), so with monorepo-root the generated `repo.yaml` lists all three and the root settings check has
no `unit-unlisted` finding.

Manifest summary: id `design-system`, declared units `tokens`, `theme` and `ui` (kind package) and `gallery` (kind app), lands at `packages/tokens`, `packages/theme`, `packages/ui` and `apps/gallery` (placement `apps/**` and `packages/**`, both `root`); this README is not placed.

## Gallery (`apps/gallery`)

What it is. A small app (unit `gallery`, kind `app`, name `@ds-scope/gallery`) that renders ONE row of ONE component per address, `/?c=<Component>&row=<row id>&dir=<ltr|rtl>`, and an index that links every (component, row). The rows are not listed in the app: a glob import takes every `packages/ui/test/rows/*.rows.tsx` at build time, so a component whose rows file is added to the package appears with no edit here. The rows files are test files; the one value they take from the package's test helpers (`declareCallbacks`, an identity function used for a compile-time check) is answered by a build plugin (`rows-support-stub.ts`), and any other helper value a rows file starts to take fails the build naming it. One move in the package would remove the plugin: put `declareCallbacks` and the `Row` types of `test/support/rendered.ts` in a module that imports no test runner and no DOM library.

What its tier proves that the package's own tests cannot. The package's tests run in a DOM emulation, which has no layout, no cascade over a built stylesheet and no real focus ring. The gallery's tier runs every row in a real layout engine, at 360, 768 and 1280 px (light) and 360 px (dark), through the same shared fixture as the web app: the overflow check, the accessibility scan and the console and request guards, on every row. On top of that, three checks written against rendered geometry and computed style, never a class name: the focus ring (keyboard focus on every interactive row shows an outline or box shadow that appears on focus, has area, and has contrast of at least 3:1 against the surface it lies on, in both schemes), right-to-left (with `dir=rtl` a switch's thumb sits toward the opposite edge of its track, the native control still lies over the track, a checkbox's or switch's label is on the end side and a field's label on the start side) and target size (the element that receives the click on every enabled button, checkbox and switch is at least 24 by 24 CSS px). Two media checks run too: forced colours (every control keeps a visible edge) and reduced motion (no row that animates still animates). Because it measures the BUILT stylesheet, it also sees what the bundler's CSS transform does to a rule.

It reuses the web app's tier: the same runner and image (`e2e/runner-image` is a byte copy), and six shared support files copied into `apps/gallery/e2e/support` (`a11y.ts`, `a11y-policy.ts`, `overflow.ts`, `guard-policy.ts`, `guard-reporter.ts`, `preflight.ts`), byte-identical to the web app's; the fixture is adapted (no fake API) and the web file's hash is pinned. `scripts/tests/ds-gallery-selftest.sh` fails when any copy differs, and with a message that tells the maintainer to port the change. Extracting the files into one shared package is a later task. Ports 4183 (the server) and 4184, 4185 (reserved: the shared pre-flight keeps them free).

How to run it (from the assembled repository's root, as a non-root user, in the runner image of `e2e/runner-image`, on a workspace installed with `pnpm install --frozen-lockfile --ignore-scripts`):

```
pnpm --dir apps/gallery run e2e:prepare   # builds the theme stylesheet the gallery imports
pnpm --dir apps/gallery run e2e           # type check, then the whole tier
pnpm --dir apps/gallery run test          # the unit tests (routes, discovery, verdict functions)
```

The suite: `bash scripts/tests/ds-gallery-selftest.sh` is hermetic (drift, discovery, manifest, policy, README, each rule proven on a mutated copy). `GALLERY_LIVE=1 bash scripts/tests/ds-gallery-selftest.sh`, inside the runner image, installs a scratch workspace of this module alone, runs the commands above, and proves the checks live: the focus indicator removed from the switch stylesheet, a logical inset replaced by a physical one, the control size token shrunk, a row made to overflow and an accessibility violation injected into a row each turn the tier red, after the same selection ran green.

Known failures. `apps/gallery/e2e/support/known-failures.ts` is the ONE list of checks the shipped components fail, each with its row and its measured reason. The spec still measures such a row and passes only while the measurement fails: when the component is fixed the test fails as STALE until the entry is deleted, so the list only shrinks. An entry for a row that does not exist fails the unit test, and the suite pins the list's size. Today it holds the two checked switch rows under right-to-left: the production build compiles the rule that mirrors the thumb (`:dir(rtl)`) into a language-tag selector, so the mirror applies only when the page names a right-to-left language, not when it says `dir=rtl`; the thumb then overshoots its track by 24 px.

Not proven. Other engines (one engine only). What a screen reader or another assistive technology says or does. Anything not in a rows file: a state the package does not list is not rendered, and a rows file is only as good as its states. The focus contrast is measured against the nearest opaque ancestor background, not against an image or a gradient. Forced colours is judged by the presence of an edge, not by the colours the system picks. The automated scan finds only part of the accessibility problems (a floor, not a verdict). Behaviour: the rows render with callbacks that do nothing, so nothing here shows that a handler runs.

## Token layers (`packages/tokens/src/json`)

| File | Layer | Content |
|---|---|---|
| `primitives.json` | 1 | palette ramps (neutral, accent, positive, negative, caution, alpha), font stacks and weights, spacing scale |
| `color.semantic.json` | 2 | `light` and `dark` roles (text, surface, border, action, feedback, overlay) that reference primitives; also declares the contrast pairings under `$extensions["contrast.pairs"]` |
| `typography.composition.json` | 3 | named text styles composed from family, size, weight, line height, tracking |
| `dimensions.json` | - | type scale, spacing aliases, radii, control heights, breakpoints 360/768/1280, z-index, motion, shadows |

DTCG shape: `$value` / `$type`, `{path.to.token}` aliases, `$type` inherited from the group.
The resolver is about 100 lines in `src/resolve.ts` and has no dependency: a cycle or a dangling alias throws `TokenError`
and fails `build`. A token tool was not adopted: it would add a large dependency tree for what the script does.

Output (`pnpm -F @ds-scope/tokens build`, into `dist/`, git-ignored): `tokens.css` (`:root` shared, light, dark, and a
`prefers-color-scheme` block that yields to an explicit `data-theme="light"`), `tokens.json`, `tokens.ts` (literal-typed).
Variable names: `--ds-<path in kebab-case>`. The reviewed CSS snapshot is `test/__snapshots__/tokens.css`; a token change
shows up as a diff there (`vitest -u` to accept after review).

## Theme contract (`packages/theme`)

Choice: a plain typed contract over CSS custom properties, not vanilla-extract.
- `contractShape` lists every key a component may use; `contract` maps each to `var(--ds-...)`. Zero runtime, no inline
  style, CSP-safe: the output is one static CSS file.
- vanilla-extract was rejected for now: it needs a bundler plugin in the test, build and Storybook pipelines (a second
  compile step for tests and a bigger install) to give what a typed object plus a test already gives. Its compile-time
  "theme misses a key" guarantee is replaced here by a test (the practices note flags that behaviour as unverified).
  Revisit if components move to `.css.ts` styling.
- Compile-time: `ContractPath extends TokenPath` is asserted, so a key that names no token fails `tsc`.
- Test-time: contract keys equal each theme's keys (missing or extra fails), every theme value equals the token value for
  its mode, every semantic colour token is in the contract, and theme sources contain no hex/rgb/hsl literal.
- Typography styles are not in the contract: consume `--ds-typography-<style>-<property>` from the tokens CSS.

## Slot

`<SCOPE>` as a literal token cannot be a pnpm dependency name, so the module uses the literal `ds-scope`
(`@ds-scope/tokens`, `@ds-scope/theme`, `@ds-scope/ui`) and `module.json` declares it as slot `SCOPE` (npm scope without `@`, e.g. `acme`). Assembly replaces the literal.

## Stubs and limits

Contrast is checked for opaque colour pairs only; translucent colours (alpha steps, scrim, shadows) are excluded by design.
Large-text pairings are supported by the schema (`kind: large`, 3:1) but none is declared yet.
