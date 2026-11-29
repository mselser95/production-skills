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

What it is. A small app (unit `gallery`, kind `app`, name `@ds-scope/gallery`) that renders ONE row of ONE component per address, `/?c=<Component>&row=<row id>&dir=<ltr|rtl>`, and an index that links every (component, row). The rows are not listed in the app: a glob import takes every `packages/ui/test/rows/*.rows.tsx` at build time, so a component whose rows file is added to the package appears with no edit here. The rows files are test files, and the package's test tree (`packages/<name>/test/`) is not browser code: its helpers pull in the unit test runner and a DOM testing library. A build plugin (`rows-support-stub.ts`) keeps all of that out of the bundle. What it does, helper by helper: `declareCallbacks` from `test/support/rendered.ts` (an identity function used for a compile-time check, the only value the shipped rows files take) is inert for rendering and is STUBBED; `test/support/form.ts` (`inputOf`, `descriptionOf`: they read a rendered element for an assertion), `test/support/a11y.ts` (`roleOf`, `expectAccessibleName`: they use the testing library and the test runner), every other value of `rendered.ts`, `test/roles.ts`, `test/css.ts`, the fixtures and sibling rows files are REFUSED. In its resolve step, any import of a file of a package's test tree from a rows file (or from another file of the test tree) other than that one stubbed module fails the build with a message naming the rows file and the import; imports from a package's `src/` (the public code) and from installed packages are allowed, and type-only imports are erased before resolution. The stubbed helper may be taken only as a named import of `declareCallbacks`, however the path is spelled (`.ts`, `.js` or no extension: the bundler resolves every import and export declaration with a source, and every `import()` with a literal source, and the plugin compares the RESOLVED id with the stub's, never the spelling). A namespace import, a default import, an export-from (they would take other members that are merely `undefined` at run time) and a dynamic `import()` of it fail the build too, from the syntax tree; an `import()` whose source is not a literal string cannot be resolved there and is not judged (the resolve step and the bundle check below still apply to what it loads). Independently of that route, the plugin inspects the module list of the built bundle and fails the build when it holds a file of a test tree (other than a rows file), the test runner, the testing library or a DOM emulation, so a leak through `src/` or through an alias is caught as well; a unit test (`test/bundle.test.ts`) builds the gallery bundle and asserts the same. One move in the package would remove the plugin: put `declareCallbacks` and the `Row` types of `test/support/rendered.ts` in a module that imports no test runner and no DOM library.

What its tier proves that the package's own tests cannot. The package's tests run in a DOM emulation, which has no layout, no cascade over a built stylesheet and no real focus ring. The gallery's tier runs every row in a real layout engine, at 360, 768 and 1280 px (light) and 360 px (dark), through the same shared fixture as the web app: the overflow check, the accessibility scan and the console and request guards, on every row. On top of that, three checks written against rendered geometry and computed style, never a class name: the focus ring (keyboard focus on every interactive row shows an outline or box shadow that appears on focus, has area, and has contrast of at least 3:1 against the surface it lies on, in both schemes; every colour the probes compare is resolved by the browser itself, so a ring written in any colour syntax counts), right-to-left (with `dir=rtl` a switch's thumb sits toward the opposite edge of its track, the native control still lies over the track, a checkbox's or switch's label is on the end side and a field's label on the start side, which includes the label of the Input rows) and target size (the element that receives the click on every enabled button, checkbox and switch is at least 24 by 24 CSS px). Two media checks run too: forced colours (the element that carries each control's shape keeps a visible border or outline: for a switch its track, found as the sibling that follows the native control by its role, for a checkbox the native control itself, for every other control the element itself; an element that is not rendered, with opacity 0, hidden or with no box, does not count, and neither does a decoration inside the control such as a thumb) and reduced motion (no row that animates still animates). Because it measures the BUILT stylesheet, it also sees what the bundler's CSS transform does to a rule.

It reuses the web app's tier: the same runner and image (`e2e/runner-image` is a byte copy), and six shared support files copied into `apps/gallery/e2e/support` (`a11y.ts`, `a11y-policy.ts`, `overflow.ts`, `guard-policy.ts`, `guard-reporter.ts`, `preflight.ts`), byte-identical to the web app's; the fixture is adapted (no fake API) and the web file's hash is pinned. `scripts/tests/ds-gallery-selftest.sh` fails when any copy differs, and with a message that tells the maintainer to port the change. Extracting the files into one shared package is a later task. Ports 4183 (the server) and 4184, 4185 (reserved: the shared pre-flight keeps them free).

How to run it (from the assembled repository's root, as a non-root user, in the runner image of `e2e/runner-image`, on a workspace installed with `pnpm install --frozen-lockfile --ignore-scripts`):

```
pnpm --dir apps/gallery run e2e:prepare   # builds the theme stylesheet the gallery imports
pnpm --dir apps/gallery run e2e           # type check, then the whole tier
pnpm --dir apps/gallery run test          # the unit tests (routes, discovery, verdict functions)
```

What design-system alone costs. A monorepo that has the design-system module and NO web module now installs, because of the gallery's `devDependencies`, the browser test runner, the accessibility scanner and the bundler (on top of the unit test runner and the view-library packages the module already had), and needs the runner image of `e2e/runner-image` to run the gallery's tier (the browsers are in that image and are never downloaded by an install). Without the image the unit tests and the type check still run; the tier does not.

The suite: `bash scripts/tests/ds-gallery-selftest.sh` is hermetic (drift, discovery, manifest, policy, README, each rule proven on a mutated copy). `GALLERY_LIVE=1 bash scripts/tests/ds-gallery-selftest.sh`, inside the runner image, installs a scratch workspace of this module alone, runs the commands above, and proves the checks live: the focus indicator removed from the switch stylesheet, a logical inset replaced by a physical one, the control size token shrunk, the native box of a checkbox shrunk, a field's label pinned to the physical left, the switch track's border removed in forced colours, a second and different problem added to a row that has a known failure, a row made to overflow, an accessibility violation injected into a row, a rows file that imports a helper of the test tree and a source file that leaks one into the bundle each turn the tier (or the build) red, after the same selection ran green; and a focus ring written in `oklch()` and one in `color-mix()` stay green, while a near-white `oklch()` ring is red for its contrast (the colour was read, not dropped).

Known failures. `apps/gallery/e2e/support/known-failures.ts` is the ONE list of checks the shipped components fail, each with its row, its measured reason, `match` (patterns for the exact problem lines it excuses, with the measured numbers in them) and, for a check that runs in several projects, `projects`. An entry excuses exactly what it names: EVERY problem the probe reports for the row must match a pattern of some entry, so a second, different failure in the same row fails the test naming it, and staleness is judged per PATTERN: a pattern that matched no problem is STALE and fails, naming it (the component was fixed, wholly or in part, or what it fails changed) until the pattern is deleted or corrected, so a partial fix cannot leave dead patterns behind and the list only shrinks. A pattern may not be broad: it must start with `^`, carry at least 16 literal characters (class escapes and metacharacters do not count) and have no `g` or `y` flag (its `lastIndex` would change the answer of a second test); `/./`, `/.*/` and `/\w+/` are refused with a message, the three shipped patterns pass. A filtered run (`-g`, one project) that does not run an entry's test is not judged in that run: staleness is judged only where the test runs, which is why the whole tier is the gate. An entry for a row that does not exist fails the unit test, and the suite pins the list's size.

The Switch finding. Today the list holds the two checked switch rows (`on`, `disabled and on`) under right-to-left. The component's stylesheet mirrors the checked thumb with the direction pseudo-class (`.thumb:dir(rtl)`); the production build lowers that pseudo-class to a list of language tags (`:is(:lang(ar), :lang(he), ...)`), so the mirrored translation applies when the page says a right-to-left LANGUAGE and not when it says `dir=rtl` (here the language is English). The checked thumb then sits 36 px right of the track centre in a 48 px track, where the mirror of left-to-right is 12 px left, so it leaves the track. The fix belongs to the component's stylesheet in `packages/ui`, not to the gallery or to a build setting (every consumer's build lowers the pseudo-class the same way): the translation must not depend on `:dir()`, for instance an attribute selector on the `dir` of an ancestor or a position set with logical properties. The gallery does not change the component; when it is fixed the two entries turn stale, and the integrator who joins the fix deletes them (they are not deleted here).

Not proven. Other engines (one engine only). What a screen reader or another assistive technology says or does. Anything not in a rows file: a state the package does not list is not rendered, and a rows file is only as good as its states. The focus contrast is measured against the nearest opaque ancestor background, not against an image or a gradient. Forced colours is judged by the presence of a border or outline on the element that carries the control's shape, not by the colours the system picks. The 24 by 24 target of a checkbox with no visible label is measured on the element that receives the click (shrinking the native box turns it red). The automated scan finds only part of the accessibility problems (a floor, not a verdict). Behaviour: the rows render with callbacks that do nothing, so nothing here shows that a handler runs.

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
