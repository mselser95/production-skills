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
| DOM for tests | jsdom 31.0.1, with `@testing-library/react` 16.3.3, `@testing-library/dom` 10.4.2, `@testing-library/user-event` 14.6.13 | no browser download; better fidelity for focus, keyboard and ARIA than happy-dom and the longer maintenance record; slower than happy-dom, which does not matter at this size. Testing Library 16 declares React 18 and 19 and `@testing-library/dom` ^10 as peers |
| Styling | one co-located `*.css` per component, `var(--ds-...)` only | the theme contract is a typed set of CSS custom properties (`contractShape`, `contract.color.text.primary === 'var(--ds-color-text-primary)'`); apps load `@ds-scope/tokens/css` and the theme CSS once |
| Elements | `Button` renders a `<button>`, `type="button"` by default | native keyboard, focus and `disabled` semantics |

Versions of the tools used to measure the package: Node 26.7.0, pnpm 10.34.3, TypeScript 7.0.2, Vitest 5.1.1.
The catalog lines a later task must ADD to `monorepo-root/pnpm-workspace.yaml` (this package does not edit that file):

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

The repository suite (`scripts/tests/ds-ui-selftest.sh`, live section) follows these steps literally, with the `Divider`
below, in a scratch copy, and requires the result to be green. Replace `Divider` by your name.

1. Create `src/components/<Name>/` (PascalCase) with three files: `<Name>.tsx`, `<Name>.css` (or `<Name>.module.css`),
   `<Name>.test.tsx`.
2. `<Name>.tsx`: start from the native element, use a named export (never `export default`), import `./<Name>.css`, name
   classes `ds-<name>` with `--modifier` suffixes, assemble them with `cx` from `src/internal/cx.ts`, extend
   `ComponentPropsWithRef<'<element>'>`; `ref` is an ordinary prop in React 19. No `any`, no `as`, no `style`, no
   `dangerouslySetInnerHTML`, no `document`/`window` at module scope.
3. `<Name>.css`: every colour, space, radius, font size and motion value is a `var(--ds-...)` the theme contract offers.
4. `<Name>.test.tsx`: line 1 is a provenance header; test with `@testing-library/react` and `@testing-library/user-event`
   only (no jsdom APIs). An interactive component's test calls `expectAccessibleName` from `test/support/a11y.ts`.
5. Add the export to `src/index.ts`: the value and its props type, from `./components/<Name>/<Name>.tsx`.
6. Run `pnpm -F @ds-scope/ui typecheck` and `pnpm -F @ds-scope/ui test`.

The worked example, one labelled block per file:

<!-- file: src/components/Divider/Divider.tsx -->
```tsx
import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import './Divider.css';

export type DividerProps = ComponentPropsWithRef<'hr'>;

export function Divider({ className, ref, ...rest }: DividerProps) {
  return <hr {...rest} ref={ref} className={cx('ds-divider', className)} />;
}
```

<!-- file: src/components/Divider/Divider.css -->
```css
.ds-divider {
  margin-block: var(--ds-space-stack-sm);
  margin-inline: 0;
  border: 0;
  border-block-start: var(--ds-border-width-thin) solid var(--ds-color-border-subtle);
}
```

<!-- file: src/components/Divider/Divider.test.tsx -->
```tsx
// provenance: candidate; ttl: 2027-06-30; subject: Divider renders a native hr with the separator role and its class contract
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { Divider } from './Divider.tsx';

describe('Divider', () => {
  it('renders a native <hr> with the separator role and the class contract', () => {
    render(<Divider className="extra" />);
    const rule = screen.getByRole('separator');
    expect(rule.tagName).toBe('HR');
    expect(rule.className).toBe('ds-divider extra');
  });
});
```

<!-- append: src/index.ts -->
```ts
export { Divider } from './components/Divider/Divider.tsx';
export type { DividerProps } from './components/Divider/Divider.tsx';
```

## The token rule and its exemptions

Every colour, space, radius, font size and motion value in `src/` comes from a token. `test/guard.test.ts` fails on:

- `raw-colour`: a hex colour, `rgb(` / `hsl(` / `oklch(` / `color-mix(` and the like, or a named colour (`red`) in CSS or in a
  TypeScript string. Exempt: the keywords `transparent`, `currentcolor`, `inherit`, `none`.
- `raw-length`: a number with `px`, `rem`, `em`, `vh`, `vw`, `ch`, `pt`, ... in CSS or in a TypeScript string. Exempt:
  `0` with any unit, and the `1px` hairline. Not lengths, so not flagged: percentages, unitless numbers (`line-height`,
  `flex`), angles (`360deg`).
- `raw-duration`: a number with `ms` or `s`. Exempt: `0s`, `0ms`.
- `unknown-token`: `var(--ds-...)` naming a variable the theme contract does not offer (a typo, or a token a component may
  not use yet). A component-private custom property starts with `--_`.

Other guard rules over `src/`: `dangerous-html` (`dangerouslySetInnerHTML`, `innerHTML`, `outerHTML`,
`insertAdjacentHTML`), `module-scope-global` (`document`, `window`, `navigator`, ... read while the module loads, so an
import is safe on a server), `default-export`, `react-fc` (`FC`, `FunctionComponent`), `any`, `type-assertion` (`as`
except `as const` and import/export renames), `non-null` (postfix `!`), `ts-directive` (`@ts-ignore`, `@ts-expect-error`,
`@ts-nocheck`), `inline-style` (a `style` prop or key), `server-directive` (`use client`, `use server`,
`react-server-dom`), `unterminated-string`.

Structure rules: `component-files` (the three files exist, PascalCase directory), `component-not-exported` (an entry in
`src/index.ts`), `export-without-test` (an export whose test file does not exist), `css-not-imported`,
`accessible-name-call` (an interactive component's test calls `expectAccessibleName`). `test/css-contract.test.ts` adds:
an interactive component has a `:focus-visible` rule drawn from `--ds-color-border-focus`, no outline is removed, an
animation is switched off under `prefers-reduced-motion`.

Limits of the guard, stated plainly: it is a recogniser of this package's text, not a parser. JSX text with an apostrophe is
reported as `unterminated-string` (write `&apos;`); a global read inside a module-level object is seen, one inside a
function body is allowed (it is lazy); `typeof window` is allowed but the next `window.` in the same statement is not.

## What is tested here, and what is not

Tested here, in jsdom (a DOM emulation, no browser): the element type and attributes, ARIA attributes, accessible name,
click and keyboard activation (Enter, Space) through `user-event`, focus order (`tab`), `disabled` and loading behaviour,
form submission, the class-name contract, the stylesheet text (focus-visible rule, token use).

A DOM emulation can NOT prove, and no test in this package claims it: layout and overflow (long labels, narrow
containers, wrapping), the real focus ring (that the outline is painted, visible against its background, not clipped),
`:focus-visible` heuristics (the browser decides whether a focus shows a ring), pointer versus keyboard modality, real
colour contrast of the painted result, reduced-motion behaviour, and anything that depends on a stylesheet being applied
(jsdom does not load the CSS: the class contract and the stylesheet text are checked separately). Those belong to the later
browser task (vitest browser mode with Playwright, plus end-to-end). The test files use only standard DOM and Testing
Library APIs so they can run there unchanged; the switch is in `vitest.config.ts` alone.

## Commands

`pnpm -F @ds-scope/ui test` (vitest run), `pnpm -F @ds-scope/ui typecheck` (`tsc -p tsconfig.json`; the package turns on
`jsx: react-jsx` and the DOM `lib`, everything else comes from the shared strict base).
