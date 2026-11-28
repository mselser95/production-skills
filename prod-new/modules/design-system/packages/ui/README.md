# @ds-scope/ui

React components over the design-system theme contract (`@ds-scope/theme`). Native elements first, plain CSS that reads only
theme custom properties, no CSS-in-JS runtime, no utility framework, no React Server Components (no `use client` /
`use server` directive anywhere, no `react-server-dom-*`).

Public surface (`src/index.ts`): `Button`, `BUTTON_VARIANTS`, `BUTTON_SIZES` and the types `ButtonProps`, `ButtonVariant`,
`ButtonSize`. No default exports.

## Decisions (public sources; checked 2026-11-28 against the registry)

| Question | Choice | Why |
|---|---|---|
| React | 19.3.1, `react` and `react-dom` are PEER dependencies and dev dependencies; `jsx: react-jsx`; `ref` is a plain prop | current stable major (react.dev/versions); 19.3.1 was published 2026-10-14, older than the workspace's `minimumReleaseAge` (10080 minutes, 7 days) |
| DOM for tests | jsdom 31.0.1, with `@testing-library/react` 16.3.3, `@testing-library/dom` 10.4.2, `@testing-library/user-event` 14.6.13 | no browser download; better fidelity for focus, keyboard and ARIA than the lighter DOM emulations; slower than they are, which does not matter at this size. Testing Library 16 declares React 18 and 19 and `@testing-library/dom` ^10 as peers |
| Styling | one co-located `*.css` per component, `var(--ds-...)` only | the theme contract is a typed set of CSS custom properties (`contractShape`, `contract.color.text.primary === 'var(--ds-color-text-primary)'`); apps load `@ds-scope/tokens/css` and the theme CSS once |
| Elements | `Button` renders a `<button>`, `type="button"` by default | native keyboard, focus and `disabled` semantics |

Versions of the tools used to measure the package: Node 26.7.0, pnpm 10.34.3, TypeScript 7.0.2, Vitest 5.1.1.
The `catalog:` entries in this package's `package.json` resolve through the catalog lines below. They live in the monorepo root's
workspace file (`monorepo-root/pnpm-workspace.yaml`); this package does not edit that file, and the suite
(`scripts/tests/ds-ui-selftest.sh`) compares this block with it line by line:

<!-- catalog-block -->
```
  "@testing-library/dom": 10.4.2
  "@testing-library/react": 16.3.3
  "@testing-library/user-event": 14.6.13
  "@types/react": 19.3.0
  "@types/react-dom": 19.3.0
  jsdom: 31.0.1
  react: 19.3.1
  react-dom: 19.3.1
```

`jsdom` 31 needs Node ^22.22.2, ^24.15.0 or >=26; the workspace range is `>=24 <27`, so Node 24 below 24.15 will not install it.

## Button

Variants and sizes are exactly what the theme contract can express: `primary`, `secondary`, `destructive` (one per
`color.action.<name>`) and `sm`, `md`, `lg`, `xl` (one per `controlHeight.<name>`). There is no `ghost` variant because
the tokens carry no colours for one; a test fails if a variant appears without a contract group.

- `disabled` is the native attribute: not focusable, no click, no submit.
- `loading` keeps the button focusable and sets `aria-busy="true"` and `aria-disabled="true"`, and does not set `disabled`.
  Why: the WAI-ARIA Authoring Practices ("Focusability of disabled controls", keyboard interface practices) advise keeping
  a control that is only temporarily unavailable in the tab order so a keyboard or screen-reader user does not lose their
  place; a native `disabled` button drops out of the tab order. The handler therefore swallows the click and calls
  `preventDefault()` so a `type="submit"` button does not submit. (Cited from the practices as known; not re-fetched.)
- `leadingIcon` / `trailingIcon` are decorative (`aria-hidden`); the accessible name comes from the children, or from
  `aria-label` for an icon-only button.
- Focus ring: `.ds-button:focus-visible` draws an outline from `--ds-color-border-focus`.

## Adding a component

The repository suite (`scripts/tests/ds-ui-selftest.sh`, live section) follows these six steps literally, with the `Divider`
below, in a scratch copy, and requires the result to be green. Every step is tagged with how it is checked, the suite
fails when the README's numbered steps and the steps the walk-through performs are not the same set, and it proves the walk
bites by breaking a block. Replace `Divider` by your name.

1. `src/components/<Name>/<Name>.tsx` (PascalCase directory): start from the native element, use a named export (never
   `export default`), import `./<Name>.css`, name classes `ds-<name>` with `--modifier` suffixes, assemble them with `cx`
   from `src/internal/cx.ts`, extend `ComponentPropsWithRef<'<element>'>`; `ref` is an ordinary prop in React 19. No `any`,
   no `as`, no `style`, no `dangerouslySetInnerHTML`, no `document`/`window` at module scope. A state the component owns
   (`aria-busy`, `aria-disabled`, `type`) goes AFTER `{...rest}`, so a caller prop cannot override it. *Checked by:
   `test/guard.test.ts`, `tsc`.*
2. `src/components/<Name>/<Name>.css` (or `<Name>.module.css`): every colour, space, radius, font size, weight, line height,
   z-index and motion value is a `var(--ds-...)` the theme contract offers (see the token rule below). An interactive
   component draws `:focus-visible` from `--ds-color-border-focus`; every `animation` / `transition` has an off-switch for
   the same selector under `@media (prefers-reduced-motion: reduce)`. *Checked by: `test/guard.test.ts`,
   `test/css-contract.test.ts`.*
3. `src/components/<Name>/<Name>.test.tsx`: line 1 is a provenance header; test with `@testing-library/react` and
   `@testing-library/user-event` only (no jsdom APIs). The import form that passes both vitest and `tsc` under `nodenext`
   is the NAMED export, `import { userEvent } from '@testing-library/user-event';` then `const user = userEvent.setup();`.
   The default import (`import userEvent from ...`) is refused by `tsc` with TS2339. An interactive component's test calls
   `expectAccessibleName` from `test/support/a11y.ts`. *Checked by: `test/guard.test.ts`, `tsc`, `vitest`.*
4. `test/rows/<Name>.rows.tsx`: export `rows`, one `Row` (`test/support/rendered.ts`) per interesting state of the
   component (default, each variant, disabled, loading, icon-only ...). Pass a spy for every callback the component takes;
   a state whose attributes the component owns declares `locked` and an `opposed` render where the caller passes the
   opposite. `test/rendered.test.tsx` renders every row and fails on a positive `tabindex`, an autofocus, an `<img>` with no
   `alt`, an interactive element with an empty accessible name, a callback that fires from a click on a non-interactive
   element, and a locked attribute that a caller prop overrides. A component exported from the index with no row is red.
   *Checked by: `test/rendered.test.tsx`.*
5. Add the export to `src/index.ts`: the value and its props type, from `./components/<Name>/<Name>.tsx`. *Checked by:
   `test/guard.test.ts` (`component-not-exported`, `export-without-test`) and the row coverage of step 4.*
6. Run `pnpm -F @ds-scope/ui typecheck` and `pnpm -F @ds-scope/ui test`. *Checked by: the walk-through runs both.*

The worked example, one labelled block per file (the label names the step it performs):

<!-- file: src/components/Divider/Divider.tsx step: 1 -->
```tsx
import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import './Divider.css';

export type DividerProps = ComponentPropsWithRef<'hr'>;

export function Divider({ className, ref, ...rest }: DividerProps) {
  return <hr {...rest} ref={ref} className={cx('ds-divider', className)} />;
}
```

<!-- file: src/components/Divider/Divider.css step: 2 -->
```css
.ds-divider {
  margin-block: var(--ds-space-stack-sm);
  margin-inline: 0;
  border: 0;
  border-block-start: var(--ds-border-width-thin) solid var(--ds-color-border-subtle);
}
```

<!-- file: src/components/Divider/Divider.test.tsx step: 3 -->
```tsx
// provenance: candidate; ttl: 2027-06-30; subject: Divider renders a native hr with the separator role and its class contract
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { Divider } from './Divider.tsx';

describe('Divider', () => {
  it('renders a native <hr> with the separator role and the class contract', () => {
    render(<Divider className="extra" />);
    const rule = screen.getByRole('separator');
    expect(rule.tagName).toBe('HR');
    expect(rule.className).toBe('ds-divider extra');
  });

  it('is not interactive: a click leaves it as it was', async () => {
    const user = userEvent.setup();
    render(<Divider />);
    const rule = screen.getByRole('separator');
    await user.click(rule);
    expect(rule.className).toBe('ds-divider');
  });
});
```

<!-- file: test/rows/Divider.rows.tsx step: 4 -->
```tsx
import { Divider } from '../../src/index.ts';
import type { Row } from '../support/rendered.ts';

export const rows: readonly Row[] = [
  { component: 'Divider', state: 'default', render: () => <Divider /> },
  { component: 'Divider', state: 'with a caller class', render: () => <Divider className="extra" /> },
];
```

<!-- append: src/index.ts step: 5 -->
```ts
export { Divider } from './components/Divider/Divider.tsx';
export type { DividerProps } from './components/Divider/Divider.tsx';
```

## The token rule: an allow-list per declaration

Every colour, space, radius, font size, weight, line height, z-index and motion value in `src/` comes from a token. A
declaration's value is made ONLY of:

- `var(--ds-<token>)` for a token the theme contract offers (or a component-private `var(--_name)`), never with a fallback
  argument: `var(--ds-space-inset-sm, 1px)` is `raw-value`;
- the structural keywords in the `KEYWORDS` table of `test/css.ts` (display, alignment, border style, cursor ...; there is no
  colour name in it) and the colour keywords `transparent`, `currentcolor`, `inherit`;
- the functions `calc`, `min`, `max`, `clamp` and the transform family (`rotate`, `scale`, `translate`, `skew`, `inset`),
  whose arguments obey the same rule;
- numbers only where the per-property tables of `test/css.ts` allow them (below).

Anything else is a finding, so ANY unknown identifier is one (`lightgray`, `rebeccapurple`, a system colour, `system-ui`),
and so are `!important`, `url(`, `env(`, `color-mix(`, a colour function, a custom property that does not start with `--_`.
`test/guard.test.ts` reports:

- `raw-colour`: a hex colour, `rgb(` / `hsl(` / `oklch(` / `color-mix(` and the like, or an identifier that is not a keyword
  in a colour-bearing property (a named colour), in CSS or in a TypeScript string. Exempt: `transparent`, `currentcolor`,
  `inherit`, `none`.
- `raw-length`: a number with `px`, `rem`, `em`, `vh`, `vw`, `ch`, `pt`, ... in CSS (also in an `@media` query: a breakpoint
  is a token or nothing) or in a TypeScript string. Exempt: `0` with any unit; `1px` only on the sizes and margins of the
  visually-hidden idiom (`width`, `height`, `inline-size`, `block-size`, their `min-`/`max-` forms, `margin*`), never on a
  border or an outline: those use `--ds-border-width-thin`. Percentages, angles (`360deg`) and `fr` are not lengths.
- `raw-duration`: a number with `ms` or `s`. Exempt: `0s`, `0ms`.
- `raw-number`: a bare non-zero number where it is a design value. Allowed only on `flex`, `flex-grow`, `flex-shrink`,
  `order`, `opacity`, `animation-iteration-count`, `aspect-ratio`, `column-count`, `tab-size`, `orphans`, `widows`,
  `line-clamp` and the opacity of `fill`/`stroke`, and as the factor of `*` or `/` inside `calc()`/`min()`/`max()`/
  `clamp()`, and inside `scale()`. NEVER `z-index`, `font-weight` or `line-height`: the contract has tokens for them.
  `opacity` is allowed because the contract has no opacity token.
- `raw-value`: any other identifier, a `var()` fallback, a function outside the list, a string outside `content`/`quotes`,
  an at-rule other than `@media`, `@keyframes`, `@layer`, `@starting-style`.
- `important`: `!important`.
- `unknown-token`: `var(--ds-...)` naming a variable the theme contract does not offer (a typo, or a token a component may
  not use yet), or a custom property declared without the `--_` prefix.

Values that reach a style or a presentational attribute from TypeScript obey the same grammar: the `fill`, `stroke`,
`stop-color`, `flood-color`, `lighting-color`, `color` and `bgColor` attributes of a JSX element (`<path fill="red" />` is a
finding; `currentColor`, `none`, `url(#id)` and a `var(--ds-...)` are not) and any string or template chunk that reads as a
CSS declaration (`` `color: red` ``). `style` itself stays refused.

Other guard rules over `src/`: `dangerous-html` (`dangerouslySetInnerHTML`, `innerHTML`, `outerHTML`,
`insertAdjacentHTML`), `module-scope-global` (`document`, `window`, `navigator`, ... read while the module loads, so an
import is safe on a server), `default-export`, `react-fc` (`FC`, `FunctionComponent`), `any`, `type-assertion` (`as`
except `as const` and import/export renames), `non-null` (postfix `!`), `ts-directive` (`@ts-ignore`, `@ts-expect-error`,
`@ts-nocheck`), `inline-style` (a `style` prop or key), `server-directive` (`use client`, `use server`,
`react-server-dom`), `unterminated-string`.

Structure rules: `component-files` (the three files exist, PascalCase directory), `component-not-exported` (an entry in
`src/index.ts`), `export-without-test` (an export whose test file does not exist), `css-not-imported`,
`accessible-name-call` (an interactive component's test calls `expectAccessibleName`). `test/css-contract.test.ts` adds,
over parsed declarations (a last declaration without `;` counts): an interactive component has a `:focus-visible` rule
drawn from `--ds-color-border-focus`; any `outline`, `outline-style` or `outline-width` that removes the outline (`none`,
`0`, `0px`, with or without `!important`) needs, in the same rule, a visible outline or a focus-token `box-shadow`; any
`animation*` or `transition*` property, longhands included, needs a `@media (prefers-reduced-motion: reduce)` block that
turns that same family off (`none` or a zero duration) for the SAME selector (a declaration inside
`(prefers-reduced-motion: no-preference)` is already conditional).

Limits of the guard, stated plainly: for TypeScript it is a recogniser of this package's text, not a parser; for CSS it is a
small declaration parser (rules, nesting, at-rules), not a CSS engine, and it knows nothing about selectors beyond their text.
JSX text with an apostrophe is
reported as `unterminated-string` (write `&apos;`); a global read inside a module-level object is seen, one inside a
function body is allowed (it is lazy); `typeof window` is allowed but the next `window.` in the same statement is not. The
rendered-tree checks (step 4) are the second line: they look at what the component produced, not at its text.

## When the contract has no token for what you need

Never write the literal. The answer is to add the token to the theme contract first, then use it. Examples the contract
cannot express today: a breakpoint (`@media (min-width: 40em)` is `raw-length`), a width or height beyond `controlHeight`, a
mixed colour (`color-mix(...)` is `raw-colour`), a hairline that is not a border, an opacity step (a bare number on
`opacity` is allowed because there is no token, but a named step is better). To add one: put the value in
`packages/tokens/src/json/dimensions.json` (or the colour source), add its key to `contractShape` in
`packages/theme/src/contract.ts`, and fill it in every theme under `packages/theme/src/themes/`. The test that asks for it
is `packages/theme/test/theme.test.ts` ("contract and themes have exactly the same key set", "every semantic colour token
is part of the contract"): it is red until the key exists in the contract and in each theme. Only then does
`var(--ds-<new-token>)` pass `unknown-token` here.

## What is tested here, and what is not

Tested here, in jsdom (a DOM emulation, no browser): the element type and attributes, ARIA attributes, accessible name,
click and keyboard activation (Enter, Space) through `user-event`, focus order (`tab`), `disabled` and loading behaviour,
form submission, the class-name contract, the stylesheet text (focus-visible rule, token use), and, for every exported
component in every row state, the rendered tree (no positive `tabindex`, no autofocus, an `alt` on every image, a name on
every control, no handler on a non-interactive element, own attributes that caller props cannot override).

A DOM emulation can NOT prove, and no test in this package claims it: layout and overflow (long labels, narrow
containers, wrapping), the real focus ring (that the outline is painted, visible against its background, not clipped),
`:focus-visible` heuristics (the browser decides whether a focus shows a ring), pointer versus keyboard modality, real
colour contrast of the painted result, reduced-motion behaviour, and anything that depends on a stylesheet being applied
(jsdom does not load the CSS: the class contract and the stylesheet text are checked separately). Those belong to the browser
test tier, a later task, together with end-to-end tests. The test files use only standard DOM and Testing
Library APIs so they can run there unchanged; the switch is in `vitest.config.ts` alone.

## Commands

`pnpm -F @ds-scope/ui test` (vitest run), `pnpm -F @ds-scope/ui typecheck` (`tsc -p tsconfig.json`; the package turns on
`jsx: react-jsx` and the DOM `lib`, everything else comes from the shared strict base).
