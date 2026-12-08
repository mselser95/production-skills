# @ds-scope/ui

React components over the design-system theme contract (`@ds-scope/theme`). Native elements first, plain CSS that reads only
theme custom properties, no CSS-in-JS runtime, no utility framework, no React Server Components (no `use client` /
`use server` directive anywhere, no `react-server-dom-*`).

Public surface (`src/index.ts`): `Button`, `BUTTON_VARIANTS`, `BUTTON_SIZES`, `Checkbox`, `Input`, `INPUT_TYPES`, `Switch` and the types `DistributiveOmit`, `NameContent`,
`ButtonProps`, `ButtonVariant`, `ButtonSize`, `CheckboxProps`, `InputProps`, `InputType`, `SwitchProps`. Also `Textarea`, `TEXTAREA_DEFAULT_ROWS` and its type `TextareaProps`, `IconButton`, `Badge`, `BADGE_TONES`, `Card`, `CARD_HEADING_LEVELS`, `Callout`, `CALLOUT_TONES`, `CALLOUT_ROLES` and the types `IconButtonProps`, `NamedByAttribute`, `BadgeProps`, `BadgeTone`, `CardProps`, `CardHeadingLevel`, `CalloutProps`, `CalloutTone`, `CalloutRole`. Also `Skeleton`, `SKELETON_SHAPES`, `Pagination`, `paginationWindow`, `EmptyState`, `EMPTY_STATE_HEADING_LEVELS` and the types `SkeletonProps`, `SkeletonShape`, `PaginationProps`, `PaginationItem`, `EmptyStateProps`, `EmptyStateHeadingLevel`. Also `Progress`, `PROGRESS_DEFAULT_MAX`, `AppBar`, `APP_BAR_HEADING_LEVELS`, `APP_BAR_POSITIONS`, `DataTable`, `DATA_TABLE_ALIGNS`, `DATA_TABLE_SORT_DIRECTIONS`, `Tabs`, `TABS_ORIENTATIONS`, `TABS_ACTIVATIONS`, `Menu` and the types `ProgressProps`, `AppBarProps`, `AppBarHeadingLevel`, `AppBarPosition`, `DataTableProps`, `DataTableColumn`, `DataTableSort`, `DataTableSortDirection`, `DataTableSortValue`, `DataTableAlign`, `TabsProps`, `TabItem`, `TabsOrientation`, `TabsActivation`, `MenuProps`, `MenuItem`. Also `Num`, `NUM_FORMATS`, `NUM_NOTATIONS`, `NUM_SIGN_DISPLAYS`, `Divider`, `DIVIDER_ORIENTATIONS`, `DIVIDER_SPACINGS` and the types `NumProps`, `NumFormat`, `NumNotation`, `NumSignDisplay`, `DividerProps`, `DividerOrientation`, `DividerSpacing`. Also `RadioGroup`, `Radio`, `RADIO_GROUP_ORIENTATIONS` and the types `RadioGroupProps`, `RadioProps`, `RadioGroupOrientation`. Also `Select` and its type `SelectProps`. Also `Link`, `LINK_VARIANTS` and the types `LinkProps`, `LinkVariant`. No default exports.

Stylesheets for a non-React consumer: each component's own stylesheet is exported as `@ds-scope/ui/css/<Name>` (for example `@ds-scope/ui/css/Button`, the file `src/components/Button/Button.css`), next to the theme's `@ds-scope/theme/css`. The class names (`ds-button`, `ds-button--primary`, ...) and the custom properties are the contract; a framework other than React writes its own markup against them (`web-vue` does). The `.` entry is unchanged.

## Decisions (public sources; checked 2026-11-28 against the registry)

| Question | Choice | Why |
|---|---|---|
| React | 19.3.1, `react` and `react-dom` are PEER dependencies and dev dependencies; `jsx: react-jsx`; `ref` is a plain prop | current stable major (react.dev/versions); 19.3.1 was published 2026-10-14, older than the workspace's `minimumReleaseAge` (10080 minutes, 7 days) |
| DOM for tests | jsdom 31.0.1, with `@testing-library/react` 16.3.3, `@testing-library/dom` 10.4.2, `@testing-library/user-event` 14.6.13 | no browser download; better fidelity for focus, keyboard and ARIA than the lighter DOM emulations; slower than they are, which does not matter at this size. Testing Library 16 declares React 18 and 19 and `@testing-library/dom` ^10 as peers |
| Styling | one co-located `*.css` per component, `var(--ds-...)` only | the theme contract is a typed set of CSS custom properties (`contractShape`, `contract.color.text.primary === 'var(--ds-color-text-primary)'`); apps load `@ds-scope/tokens/css` and the theme CSS once |
| Elements | `Button` renders a `<button>`, `type="button"` by default | native keyboard, focus and `disabled` semantics |
| Form controls | `Input` renders `<input type="text">`, `Checkbox` `<input type="checkbox">`, `Switch` `<input type="checkbox" role="switch">`, each with a native `<label>` | native focus, keyboard, form submission and label click target; the state is the element's own (see `Switch` for why it is not a button) |
| Content components | `IconButton` renders `Button` (not a copy of it), `Badge` a `<span>`, `Card` an `<article>` or a `<div>`, `Callout` a `<div>` | native elements first; the one decision a reader cannot see in the markup, the live-region role of `Callout`, is a prop with a default of none (see its section) |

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
  `aria-label` for an icon-only button. The component owns the size of the REPLACED content, not of the slot: an `svg` or an `img` that is a direct
  child of `.ds-button__icon` is a square from the space scale (24 px at `md` and above, 16 at `sm`, `object-fit: contain`), so a graphic with no
  `width` and `height` (an inline `svg` is 300 by 150 by default) or a large image does not set the size of the button. The slot sets no width or height of its
  own, only a minimum equal to the spinner's size (the spinner replaces the icon while loading and must not stick out), so a text glyph keeps its own
  width above that minimum.
- One rule for `loading`: the button does not change size when it starts loading. The spinner takes the place of the icon: the leading one, or,
  with no label and no leading icon, the trailing one (an icon-only button). It is drawn over that slot, which keeps its size (the icon stays in it,
  hidden). A button with no icon to take over (a label alone) gets the spinner beside the label and is wider while it loads: it has no slot to reuse,
  and reserving room when idle would change every button's idle size. A caller who needs a fixed width gives the button one.
- Focus ring: `.ds-button:focus-visible` draws an outline from `--ds-color-border-focus`.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `variant` | `'primary' \| 'secondary' \| 'destructive'` (`ButtonVariant`, listed in `BUTTON_VARIANTS`) | `primary` | one `color.action.<name>` group of the theme contract each; there is no `ghost` |
| `size` | `'sm' \| 'md' \| 'lg' \| 'xl'` (`ButtonSize`, listed in `BUTTON_SIZES`) | `md` | one `controlHeight.<name>` each |
| `loading` | `boolean` | `false` | busy: sets `aria-busy` and `aria-disabled` (both are the component's while loading), keeps the button focusable, swallows `onClick` and prevents the form submit |
| `leadingIcon`, `trailingIcon` | `ReactNode` | none | decorative: wrapped in an `aria-hidden` element, before and after the label; never part of the name |
| `type` | `'button' \| 'submit' \| 'reset'` | `button` | a default, not a lock: a caller passes `submit` or `reset` (the one attribute `test/rows/Button.rows.tsx` declares overridable) |
| `children` | `ReactNode` | none | the label, wrapped in `ds-button__label`, and the accessible name; with none, the name must come from `aria-label` or `aria-labelledby` (the types do not require it: use `IconButton`, which does) |
| `onClick`, `className`, `ref`, native `button` attributes | as on a `button` | none | `className` is joined after the `ds-button` classes; `ref` reaches the `<button>`; `onClick` is not called while `loading` |

- **States covered**: default with every callback a caller can pass (`onClick`, `onMouseDown`, `onPointerDown`, `onKeyDown`), secondary and small,
  destructive and extra large, disabled, loading, icon only named by `aria-label`, icon only while loading, leading and trailing icons, leading and trailing icons while loading, `type="submit"` inside a
  form next to plain text (`test/rows/Button.rows.tsx`); and, in `Button.test.tsx`, a ref (object and callback), caller attributes, and the class contract.
- **Accessibility**: a native `<button>`, so Enter and Space activate it (each fires `onClick` once) and the focus order is the browser's. The name
  comes from the children, or from `aria-label` for an icon-only button, and the spinner and the icons are `aria-hidden`, so the name is the
  same while loading. `disabled` is the native attribute: not focusable, no click, no submit. `loading` is not `disabled`: the button stays in the tab
  order (`aria-disabled`, `aria-busy`), so a keyboard user does not lose their place, and it neither fires `onClick` nor submits a form. The focus ring is drawn from `--ds-color-border-focus`.
- **Not checked here**: a name that is empty at run time (an icon-only `Button` with no `aria-label` compiles: only `IconButton` requires the name);
  how each screen reader announces `aria-busy` (jsdom announces nothing; the tests check the attribute); contrast of each variant's text on its fill; forced-colours rendering; the spinner's
  animation and the real focus ring (the stylesheet text is checked, not the pixels); target size in a browser.

## Link

A native `<a href>`, styled: the control for a DESTINATION, an address or a place in the page. It is a link and nothing else.

- **Not a button.** A "link" that runs an action (opens a dialog, submits, toggles, deletes) is a `Button`: the link role announces
  navigation, and a user of assistive technology expects to land somewhere when they follow one. `Button` has the role, the Space
  key and the states of an action. `href` is REQUIRED by the type: an anchor without it is not a link (see Element below). There is no
  `role` prop and it is dropped at run time (so is `dangerouslySetInnerHTML`, in any case of the key, and the type refuses it: the link draws its own children), and there is no link that works through `onClick` alone.
- **Element.** The HTML standard defines an `a` element with an `href` as a hyperlink and one without it as a placeholder for where a
  link might have been; HTML-AAM maps the first to the `link` role and the second to `generic`, which is not focusable; WAI-ARIA defines
  the `link` role. So the element is the role, and the component writes none.
- **`javascript:` is refused at run time.** A design system is the one place this rule can be enforced once. The scheme is read the way
  the URL standard's parser reads it (leading controls and spaces dropped, tabs and newlines removed, case ignored), so `JaVa\nScRiPt:`
  is caught. The component then writes NO `href` and drops the `tabIndex` and every click, pointer and key-press handler the caller passed
  (`onClick`, `onKeyDown`, `onPointerUp` and the others, capture variants too), so the anchor is a placeholder that is not focusable and
  not clickable, drawn as plain text (every rule of the stylesheet is on `:any-link`). It does not throw: a value from a content system or a query string must not take the
  whole page down, and a link that does nothing is the smaller failure. The cost: a refused link is silent, and a developer sees plain
  text where they expected a link (the last row of `test/rows/Link.rows.tsx` shows it). Other schemes (`data:`, `vbscript:`) are not
  refused here (a scheme allow-list is a separate decision): a caller that renders addresses it does not control validates them before it
  passes them. `blob:` is not refused either.
- **Owned attributes, in every spelling.** `href`, `target`, `rel` and `role` (and `aria-label` and `aria-labelledby`, which carry the
  new-window words) are the component's. A prop that is the same attribute in another case (`HREF`, `Href`, `xlinkHref`, `xlink:href`,
  `TARGET`, `Rel`) is dropped before the props are spread: the DOM treats attribute names without regard to ASCII case, so such a prop
  would set a second `href` on the client and, in server markup, a duplicate that the HTML parser reads first or second depending on the
  order. The checked `href` is the only address that can reach the page.
- **Not told from the text by colour alone** (WCAG 1.4.1 Use of Color; failure F73 is a link told from its text by colour only, G183 is the
  cue that fixes it). An `inline` link, the default, is always underlined. A `standalone` link, one that is not inside a sentence (a
  navigation list, a footer), has no underline at rest outside forced colours and gains it on hover AND on keyboard focus; in forced
  colours (`@media (forced-colors: active)`, an enhancement: no new floor row) it is underlined at rest too, because the system link colour is then the only
  cue. There is no prop that removes the underline from an inline link. The hover underline is also thicker; that is an enhancement (the browser-floor table says what is
  lost without it). **Never use `standalone` inside a sentence.** There the link is told from the words around it by colour alone, which is
  what failure F73 describes, and its colour is far from the contrast with the surrounding text that technique G183 asks for. The component
  cannot know where it is placed, and a development-time check for it was considered and left out: a navigation row or a footer with
  separators ("Terms · Privacy") holds text beside its links legitimately, so a check on the text around the anchor would report correct
  uses. Use `inline` in text, `standalone` for a link that stands apart.
- **Visited is not styled.** Only colour may be changed for `:visited` (the browser limits the properties so a page cannot read the
  history), and the theme contract has `text.link` and `text.linkHover` and NO visited colour. By the rule of "When the contract has no
  token for what you need" a literal is never written, and adding a token is a theme decision, so a visited link looks like an unvisited
  one: one colour rule covers both.
- **New window.** `target="_blank"` is the caller's choice and never a default. When it is set the component writes
  `rel="noopener noreferrer"` merged into the caller's own `rel` tokens (`rel="author"` becomes `author noopener noreferrer`; nothing is
  duplicated or dropped). The HTML standard notes that `target="_blank"` implies `noopener`; both tokens are written anyway so the intent
  is in the markup. Opening a window without warning is a known failure (WCAG technique G201, advance warning; related to 3.2.5 Change on
  Request), so the type REQUIRES the words: `newWindowLabel` is a required `string` exactly when `target` is `"_blank"` (a union), and
  refused otherwise. It is appended to the accessible name as visually hidden text; when the caller names the link with `aria-label` or
  `aria-labelledby`, which replace the content, the words are added to that name too. The words are the caller's, in the caller's language.
  With `target="_blank"` and no usable words (a type bypass: an empty string), the link opens in the SAME window: never a new window
  without a warning. Only `_self`, `_parent`, `_top` and `_blank` are accepted. A `target` is read the way the HTML standard reads it (ASCII
  whitespace trimmed, ASCII case ignored) and the NORMALISED keyword is what is written, so `"_BLANK"` and `" _blank"` are `_blank` (with the
  words and the `rel`). Any other value, a named browsing context included, is treated as absent: a named context opens a window just the
  same, so the link opens in the same context instead.
- **Name.** From the text (WCAG 2.4.4 Link Purpose, in context; 4.1.2 Name, Role, Value). An icon-only link is named by `aria-label` or
  `aria-labelledby`. What is refused, and by what: the TYPE (`Named`, shared with `Checkbox`, `Switch` and `Radio`; `IconButton` has the
  attribute half) refuses a control WRITTEN with no content and no name, and a value that is visibly absent or empty: children that are `null`,
  `undefined` or a boolean (a caller holding a `string | undefined` must handle the absent case to compile), and an `aria-label` or
  `aria-labelledby` that is the empty literal. The type cannot refuse a `string` that turns out empty at run time (a title from a content
  system), nor children that are the empty literal. For that case the component renders what it was given and, in development
  (`process.env.NODE_ENV` is not `production`), reports ONCE per mounted instance with `console.error`, naming the component and what is
  missing (once under `StrictMode` too: a flag kept in a ref survives its simulated unmount and remount of the effects); it never throws. A server render does not report. A link with no children gets the modifier `ds-link--icon-only`: a box of its own
  at least as large as the target-size minimum on each side (a flex box, border included, so a graphic of any size is centred in it), with a
  thin border in a transparent colour, invisible in normal mode and repainted in a system colour in forced colours, so the control has an edge
  there. Text links get no such border. The icons are decorative and hidden from assistive technology. The package ships no icon set and draws no icon of its own.
- **Focus ring** (2.4.7 Focus Visible): an `outline` from `--ds-color-border-focus`, which follows each line of a link that wraps and is
  not cut by the line box (an ancestor with `overflow` other than `visible` can still clip it).
- **Target size** (2.5.8 Target Size Minimum). The criterion has an exception, "Inline": a target that sits in a sentence or in a block of text
  is exempt. An `inline` link therefore has NO box of its own: no padding, no minimum size, nothing that changes the line it sits in (an
  earlier block padding made its box taller than ordinary text and let neighbouring links overlap). It relies on the inline exception, which
  holds only for a link that draws text inside a block with other drawn text. What a caller must not do: use the `inline` variant alone in
  a block, for example as a navigation item; that link is not exempt, and `standalone` is the variant for it. A `standalone` link is
  inline-block and not exempt, so it meets the minimum by itself (block padding and a minimum inline size from the space scale), and so does
  an icon-only link in either variant (see Name). An icon-only link inside a sentence is that box, aligned to the middle of the line, so it can make its line slightly taller than the surrounding text's line height. The gallery's size check measures EVERY enabled `a[href]` of a row at 24 by 24 CSS pixels
  and applies the exception the same way (an inline link that draws text inside a block with other drawn text is exempt down to a floor of 12
  CSS pixels).
- **Wrapping.** `overflow-wrap: anywhere`: a long unbroken label (an address) wraps inside its container instead of leaving it.
- **Direction.** Logical properties only; the icons sit at the inline start and end and mirror with the page.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `href` | `string` | none, required | where the link goes; `javascript:` is refused at run time (no `href` is written) |
| `variant` | `'inline' \| 'standalone'` (`LinkVariant`, listed in `LINK_VARIANTS`) | `inline` | `inline` is always underlined; `standalone` is underlined on hover and focus only |
| `target` | `'_self' \| '_parent' \| '_top'`, or `'_blank'` with `newWindowLabel` | none | `_blank` makes `newWindowLabel` required and adds `rel="noopener noreferrer"` |
| `newWindowLabel` | `string`, required with `target="_blank"`, refused without | none | the words that warn of a new window: part of the accessible name, not drawn |
| `rel` | `string` | none | the caller's tokens; with `target="_blank"` `noopener` and `noreferrer` are added to them |
| `leadingIcon`, `trailingIcon` | `ReactNode` | none | decorative: wrapped in an `aria-hidden` element before and after the text; never part of the name |
| `children` | `ReactNode` | none | the text, and the accessible name; with none, the name must come from `aria-label` or `aria-labelledby` (the types require one of the three, and refuse `null`, `undefined`, a boolean and an empty `aria-label` literal; see Name) |
| `className`, `ref`, native `a` attributes | as on an `a` | none | `className` is joined after the `ds-link` classes; `ref` reaches the `<a>`; `role` is not accepted |

- **States covered**: inline in a paragraph (with a click callback), standalone, standalone in a list, opens a new window with its words and a
  `rel` of the caller's, standalone with leading and trailing icons, icon only named by `aria-label`, icon only inline in a sentence, icon only that
  opens a new window, a long unbroken label inline (after a word) and standalone in a narrow container, right-to-left text with an icon and a new window, a `javascript:` URL
  refused (`test/rows/Link.rows.tsx`); and, in `Link.test.tsx`, the element and its name, activation by Enter, the `rel` merge, the
  new-window words in the name (to the space), the `javascript:` cases, the owned attributes in every case, the `target` keywords, the
  run-time report of a missing name, the owned role, a ref and the class contract.
- **Accessibility**: a real anchor with an `href`, so the link role, Enter activation, the focus order and "open in a new tab" are the
  browser's. The name is the text plus, for a new window, the words that say so. Inline links are underlined; the ring is drawn from
  `--ds-color-border-focus`. Sources: the HTML standard (the `a` element, link types), HTML-AAM, the WAI-ARIA `link` role, WCAG 1.4.1,
  1.4.11, 2.4.4, 2.4.7, 2.5.8 and 3.2.5, techniques F73, G183 and G201.
- **Security note**: a link that opens a new window never hands the new page a way back to the opener (`noopener`) and sends no referrer
  (`noreferrer`); a `javascript:` URL is never written as an `href`. The package does not validate any other address: an `href` from an
  untrusted source is checked by the caller.
- **What is not here**: (1) A router. The package depends on none. A caller that uses a client-side router keeps the real `href` on the
  `Link` and passes an `onClick` that, for a plain primary-button click (no modifier key, no `target`, not already prevented), calls
  `preventDefault()` and the router's navigate function with the same address; every other click (a new tab, a copied address, a click with
  no script) stays the browser's, which is why the `href` stays real. (2) A disabled link: a link has no disabled state, and
  `aria-disabled` on an anchor with an `href` still navigates, so none is faked; render the text without a link, or, for an action that is
  unavailable, a disabled `Button`. (3) A button-like link: there is no `as` or `asChild`, and `Button` renders only a `<button>`; a
  navigation drawn as a button is a separate decision, and the answer today is a `standalone` `Link`. (4) A named browsing context as
  `target`. (5) A link-type list beyond `noopener` and `noreferrer`: the caller's `rel` passes through.
- **Not checked here**: how each screen reader announces the new-window words or the link; the contrast of the link colour against its
  surface; that a link's text makes sense out of context (2.4.4 asks for it, an automated scan cannot decide it); the real focus ring and
  underline (the stylesheet text is checked, not the pixels); forced-colours rendering; target size in a real browser, which is what the
  gallery's size check measures on the rows and is not a test of this package. Known limits: a refused link keeps `contentEditable`, `accessKey` and
  `draggable` (nothing can navigate); the naming report reads props, not the DOM (an empty `<span/>` child, or an `aria-labelledby` that points at a
  missing id, is not caught).

### Wrapping a named control

A component that wraps `Link`, `Checkbox`, `Switch`, `Radio` or `IconButton` and forwards its own `children: ReactNode` does not compile:
`ReactNode` admits `null`, `undefined` and booleans, which draw nothing, so the type cannot prove the control has a name (the same holds for
`{cond && 'text'}` or `{node ?? ''}` as the only child). Three patterns compile, each covered by `test/link-types.test.tsx` through `tsc`:

1. Type the wrapper's props from the control: `ComponentProps<typeof Link>`, or `DistributiveOmit<LinkProps, 'className'>` to remove keys. The
   wrapper's callers then meet the same naming rule.
2. Take `children: NameContent` (exported): content a name can come from, `ReactNode` without `null`, `undefined` and booleans. The wrapper's
   callers must handle the absent case (`title ?? 'Docs'`).
3. Require the label in the wrapper's own props (`'aria-label': string`) and pass it on: the control is named whatever children arrive.

## Input

A single-line text field: a native `<input>` (type `text`, `email`, `url`, `tel` or `search`) with a programmatically associated `<label>` (`for` / `id`), an optional
hint and an optional error message. Everything a caller passes other than the props below (`className`, `autoComplete`,
`inputMode`, `name`, `placeholder`, `readOnly`, `value` or `defaultValue`, handlers, `ref`) lands on the native input; so does
`className`, which means the wrapper has no caller hook: layout around the field belongs to the page.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `label` | `ReactNode` | required | the visible label and the accessible name; a `placeholder` is not a name |
| `hint` | `ReactNode` | none | help text; the input points at it with `aria-describedby` |
| `error` | `ReactNode` | none | message under the field; sets `aria-invalid="true"`, is pointed at by `aria-describedby` and sits in a `role="alert"` element |
| `invalid` | `boolean` | `false` | invalid with no message of its own (a group or form text carries it) |
| `required` | `boolean` | `false` | native `required`, plus an `aria-hidden` asterisk in the label |
| `id` | `string` | `useId()` | the hint and error ids derive from it; no id is written by hand. Only a non-empty id with no ASCII whitespace is used: `''` or an id with a space is replaced by the generated one, and a caller id that is replaced is reported once with `console.error` in development (naming the component and the id), because the caller's own `<label for>` or `getElementById` would no longer find the control |
| `type` | `'text' \| 'email' \| 'url' \| 'tel' \| 'search'` (`InputType`, listed in `INPUT_TYPES`) | `text` | anything else is a type error and falls back to `text` at run time; `email`, `url` and `tel` keep the `textbox` role, `search` is a `searchbox`; no password field yet (it has no `textbox` role and would need its own contract) |
| `role` | not a prop | none | owned by the component: it is not in `InputProps` and a `role` passed through a cast is dropped, so the textbox role cannot be replaced |

- **States covered**: default, hint, error, invalid with no message, hint and error with a caller description, required,
  disabled, read-only, autocomplete, each allowed type, controlled and uncontrolled.
- **Accessibility**: the label is a real `<label for>` (clicking it focuses the field); `aria-describedby` lists the caller's own
  reference first, then the hint, then the error; `aria-invalid` is present only while the field is invalid and is never
  `"false"`; the error is announced when it appears (`role="alert"`) and focus does not move; `required` is the native attribute.
  `disabled` leaves the tab order and the submission; `readOnly` stays focusable and is submitted, and the field is drawn with a
  dashed border so the difference does not rest on colour. Own attributes (`type`, `aria-invalid`, `aria-describedby`) are
  found by the owned-attribute test, which renders the component again with the caller passing the opposite.
- **In a flex row**: the wrapper is the flex item, so the stylesheet lets it shrink below its content (`min-inline-size: 0`) and the field, whose width is `100%` of it, shrinks with it; the label, the hint and the error wrap an unbroken word (`overflow-wrap: anywhere`) instead of forcing the width. A long value stays inside the field and scrolls there (it is an intentional scroller, so the row marks it `data-scrollable`). The stylesheet test states these declarations; the layout itself is proved only by the gallery's flex-row row of Input.
- **Not checked here**: contrast of the placeholder, the hint, the error and the border against the page; that the error ring and
  the dashed border read well; that a screen reader announces an error present on first render (it is announced when it appears
  later; support for the first case varies); the real focus ring.

## Textarea

A multi-line text field: a native `<textarea>` with a programmatically associated `<label>` (`for` / `id`), an optional hint and an
optional error message. It is Input's sibling and behaves the same wherever the two overlap. Everything a caller passes other than the
props below (`className`, `rows`, `autoComplete`, `name`, `placeholder`, `maxLength`, `readOnly`, `value` or `defaultValue`, handlers,
`ref`) lands on the native element; so does `className`, so the wrapper has no caller hook.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `label` | `ReactNode` | required | the visible label and the accessible name; a `placeholder` is not a name |
| `hint` | `ReactNode` | none | help text; the field points at it with `aria-describedby` |
| `error` | `ReactNode` | none | message under the field; sets `aria-invalid="true"`, is pointed at by `aria-describedby` and sits in a `role="alert"` element |
| `invalid` | `boolean` | `false` | invalid with no message of its own (a group or form text carries it) |
| `required` | `boolean` | `false` | native `required`, plus an `aria-hidden` asterisk in the label |
| `id` | `string` | `useId()` | the hint and error ids derive from it. Only a non-empty id with no ASCII whitespace is used: `''` or an id with a space is replaced by the generated one, and a caller id that is replaced is reported once with `console.error` in development (naming the component and the id), because the caller's own `<label for>` or `getElementById` would no longer find the control |
| `rows` | `number` | `TEXTAREA_DEFAULT_ROWS` (3) | visible lines; the HTML standard's own default is 2 (the `rows` attribute), three shows at once that the field takes more than one line |
| `role` | not a prop | none | owned by the component: not in `TextareaProps`, and a `role` passed through a cast is dropped, so the textbox role cannot be replaced |

- **States covered**: default, hint, error, invalid with no message, hint and error with a caller description, required, disabled,
  read-only, a value with autocomplete and a caller id, several rows, long content that scrolls, a long unbroken word, a long label and
  hint, inside a form, controlled and uncontrolled. "Resized by the user" is not a state a row can render, so no row covers it.
- **Accessibility**: a native `<textarea>` has the `textbox` role (HTML-AAM) and an implicit `aria-multiline="true"`, so no role is
  written (WAI-ARIA, first rule of ARIA use: use the native element). The label is a real `<label for>` (clicking it focuses the
  field; WCAG 2.2 1.3.1 and 3.3.2); `aria-describedby` lists the caller's own reference first, then the hint, then the error;
  `aria-invalid` is present only while the field is invalid and is never `"false"`; the error is announced when it appears
  (`role="alert"`) and focus does not move (3.3.1); `required` is the native attribute. `disabled` leaves the tab order and the
  submission; `readOnly` stays focusable and is submitted, and is drawn with a dashed border so the difference does not rest on colour
  (1.4.1). Enter inserts a line break and does not submit the form (the HTML standard's textarea element: the value is multi-line).
  Resizing is allowed on the block axis only (`resize: vertical`): the design reason is that a field the user can drag wider would
  stop following the width of its column and break the layout of a form; the physical keyword is used because the logical `resize: block` is, per the published compatibility data as
  recalled and not re-checked here, first stable in a much later release of one of the four browsers than the computed floor below, so listing it as a required
  feature would raise that floor (the keyword is not a table row: the table collects properties, and `resize` is in `UNIVERSAL`,
  `unverified`, like its neighbours); in a vertical writing mode the keyword still drags the PHYSICAL height, which there is the inline axis (the line length): the user
  can resize along the lines and cannot resize the block axis at all, which is the price of the floor. The control has
  a `min-block-size` of the single-line control (`--ds-control-height-md`), and no fixed block size and no `overflow` declaration: the
  text box grows from `rows` and scrolls, so increased text spacing (1.4.12) and zoom do not clip it. Own attributes (`aria-invalid`,
  `aria-describedby`, `role`) are found by the owned-attribute test, which renders the component again with the caller passing the opposite.
- **Not here**: a character counter (a visible `maxLength` count would need a polite live region that pre-exists in the DOM and
  updates at thresholds, not per keystroke; until that is built and measured, `maxLength` passes through natively and nothing is
  counted); auto-grow (it needs layout measurement the tests of this package cannot prove); a size variant.
- **In a flex row**: the wrapper is the flex item, so the stylesheet lets it shrink below its content (`min-inline-size: 0`) and the field, whose width is `100%` of it, shrinks with it; the label, the hint and the error wrap an unbroken word (`overflow-wrap: anywhere`) instead of forcing the width. The stylesheet test states these declarations; the layout itself is proved only by the gallery's flex-row row of Textarea.
- **Not checked here**: contrast of the placeholder, the hint, the error and the border against the page; that the error ring and the
  dashed border read well; that a screen reader announces an error present on first render; the real focus ring; the real resize
  handle and that long content scrolls (a layout engine is not here: the gallery's browser checks look at the rows).

## Select

A single-choice picker: a native `<select>` with a programmatically associated `<label>` (`for` / `id`), an optional hint, an optional error message and an optional placeholder option. It is Input's sibling and behaves the same wherever the two overlap. The options are the caller's own native `<option>` and `<optgroup>` children. Everything a caller passes other than the props below (`className`, `name`, `autoComplete`, `value` or `defaultValue`, handlers, `ref`) lands on the native element; so does `className`, so the wrapper has no caller hook.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `label` | `ReactNode` | required | the visible label and the accessible name; the first option is not a name |
| `hint` | `ReactNode` | none | help text; the select points at it with `aria-describedby` |
| `error` | `ReactNode` | none | message under the control; sets `aria-invalid="true"`, is pointed at by `aria-describedby` and sits in a `role="alert"` element |
| `invalid` | `boolean` | `false` | invalid with no message of its own (a group or form text carries it) |
| `required` | `boolean` | `false` | native `required`, plus an `aria-hidden` asterisk in the label |
| `placeholder` | `string` | none | renders the conventional first option: an empty value, `disabled`, a direct child of the select; see below |
| `value` / `defaultValue` | `string \| number` | none | a single value; an array is a type error (it is the value of a multiple select) |
| `id` | `string` | `useId()` | the hint and error ids derive from it. Only a non-empty id with no ASCII whitespace is used: `''` or an id with a space is replaced by the generated one, and a caller id that is replaced is reported once with `console.error` in development (naming the component and the id), because the caller's own `<label for>` or `getElementById` would no longer find the control |
| `multiple`, `size` | not props | none | refused by the type (a select with either is a list box, a different control); passed through a cast they are dropped at run time |
| `role` | not a prop | none | owned by the component: not in `SelectProps`, and a `role` passed through a cast is dropped |

- **States covered**: default with a selected value, placeholder shown, required, hint, error, invalid with no message, hint and error with a caller description, disabled, a long option label, option groups (with a disabled option), many options, a long label and hint, inside a form, controlled and uncontrolled.
- **Accessibility**: a native single-choice `<select>` maps to the `combobox` role (HTML-AAM, the select element; a select with `multiple` or a `size` above one maps to `listbox`, which is why both are refused), and its options and groups map to `option` and `group`, so no role is written (WAI-ARIA, first rule of ARIA use: use the native element; WCAG 2.2 4.1.2 name, role, value). The label is a real `<label for>` (clicking it focuses the control; 1.3.1 and 3.3.2); `aria-describedby` lists the caller's own reference first, then the hint, then the error; `aria-invalid` is present only while the control is invalid and is never `"false"`; the error is announced when it appears (`role="alert"`) and focus does not move; `required` is the native attribute and is also marked by the asterisk, which is hidden from the name (1.4.1: the error is a message, not only a colour). `disabled` leaves the tab order and the submission. There is no read-only state because the HTML standard gives the select element no `readonly` attribute, so there is no dashed-border rule here (Input has one). The control has a `min-block-size` of the single-line control (`--ds-control-height-md`, at least the 24 by 24 CSS pixel target of 2.5.8) and no fixed block size, no `overflow` and no truncation rule, so increased text spacing (1.4.12) and zoom do not clip the control's box. What it shows can still be cut: a closed native select cuts a value that does not fit its width (the full text is in the popup), and increased text spacing can make a value that fitted no longer fit. The closed control is `inline-size: 100%` with `min-inline-size: 0`, so a long option label is cut by the control itself and cannot push it out of its container. The focus ring and the forced-colours rules are Input's (1.4.11 for the border). Own attributes (`aria-invalid`, `aria-describedby`, `role`) are found by the owned-attribute test, which renders the component again with the caller passing the opposite.
- **Native only, and why**: the browser's own popup is used. No custom listbox, no `role` override, no key handling: the native control already has the keyboard model, the platform picker on touch devices and assistive-technology support, and a custom listbox is a different, much larger component that is out of scope. A test reads the source and refuses a `role`, a key handler, a `tabindex` or a click handler on it.
- **The indicator**: the native indicator is kept (the stylesheet writes no `appearance` rule, no background image, no generated content). Drawing a chevron needs either an image URL, which the token rule does not accept, or a shape on a pseudo-element of a wrapper, and the package ships no icon set; neither could be shown here to survive forced colours and a right-to-left page, which the native indicator does by itself. The cost: the indicator looks as the platform draws it, and the border, radius and background are the only parts the design system styles; an open popup is the platform's and is not themed. A test pins the absence of those rules.
- **The placeholder**: with `placeholder` the first option has an empty value, is `disabled`, and is a direct child of the select, not of a group. The HTML standard defines a placeholder label option only when the select is `required`, not `multiple` and has a display size of 1 (the first option, empty value, a child of the select), and a required select whose selected option is that one fails constraint validation (value missing), so the browser's own required check fires with no script. Without `required` the same option is only a convention of this component, not the standard's placeholder label option. A select with no `value` and no `defaultValue` gets the empty value as its default, because the browser would otherwise select the first option that is not disabled and skip the placeholder. The option is not `hidden`: hiding it is a rendering matter that could not be checked here, and the standard's definition does not depend on it. The cost: the placeholder shows greyed in the open popup and cannot be chosen again, so a select that is not required cannot be cleared by the user, and an optional select left on the disabled placeholder submits no entry for that field (a disabled option is not a selected option for form submission); a caller who wants a clearable select passes its own `<option value="">` instead.
- **Change of context (3.2.2 On Input)**: the component never changes context by itself; `onChange` is the caller's. Do not navigate, submit or move focus on change without telling the user beforehand, in the label or the hint; a select that acts on change makes a keyboard user's arrow keys act at every step, so give a separate button when the action is not trivial.
- **Not here**: multiple selection; a searchable select or a combobox with a text field; a custom popup or a themed option list; a clear button; a size variant.
- **In a flex row**: the wrapper is the flex item, so the stylesheet lets it shrink below its content (`min-inline-size: 0`) and the field, whose width is `100%` of it, shrinks with it; the label, the hint and the error wrap an unbroken word (`overflow-wrap: anywhere`) instead of forcing the width. A longer option label is cut short by the closed control. The stylesheet test states these declarations; the layout itself is proved only by the gallery's flex-row row of Select.
- **Not checked here**: contrast of the hint, the error and the border against the page; that the error ring reads well; the real focus ring; that a screen reader announces an error present on first render; that the closed control contains a long label in a real layout engine and how each platform draws the native popup and indicator (the gallery's browser checks look at the rows, and the popup is not part of them).

## Checkbox

A native `<input type="checkbox">` inside its `<label>`: the label text is part of the click target and of the accessible
name; with no children the types require `aria-label` or `aria-labelledby`, so the type refuses a control WRITTEN with no content and no name, and a name that is absent (`null`, `undefined`, a boolean) or an empty literal; a `string` that turns out empty at run time cannot be refused by the type, so it is reported once with `console.error` in development (`process.env.NODE_ENV` is not `production`) and the control still renders. The browser draws the box, the check and the mixed state, and keeps them in forced
colours; the stylesheet sizes the box from the spacing scale (`space.inline.lg`) and the whole label is at least
`controlHeight.sm` tall, so the target is never below 24 by 24 CSS pixels (WCAG 2.2, 2.5.8).

| Prop | Type | Default | Notes |
|---|---|---|---|
| `children` \| `aria-label` \| `aria-labelledby` | `ReactNode` \| `string` \| `string` | one required | the accessible name: the visible label, or one of the two attributes. `CheckboxProps` is a UNION of the three: a wrapper that removes keys uses `DistributiveOmit` (exported), and wrapping it in general follows "Wrapping a named control" under Link, because plain `Omit` on a union drops the name requirement and the wrapper then fails to compile when it spreads its props back (tested in `test/form-types.test.tsx`) |
| `indeterminate` | `boolean` | `false` | the mixed state, written to the DOM property before paint when it changes, and, for a controlled box, again after every change event |
| `checked` / `defaultChecked` | `boolean` | none | controlled / uncontrolled, as on a native input |
| `type`, `role` | not props | `checkbox`, none | owned by the component: neither is in `CheckboxProps`, and a `role` passed through a cast is dropped (a checkbox cannot be turned into a switch) |

- **States covered**: default, checked, indeterminate, disabled, required, named by `aria-label` only, a group in a
  `fieldset` with a `legend` (the idiom below), controlled and uncontrolled.
- **Accessibility**: `indeterminate` is a property, not an attribute. A click clears it natively and the framework restores
  `checked` but not `indeterminate`, and a render may never happen (a handler that does nothing, a parent that sets the same
  state again), so the component writes the property in two places: a layout effect when the prop changes (before paint, so the
  first paint is never non-mixed; React 19 does not warn about a layout effect in a server render, which is tested) and, for a
  CONTROLLED box (`checked` given), after the caller's `onChange` has run (also when it throws), from the change handler itself, and only while the prop is `true` (a caller
  that sets the property in its own handler is not overwritten, and a parent that flips the prop to `false` in its handler gets
  `false` from the layout effect): the parent owns the
  state, so a controlled box that still says `indeterminate` stays mixed after any click, whether or not a render follows. An
  UNCONTROLLED box (`defaultChecked` or neither): the user's click ends the mixed state and it stays ended until the
  `indeterminate` prop changes (nothing owns the state but the user). `ref` reaches the native
  input also while `indeterminate` is used (the component merges its own ref with the caller's, and lets go of both on unmount).
  Space toggles it; Enter does not (native). The focus ring is drawn on the input from `--ds-color-border-focus`.
- **Group idiom**: several checkboxes that answer one question go in a `fieldset` whose first child is a `legend`; a group
  error is a `role="alert"` element that the `fieldset` points at with `aria-describedby`. A checkbox has no error slot of its own.
  The fixture is `test/fixtures/form-idioms.tsx`, rendered by `test/form-idioms.test.tsx`.
- **Not checked here**: a name that is empty at run time (`{''}` or `{null}` as the only child: the types accept a `ReactNode`, and
  the package has no development-time warning convention, so nothing reports it); contrast of the native box border (the browser draws it; only `accent-color` comes from a token), how
  the mixed state is painted in each browser, the real focus ring, text wrapping in a narrow container.

## RadioGroup

One question with one answer: a `<fieldset role="radiogroup">` whose `<legend>` is the group's name, holding `Radio` options, each a
native `<input type="radio">` inside its `<label>`. The options share one `name`, which is what makes them one choice: the group
generates it (`useId`) when the caller gives none, so two groups on a page never merge. Everything a caller passes to the group other
than the props below lands on the fieldset (`className` included); everything it passes to an option lands on that option's input.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `legend` | `ReactNode` | required | the group's accessible name, drawn as the `<legend>`. Mandatory in the type: a group with no `legend` does not compile, and `aria-label` / `aria-labelledby` are not props of the group (tested in `test/radio-group-types.test.tsx`) |
| `children` | `ReactNode` | required | the `Radio` options |
| `name` | `string` | `useId()` | the `name` every option shares (`''` counts as none); the fieldset's own `name` attribute is not used |
| `value` / `defaultValue` | `string` | none | controlled / uncontrolled, as on the package's other form controls; `value=""` is "nothing selected". Each option compares its own `value` with it. Uncontrolled, the group keeps the selection itself (seeded from `defaultValue`, moved by every change), so an option that unmounts and mounts again does not take the choice back. Each uncontrolled option keeps the platform's default checkedness of its radio equal to the group's `defaultValue` (also when the default arrives late or an option mounts again), so a native form reset (`<button type="reset">`, `form.reset()`) is right at once: a `FormData` read right after `form.reset()` already shows `defaultValue` (nothing selected without one), and the group's state follows one timer tick later, unless some handler cancels the reset (then the selection stays); the controlled group does nothing on a reset and its options' defaults are left alone, its `value` is the caller's to reset. Switching a group between controlled and uncontrolled mid-life is reported once per direction with `console.error` in development; going from controlled to uncontrolled keeps the last controlled value as the selection. The group follows the fieldset's form owner (`form=` included, and it hands that `form` to its options) |
| `onChange` | `(event: ChangeEvent<HTMLInputElement>) => void` | none | the native change event of the option that became selected (`event.target.value` is the new value); an option's own `onChange` runs first |
| `hint` | `ReactNode` | none | help text under the legend, pointed at by `aria-describedby` |
| `error` | `ReactNode` | none | message under the options; sets `aria-invalid="true"` on the group, is pointed at by `aria-describedby` and sits in a `role="alert"` element |
| `required` | `boolean` | `false` | written as native `required` on every option, plus an `aria-hidden` asterisk in the legend |
| `disabled` | `boolean` | `false` | native `disabled` on the fieldset: every option is disabled by the platform |
| `orientation` | `'block'` \| `'inline'` (`RADIO_GROUP_ORIENTATIONS`) | `'block'` | `block` stacks the options; `inline` lays them in a row that wraps. Anything else (a cast) is `block` |
| `role`, `aria-invalid` | not props | `radiogroup`, none | owned by the component: not in `RadioGroupProps`, and a value passed through a cast is dropped. A caller's `aria-describedby` is kept and extended with the hint and error ids |

`Radio` takes `value` (required: a radio with no value submits the string `on`), the visible label as `children` or one of
`aria-label` / `aria-labelledby` (`RadioProps` is a union like `CheckboxProps`: the type refuses a control WRITTEN with no content and no name, and a name that is absent (`null`, `undefined`, a boolean) or an empty literal; a `string` that turns out empty at run time cannot be refused by the type, so it is reported once with `console.error` in development (`process.env.NODE_ENV` is not `production`) and the control still renders; a wrapper that removes keys uses `DistributiveOmit`; wrapping it in general follows "Wrapping a named control" under Link), `disabled` (this option only) and the other native input props. `type`, `role`, `name`, `required`, `checked`, `defaultChecked`, `aria-invalid` and `aria-required` are not props of an option (dropped at run time too): the group owns the name, the requirement, the invalid state and the selection, the component owns `type` and `role`. An option rendered with no group still draws a native radio, with no name and no selection state; it is not a supported use.

- **States covered**: unselected, one selected, controlled, disabled group, one disabled option, required, hint, error, hint and error
  with a caller description, long labels and a long legend that wrap, many options, inline, inline with long labels that wrap, inside a
  form, and an option named by `aria-label` only. Rows are in `test/rows/RadioGroup.rows.tsx`.
- **Accessibility**: the choices below, each against its source.
  - Native radios, no scripting of the keys. The HTML standard's radio button state defines the radio button group (the inputs with the
    same `name` and form owner) and that at most one of them is checked; the ARIA Authoring Practices radio group pattern asks for one tab
    stop on the group (the checked option, or the first), the arrow keys moving the selection and wrapping, and Space checking the focused
    option. Native radios with a shared `name` already behave this way in the browser, so the component sets no key handler and no `tabindex`
    (a handler would only compete with the platform and a `tabindex` would break the single tab stop: WCAG 2.2 2.1.1). Tests assert that no
    element of the group carries `tabindex`, `onKey*` or `tabIndex`, and that user-event's own radio emulation moves the selection across
    the shared name; the real focus movement is a browser behaviour that jsdom cannot prove.
  - The group is named by a `fieldset` / `legend`, with `role="radiogroup"` written on the fieldset. The HTML standard only makes the `legend` the
    fieldset's caption; that the caption is the group's accessible name comes from HTML-AAM (the fieldset element) and the accessible name
    computation of Accessible Name and Description Computation, and ARIA in HTML lists `radiogroup` among the roles a `fieldset` may take. Plain
    `role="group"` (the fieldset's implicit role) would also be named, but WAI-ARIA 1.2 supports `aria-invalid` on `radiogroup` and not on
    `group`, and the group is the thing that is invalid ("pick one"): so the role is the one that lets the state sit where it belongs
    (WCAG 2.2 1.3.1, 3.3.2 and 4.1.2). The alternative, a `div` with `role="radiogroup"` and `aria-labelledby`, is not used: the native
    element needs no id wiring and keeps the name when a caller forgets a reference. The legend is the first child, as the standard requires.
  - `required` is the native attribute on every option: the HTML standard makes a required radio button group satisfied by any one
    checked option, so the browser's constraint validation says what the pattern means. `aria-required` is not added on top (the native
    state already reaches the accessibility tree), and the asterisk is `aria-hidden` and not part of the name.
  - The error. `aria-invalid` is written on the GROUP only: WAI-ARIA 1.2 does not support it on `radio` (it is a deprecated global
    there), so it is not put on any option. `aria-describedby` is also on the fieldset: the hint and the error describe the choice as a
    whole, so they are tied once rather than repeated on every option (a global attribute, valid on both elements; the package's checkbox
    group idiom does the same). The error is a `role="alert"` element, announced when it appears, and focus does not move (3.3.1). Whether
    a given screen reader reads a group description when focus enters the group is not in the specification and is not tested here.
  - `disabled` on the fieldset disables every option natively (the HTML standard: a control is disabled when it descends from a disabled
    `fieldset`, except inside that fieldset's first `legend`, where the component puts no control). An option's own `disabled={false}`
    changes nothing inside a disabled group; a single option can be disabled on its own. Both are tested.
  - Not by colour alone (1.4.1): the selected option is the ring with a dot against the empty ring, a shape the browser draws and keeps in
    forced-colours mode with system colours (the component paints no dot, resets no `appearance`, and a test pins that); an error is its text and
    the alert, and a required group is marked with the asterisk. The focus ring is the one the package draws on controls, from
    `--ds-color-border-focus` (2.4.7). Each option's click target is its whole label, at least `controlHeight.sm` tall, so never below 24 by 24
    CSS pixels (2.5.8); the options are `align-self: flex-start`, so the target is the label and not the full width of the group.
  - Layout. Logical properties only, so the group mirrors in a right-to-left page (the inline layout is a flex row that follows the
    direction). The fieldset's default minimum width is removed (`min-inline-size: 0`) and the options sit in a `div` inside it, because a
    fieldset is not a dependable flex container. The inline layout wraps (`flex-wrap`), so a narrow container or long labels never overflow;
    long words break (`overflow-wrap: anywhere`, as in Checkbox). The block axis is the default because a column keeps the labels and the
    eye line aligned and needs no width to be honest; no breakpoint is used (component CSS has none, see below).
- **Shared with Checkbox**: the option's rules are the Checkbox stylesheet with `ds-checkbox` renamed `ds-radio-group__option` (its parts `ds-radio-group__<part>`, because the focus-ring rule counts only classes of the component's own name), the same tokens and the
  same drawn-control technique (the native control, `accent-color` from `--ds-color-action-primary-default`, the circle at
  `--ds-space-inline-lg`). Plain CSS has no include, and the convention is one stylesheet per component imported by its own file (step 2 of "Adding a
  component"), so the rules are copied and the copy is pinned: `test/radio-group-css.test.ts` requires the stylesheet to START with the Checkbox
  stylesheet after that rename (the same approach as Textarea against Input), so a change to one without the other is red.
- **Not here**: card-style or segmented radios; a "none of the above" option or a way to clear the choice (a radio group cannot be unselected
  by the user, and the component adds no control for it); options that sit apart in the DOM (they would need a group name and the
  `form` attribute, and the group would no longer be one fieldset); a descriptive hint per option.
- **Not checked here**: the real arrow-key and focus movement in a browser (the radios share a name; the platform does the rest); how
  each screen reader reads the group name, the required state, the group description and the error when focus enters the group; contrast of
  the native ring and dot (the browser draws them; only `accent-color` comes from a token), how the dot is painted in forced colours, the
  real focus ring, text wrapping and click-target size in a narrow container (the gallery's browser checks look at the rows); a legend or
  option label that is empty at run time (`{''}` or `{null}`: the types accept a `ReactNode` and nothing reports it); that a reset handler cancelling the event is waited out by ONE TIMER TICK and not a microtask (replacing the timer by a microtask stays green in the test DOM, which runs no microtasks between the listeners of a script-dispatched event); a form reset in a real browser.

## Switch

A native `<input type="checkbox" role="switch">` inside its `<label>`. The input stays in the page, invisible and laid over the
drawn track, so it keeps focus, Space, form submission and its state; the track and thumb are `aria-hidden` decoration.

**Why a native checkbox with `role="switch"` and not a `<button role="switch" aria-checked>`.** The Authoring Practices Switch
pattern allows both. The native input wins here because: its `checked` already is the switch state for assistive technology
(ARIA in HTML lists `switch` among the roles an `input type=checkbox` may take, and asks authors not to add `aria-checked` to a
native checkbox, where it could disagree with `checked`); focus, Space, `disabled`, the label click target, form submission and
controlled / uncontrolled use are the browser's, so no state machine is re-implemented in React; and Enter keeps its form meaning
(implicit submission), where the button form would have to choose between that and toggling. The cost: Enter does not toggle the
switch, which the pattern marks optional (Space is required), and `role="switch"` on a checkbox input is read as a switch by
current assistive technology but is a role override that the markup alone does not prove. (Cited from the practices as known; not
re-fetched.)

| Prop | Type | Default | Notes |
|---|---|---|---|
| `children` \| `aria-label` \| `aria-labelledby` | `ReactNode` \| `string` \| `string` | one required | the accessible name. `SwitchProps` is a UNION like `CheckboxProps`: the type refuses a control WRITTEN with no content and no name, and a name that is absent (`null`, `undefined`, a boolean) or an empty literal; a `string` that turns out empty at run time cannot be refused by the type, so it is reported once with `console.error` in development (`process.env.NODE_ENV` is not `production`) and the control still renders; a wrapper that removes keys uses `DistributiveOmit`, not `Omit`; wrapping it in general follows "Wrapping a named control" under Link |
| `checked` / `defaultChecked` | `boolean` | none | controlled / uncontrolled, as on a native input |
| `type`, `role`, `aria-checked` | not props | `checkbox`, `switch`, none | owned by the component: not in `SwitchProps`, and a value passed through a cast is not forwarded |

- **States covered**: off, on, disabled, disabled and on, named by `aria-label` only, controlled and uncontrolled.
- **Accessibility**: role `switch`, state from `checked` (`getByRole('switch', { checked })`), no `aria-checked` (a caller's is not forwarded, so it cannot disagree with `checked`); Space and a click
  on the label text toggle it; a disabled switch is not focusable and ignores the label click; the focus ring is drawn on the
  track from `--ds-color-border-focus` while focus is on the input.
- **Layout**: logical properties only. The thumb is `position: relative` and sits at `inset-inline-start: 0`; checked, at
  `inset-inline-start: var(--_size)`, so it follows the inline direction by layout, with no direction selector and no x-axis
  `translate` (a consumer's production build may lower `:dir(rtl)` to a `:lang()` list, which follows the page language, not the
  `dir` attribute). The move still animates (`transition: inset-inline-start`, the `fast` motion tokens) and
  `prefers-reduced-motion: reduce` turns the thumb's and the track's transitions off. Under `forced-colors: active` the fills are replaced by the system, so the thumb gets a visible border and the state
  stays readable from its position.
- **Not checked here**: a name that is empty at run time (`{''}` or `{null}` as the only child: not reported, as for `Checkbox`);
  that the thumb sits inside the track and mirrors in a right-to-left page (layout is not computed in jsdom; this package does not
  measure it: the design-system module's gallery app, `apps/gallery`, renders every row in a real browser and does, and is not part of this
  package), the browser floor the direction fix needs (see "Browser floor" below), contrast of the track and
  thumb against the page and against each other, forced-colours rendering, the real focus ring, reduced motion.

## IconButton

A `Button` whose only content is an icon. It renders the `Button` component with the graphic in Button's decorative icon slot, so the native
`<button type="button">`, `disabled`, `loading`, the `type` default and the owned `aria-busy` / `aria-disabled` are Button's own and are not
copied. The package ships no icon set: the caller passes an inline graphic as `children`. The icon box is Button's own (`.ds-button__icon`:
the slot sets no width or height, only a minimum equal to the spinner's size, so a glyph keeps its own width above it; an `svg` or an `img` child is a square from the space scale, smaller at `sm`), which an icon button inherits
and does not duplicate, so a graphic with no `width` and `height`, or a large image, does not size the button. The box is as wide as it is tall
(the control height of the size, `min-inline-size`) for a graphic and for a text glyph that fits inside it; a longer glyph (a word wider than the
box) widens the button past square instead of overflowing, and a button that wide changes size when `loading` replaces the glyph with the spinner.
While `loading`, the spinner REPLACES the icon (the icon is not rendered), so a button whose icon fits keeps its size when it starts loading.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `children` | `ReactNode` | required | the icon, passed inline; wrapped in an `aria-hidden` element, so it is never read as the name: the name is the attribute below. A graphic (`svg`, `img`) is the normal case; text is allowed under the rule in Accessibility |
| `aria-label` \| `aria-labelledby` | `string` \| `string` | one required | the accessible name. `IconButtonProps` is a UNION of the two (`NamedByAttribute`, exported): the type refuses a button WRITTEN with no name (it does not compile), an `aria-label` that is the empty literal and a `string | undefined` label; a `string` that turns out blank at run time cannot be refused by the type, so it is reported once with `console.error` in development (`process.env.NODE_ENV` is not `production`) and the button still renders; a wrapper that removes keys uses `DistributiveOmit`, not `Omit` (tested in `test/icon-button-types.test.tsx`); wrapping it in general follows "Wrapping a named control" under Link |
| `variant`, `size`, `loading`, `disabled`, `type`, handlers, `ref` | as on `Button` | as on `Button` | passed to `Button`; `type` is a default of `button` and a caller may pass `submit` or `reset` |
| `leadingIcon`, `trailingIcon` | not props | none | the icon is the child; the two Button slots are refused by the types, and dropped at run time when an object typed as `ButtonProps` is spread in |

- **States covered**: default, named by `aria-label`, named by `aria-labelledby`, each variant and size, disabled, loading (spinner in place of
  the icon), a text glyph as the icon whose name contains it (`Go` named `Go to next page`), an image larger than the box, submit inside a form,
  a ref (object and callback).
- **Accessibility**: the name is an attribute, so it is required by the types and it is the whole name (a `title` is not one: that is a
  compile error too). The icon is `aria-hidden`. The target is the Button size's control height in both directions: the stylesheet gives
  the inline size from `controlHeight.<size>` and no horizontal padding, and the smallest, `sm`, is 2rem (`packages/tokens/src/json/dimensions.json`),
  so the target is never below 24 by 24 CSS pixels (WCAG 2.2, 2.5.8); the box keeps that size while `loading` (the spinner takes the icon's place).
  `disabled` leaves the tab order; `loading` keeps focus and says `aria-busy` and `aria-disabled`, as on Button.
  **Label in Name (WCAG 2.5.3).** `aria-hidden` removes the icon from the name; it does not stop the glyph being SEEN, and a person who
  speaks what they see needs the name to contain it. So (1) a text glyph is visible text and the name must contain it (`Go` needs a name
  such as `Go to next page`; `Go` named `Next page` is a `label-content-name-mismatch` violation in a browser scan); (2) a symbol (`+`, `×`, `>`)
  is undecidable for an automated scan, which cannot know that `+` means "Add" (it reports the check as incomplete, for `+` named `Add` and
  named `+ Add` alike): do not pass a symbol as text, pass a graphic (an `svg` or an `img`); (3) the glyph must fit the icon box, 24 px at
  `md` and above and 16 at `sm`: `Go` fits, `Next` overflows it. (1) and (2) are tested without a layout engine by `glyphNameFinding`
  (`test/support/a11y.ts`, run over every IconButton row by `test/icon-glyph-name.test.tsx`: the text of the icon slot is contained in the
  accessible name, case and spacing aside, and a text with no letter or digit is refused); (3) needs a browser and is the gallery's job. There is no pressed or toggle variant, because Button has none (no pressed state exists to reuse).
  The focus ring is Button's, drawn from `--ds-color-border-focus`.
- **Not checked here**: a name that is empty at run time (`aria-label=""`: the types accept any string, nothing reports it); that the
  graphic the caller passes is itself marked decorative where it is a bare image (the wrapper is hidden, so a graphic inside it is hidden too);
  the real size of the target in a browser (and that a text glyph fits its box), contrast of the graphic against the button, the real focus ring.

## Badge

A small status label: a `<span>` whose text is the content; the component writes no role (a span's implicit role is `generic`). It is not a live region (a change of its text is not announced), not focusable and
not interactive: it takes no handler in any row, and `role`, `tabIndex` and the live-region attributes (`aria-live`, `aria-atomic`,
`aria-relevant`) are owned by the component and are not props (a value passed through a cast is dropped).

| Prop | Type | Default | Notes |
|---|---|---|---|
| `tone` | `'neutral' \| 'info' \| 'success' \| 'warning' \| 'danger'` (`BadgeTone`, listed in `BADGE_TONES`) | `neutral` | `neutral` is the surface and border colours; each other tone is one `color.feedback.<group>` of the theme contract (success is `positive`, warning is `caution`, danger is `negative`), for its fill, border and text |
| `className`, `ref`, native `span` attributes | as on a `span` | none | `className` is joined after `ds-badge ds-badge--<tone>`; `ref` reaches the span |

- **States covered**: neutral and each tone, beside plain text, with a caller class.
- **Accessibility**: the tone must not be conveyed by colour alone (WCAG 2.2, 1.4.1): assistive technology reads the text and nothing else,
  so the text has to say what the status is (`Overdue`, `Failed`), never `Status` and a red fill. No tone writes an attribute or a hidden string
  (there would be nothing to translate it). A badge that must be announced when it changes belongs in a `Callout` with a live-region role, or in
  a live region the page owns.
- **Not checked here**: that the words of a badge mean something without its colour; contrast of each tone's text on its fill (the pairs are
  the theme's `color.feedback` colours, whose contrast is the tokens package's concern); forced-colours rendering; long text wrapping.

## Card

A content container. Without a heading it is a plain `<div>` and the component writes no role (its implicit role is `generic`). With a heading it is an `<article>` named by that heading:
`aria-labelledby` points at the heading's own generated id (`useId`), and the heading is an `<h1>` to `<h6>` as the caller says.

**Why `<article>` and not `<section>`.** A `<section>` with an accessible name is exposed as a `region`, which is a landmark role (the
standard's landmark roles are `banner`, `complementary`, `contentinfo`, `form`, `main`, `navigation`, `region` and `search`). The
authoring practices say that when a page has more than one `region` landmark each one should have a unique label, so many named cards
written as sections would each add a landmark to the page. An `<article>` is a self-contained composition and `article` is not a
landmark role, so many named cards add no landmark and each still has a name. The cost: a card that is not a self-contained unit (a
settings group, say) is still announced as an article. How each screen reader lists articles was not measured.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `heading` | `ReactNode` | none | the visible heading and the card's name; an empty value counts as no heading and gives the plain `<div>` |
| `headingLevel` | `1 \| 2 \| 3 \| 4 \| 5 \| 6` (`CardHeadingLevel`, listed in `CARD_HEADING_LEVELS`) | required with `heading` | the level depends on where the card sits in the page, so there is no default and none is hard-coded. `CardProps` is a union: the pair comes together or not at all, and a wrapper that removes keys uses `DistributiveOmit`. At run time (a cast gets past the types) a level outside 1 to 6, or a heading with no level, renders the heading as a `<p>`: the package falls back instead of throwing (as `Input` falls back to `text`), the text is never dropped, it still names the card, and no wrong level enters the outline |
| `role`, `aria-label`, `aria-labelledby` | not props | `article` when headed, none otherwise | owned by the component: a value passed through a cast is dropped |
| `children`, `className`, `ref`, native attributes | as on an element | none | `ref` is typed for the root, an `HTMLElement`, because the root differs; the rest props land on the root |

- **States covered**: heading at a level, another level, no heading (plain `<div>`), a control inside, a caller class, a ref with and without a heading.
- **Accessibility**: the article's name is its heading (`getByRole('article', { name })`), and the heading is found at the level given
  (`getByRole('heading', { level })`); two cards point at their own headings; the card is not interactive and takes no handler (a handler on it is
  a finding of the rendered-tree check: put the control inside).
- **Not checked here**: that the level fits the page's outline (the component cannot see the page); that a screen reader lists or skips an
  `article` the way the practices describe; layout and overflow in a narrow container; contrast of the text on the raised surface.

## Callout

An inline message. The decision is the role. A live-region role (`status`, `alert`) makes assistive technology announce what is inserted
into it: the techniques for status and alert messages require the container with the role to be in the page BEFORE the message is
inserted. Content that was already in the container when the page loaded is not reliably announced, so a static callout with a
live-region role gains nothing. So the default is no role: the message is read in page order like any text. A caller who inserts
the message into an existing callout after load, or changes its text, chooses the role.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `tone` | `'info' \| 'success' \| 'warning' \| 'danger'` (`CalloutTone`, listed in `CALLOUT_TONES`) | `info` | one `color.feedback.<group>` of the theme contract each (success is `positive`, warning is `caution`, danger is `negative`) for fill, border and text |
| `role` | `'none' \| 'status' \| 'alert'` (`CalloutRole`, listed in `CALLOUT_ROLES`) | `none` | `none` writes no role. `status` is a polite live region: use it for a result the user did not ask to wait for (saved, copied). `alert` is an assertive one that interrupts: use it only for a failure or a warning the user must act on now. Both are for a callout whose message is inserted or changed after load, never for one that is there on first render. The role does not follow the tone: a `danger` callout is not an alert unless asked. At run time a role outside the three (a cast) writes no role |
| `aria-live`, `aria-atomic`, `aria-relevant` | not props | none | owned by the component: the role decides how a change is announced, and a value passed through a cast is dropped |
| `title` | `ReactNode` | none | an optional bold first line; a `<p>`, not a heading, so it does not enter the outline. It replaces the native `title` attribute, which is not forwarded |
| `className`, `ref`, native `div` attributes | as on a `div` | none | `className` is joined after `ds-callout ds-callout--<tone>`; `ref` reaches the root `div` |

- **States covered**: default (info, no role), success with a title, warning as `status`, danger as `alert`, an explicit `none`.
- **Accessibility**: the tone is not conveyed by colour alone (WCAG 2.2, 1.4.1): the title or the message has to say it (`Error`, `Warning`),
  and the start edge is drawn in a border style of its own per tone (dotted, solid, dashed, double) as a second cue that is not a colour. The
  styles are a secondary cue, not a name: the words are the first. No hidden text is added, so nothing needs translating.
- **Not checked here**: whether each browser and screen reader announces a `status` or `alert` inserted after load (support varies and jsdom
  has no announcements: the tests check the role, not the announcement); that the words name the tone; contrast of each tone's text on its
  fill and of the border styles against the page; forced-colours rendering.

## Skeleton

A decorative loading placeholder: an empty `<span aria-hidden="true">`. It is never read and never focused, and it writes no role, no name and no live region. The
region being loaded is what announces: put `aria-busy="true"` on that region and render ONE status message for it (an element with the ARIA `status` role and the text
`Loading…`, visually hidden if need be). `aria-busy` alone announces nothing in most screen readers, so the status message is the announcement.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `shape` | `'text' \| 'rectangle' \| 'circle'` (`SkeletonShape`, listed in `SKELETON_SHAPES`) | `text` | the outline of the placeholder; the size is the caller's (a class or style) |
| `children`, `role`, `tabIndex`, `aria-hidden`, `aria-live`, `aria-busy`, `aria-label`, `aria-labelledby` | not props | `aria-hidden="true"`, the rest none | owned by the component: a value passed through a cast is dropped |
| `className`, `ref`, native `span` attributes | as on a `span` | none | `className` is joined after the component's own classes; `ref` reaches the span |

- **States covered**: each shape, with a caller class, a ref.
- **Accessibility**: the placeholder is hidden from assistive technology (`aria-hidden`), so it must carry no meaning; the loading state is announced by the
  region's `aria-busy` and a status message the caller renders. The pulse stops under `prefers-reduced-motion: reduce`.
- **Not checked here**: that a screen reader announces the busy region or the status message; the look of the pulse and its size in a real layout; contrast of the
  placeholder against the page.

## Pagination

A `<nav>` named by the required `aria-label`, holding a `<ul>` of page controls. Exactly one of `hrefForPage(n)` (the pages are `Link`s) or `onPageChange(n)` (the
pages are `Button`s) is given. The component never throws for its numbers. A `pageCount` of 0 (an empty result set) renders nothing and reports nothing; any other invalid
`pageCount` renders nothing; a `page` that is a whole number outside 1 to `pageCount` is clamped into that range, and any non-integer `page` (`2.5`, `NaN`) is shown as 1; an invalid `siblingCount` or `boundaryCount` falls back to 1. Each of these
is reported once in development (`console.error`, not in production). Only the exported pure function `paginationWindow`, which computes the visible window, throws a `RangeError`.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `aria-label` | `string` | required | the name of the navigation landmark (for example `Results pages`) |
| `page`, `pageCount` | `number` | required | the current page and the total, both whole numbers; `page` is 1 to `pageCount` |
| `siblingCount`, `boundaryCount` | `number` | `1`, `1` | pages shown beside the current one, and at each end |
| `previousLabel`, `nextLabel` | `string` | `Previous page`, `Next page` | the names of the two end controls |
| `pageLabel` | `(n: number) => string` | `Page n` | the name of each page control; the number stays its text |
| `hrefForPage` or `onPageChange` | `(n: number) => string` or `(n: number) => void` | one of the two is required | links mode or buttons mode; the type refuses both and neither (`PaginationProps` is a union) |
| `children`, `role`, `aria-labelledby` | not props | none | owned by the component: the list is built from the numbers, so a caller's `children` is dropped |
| `className`, `ref`, native `nav` attributes | as on a `nav` | none | the rest props land on the `nav`; `ref` reaches it |

- **States covered**: buttons mode, links mode, first page, last page, a single page, both gaps; invalid numbers (nothing rendered, clamped, fallback) without a throw.
- **Accessibility**: the authoring-practices pagination pattern. The current page has `aria-current="page"` and does not call `onPageChange`; previous and next are
  disabled `Button`s at the ends (never an anchor without an `href`); each control is named `Page n` with the number as its text; a gap is an `aria-hidden` list item.
- **Not checked here**: how a screen reader announces the landmark and the current page; visual spacing; wrapping with a very large `pageCount`.

## EmptyState

What a list or a page shows when there is nothing in it yet. A static `<div>` with no role: it is read in page order, and its heading already puts it in the outline.
The `icon` is decorative (`aria-hidden`); `children` is the action, a `Button` or `Link` the caller passes in.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `heading` | `ReactNode` | required | what is missing, as the visible heading |
| `headingLevel` | `1 \| 2 \| 3 \| 4 \| 5 \| 6` (`EmptyStateHeadingLevel`, listed in `EMPTY_STATE_HEADING_LEVELS`) | required | depends on where it sits in the page, so there is no default. At run time (a cast gets past the types) a level outside 1 to 6 renders the heading as a `<p>`, as `Card` does: the text is never dropped |
| `description` | `ReactNode` | none | one or two sentences on why it is empty and what to do |
| `icon` | `ReactNode` | none | a decorative picture, hidden from assistive technology: it must carry no meaning the text lacks |
| `children` | `ReactNode` | none | the action; the component does not make one |
| `role`, `aria-label` | not props | none | owned by the component: a value passed through a cast is dropped |
| `className`, `ref`, native `div` attributes | as on a `div` | none | the rest props land on the root; `ref` reaches it |

Example: `<EmptyState heading="No projects" headingLevel={2} description="Create one."><Button>New project</Button></EmptyState>`.

- **States covered**: heading at a level, with a description, with an icon, with an action, a bad level, a caller class, a ref.
- **Accessibility**: the heading is found at the level given (`getByRole('heading', { level })`); the icon is `aria-hidden`; the action is a control of the caller
  and keeps its own name; the empty state itself is not interactive and takes no handler.
- **Not checked here**: that the level fits the page's outline; the look and spacing of the icon, text and action; contrast of the text on the surface.

## Progress

A progress bar on the native `<progress>`, whose implicit role is `progressbar`; `value` and `max` reach assistive technology through the element itself, and the component writes no ARIA for them. With a `value` it is determinate; with none it is indeterminate: no `value` attribute is written, so a screen reader reports no figure. The component is not focusable and has no handler of its own.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `aria-label` or `aria-labelledby` | non-empty `string` | required | the accessible name; `ProgressProps` is a union and the types refuse a bar with neither. A name that is blank at run time still renders and is reported once in development |
| `value` | `number \| null \| undefined` | none (indeterminate) | work done, clamped into `0` to `max`. `undefined`, `null`, `NaN` and a non-finite number all mean indeterminate |
| `max` | `number` | `100` (`PROGRESS_DEFAULT_MAX`) | the value that means done; a `max` that is not a finite number above 0 is replaced by 100 and reported once in development |
| `aria-valuetext` | `string` | none | a human reading ("3 of 10 files"); written only while determinate, dropped while indeterminate |
| `children`, `role`, `aria-valuenow`, `aria-valuemin`, `aria-valuemax` | not props | none | `role`, `aria-valuenow`, `aria-valuemin` and `aria-valuemax` are owned by the component: a value passed through a cast is dropped (the minimum is always 0, from the element). `children` is refused by the type only: a cast child would land inside the `<progress>` as its fallback content |
| `className`, `ref`, native `progress` attributes | as on a `progress` | none | `className` is joined after the component's own classes; `ref` reaches the element |

- **States covered**: determinate, a value clamped from below and above, indeterminate (no value, `null`, `NaN`), a custom `max`, a bad `max`, `aria-valuetext`, a caller class, a ref.
- **Accessibility**: the name is `aria-label` or `aria-labelledby`. The indeterminate bar pulses its opacity between 1 and 0.8; the pulse stops under `prefers-reduced-motion: reduce`. **Measured limit of the pulse**: at its dimmest frame the indeterminate bar has a contrast of 3:1 or more against the page, raised and sunken surfaces ONLY; on the inverse surface it is about 2.1 to 2.4:1 and on a pressed surface about 2.4:1, so do not place an indeterminate bar on those. In forced colours the fill is the system colour `CanvasText` and the pulse is off (`Highlight` measured 2.94:1 against the canvas in the forced palette of one engine, under 3:1, so it is not used).
- **Not checked here**: that a screen reader announces the value, the text or the indeterminate state; the forced-colours look in the older releases the stylesheet comment names (not run); contrast on a surface other than the five named above; how a determinate bar reads in a very narrow container.

## AppBar

The application's top bar: a native `<header>`, which is the `banner` landmark unless it sits inside an `article`, `aside`, `main`, `nav` or `section` (the nested exposure was not measured in a browser). The children are laid out in a row in this order: `start`, `heading`, the children (the middle, which takes the free space), `end`.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `start`, `end` | `ReactNode` | none | the brand or title block before the heading, and the actions after the children; each is wrapped in its own `div` only when it holds something (an empty string, `null`, `undefined`, a boolean or an empty fragment count as nothing) |
| `heading` | `ReactNode` | none | the visible title, drawn as an `<h1>` to `<h6>`. It is `heading`, not `title`: the native `title` attribute stays a string and lands on the `<header>` |
| `headingLevel` | `1 \| 2 \| 3 \| 4 \| 5 \| 6` (`AppBarHeadingLevel`, listed in `APP_BAR_HEADING_LEVELS`) | required with `heading` | depends on where the bar sits in the page, so there is no default. `AppBarProps` is a union: the pair comes together or not at all, and a wrapper that removes keys uses `DistributiveOmit`. At run time (a cast gets past the types) a level outside 1 to 6 renders the title as a `<p>`: the text is never dropped and no wrong level enters the outline |
| `position` | `'static' \| 'sticky'` (`AppBarPosition`, listed in `APP_BAR_POSITIONS`) | `static` | `sticky` adds the `ds-app-bar--sticky` class (`position: sticky`, at the start of the block axis, `z-index` from `--ds-z-index-sticky`); any other value is treated as `static`. The root always carries `data-position`; the document order is the same in both |
| `role` | not props | none | owned by the component: a value passed through a cast is dropped |
| `children`, `className`, `ref`, native `header` attributes | as on a `header` | none | the children are the middle of the bar; the rest props land on the `<header>`, and `ref` reaches it |

- **States covered**: static and sticky, with and without a heading, at a level, a bad level, with a `start`, an `end`, children in the middle, a control inside, a caller class, a ref.
- **Accessibility**: the heading is found at the level given (`getByRole('heading', { level })`); the bar is not interactive itself (a handler on it is a finding of the rendered-tree check: put the control inside, as the rows do). The bottom edge is a real border, so it is still painted in forced colours.
- **Not checked here**: whether a screen reader lists the bar as a banner when it is nested; how a sticky bar sits in a real scroll container (the stacking is a token, not measured); wrapping of a long `start` or `end` in a narrow container; contrast of the text on the raised surface.

## DataTable

A data table on a native `<table>` (the W3C Authoring Practices "Sortable Table" pattern): a required `<caption>`, `<th scope="col">` headers, and for a sortable column a `<button>` inside its header. No grid role and no virtualisation. The rows are never changed: the table draws a sorted COPY of `rows`, and the sort is stable.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `caption` | `ReactNode` | required | the table's accessible name, drawn as its `<caption>` |
| `captionHidden` | `boolean` | `false` | draws the caption for assistive technology only |
| `columns` | `readonly DataTableColumn<Row>[]` | required | per column: `key`, `header`, and optionally `cell(row)`, `sortable`, `align` (`'start' \| 'end'`, listed in `DATA_TABLE_ALIGNS`; use `end` for numbers), `sortValue(row)`, `compare(a, b)`. Without `cell` the cell shows the row's property named `key` when it is a string or a number, and nothing otherwise |
| `rows`, `getRowKey` | `readonly Row[]`, `(row) => Key` | required | `getRowKey` is a stable identity per row, never the index: a sorted table moves its rows |
| `sort`, `onSortChange` | `DataTableSort \| null`, `(sort) => void` | none | CONTROLLED: `sort` is `{ key, direction }` (`direction` is `'ascending' \| 'descending'`, listed in `DATA_TABLE_SORT_DIRECTIONS`) or `null` for no sort; the component still orders the rows by it. A click calls `onSortChange` with the next sort |
| `defaultSort` | `DataTableSort \| null` | `null` | the sort an uncontrolled table starts with; an uncontrolled table keeps its own sort and also calls `onSortChange` |
| `empty` | `ReactNode` | none | shown in one cell that spans every column (`colSpan` is the column count, at least 1) when `rows` is empty |
| `children` | not props | none | owned by the component: the head and body are built from `columns` and `rows` |
| `className`, `ref`, native `table` attributes | as on a `table` | none | the rest props land on the `<table>`; `ref` reaches it |

How the sort works. A click on a sort button sorts ascending; a click on the column that is already ascending sorts descending, and a click on a descending one sorts ascending again. The `<th>` of the active column, and only that one, carries `aria-sort`. A `sort` whose key names no sortable column orders nothing and marks nothing. The default comparison reads `sortValue(row)`, or else the row's property named `key`: two numbers compare as numbers, anything else as text with digit runs compared as numbers (`item 2` before `item 10`). A `null` or `undefined` value sorts last in BOTH directions. A `compare` replaces all of that, and descending reverses it. Rows that tie keep their input order in both directions.

- **States covered**: no sort, ascending, descending, controlled and uncontrolled, a column with `cell`, `sortValue` and `compare`, numbers aligned at the end, empty values, an empty `rows` with and without `empty`, a hidden caption, a caller class, a ref.
- **Accessibility**: the caption names the table (`getByRole('table', { name })`); each header is a column header; the sort state is `aria-sort` on the active header and the arrow beside it is `aria-hidden` text, so the state is never colour alone; the sort control is a real button, reachable and operable by keyboard.
- **Not checked here**: how a screen reader announces a change of sort (the table does not announce it itself); a very wide table in a narrow container; forced-colours rendering (the CSS sets the grid edges explicitly, but this is a CSS-text test, not a browser measurement); contrast of the header on the sunken surface.

## Tabs

The Authoring Practices "Tabs" pattern. A `<div role="tablist">`, named by `aria-label` or `aria-labelledby` (the types require one), holds native `<button role="tab">` elements, each tied by `aria-controls` and `aria-labelledby` to a `role="tabpanel"` that it names. EVERY panel is rendered and the unselected ones are `hidden`. Exactly one tab is in the tab order (roving `tabindex`: the focused tab, else the selected one).

| Prop | Type | Default | Notes |
|---|---|---|---|
| `aria-label` or `aria-labelledby` | non-empty `string` | required | the tablist's name; `TabsProps` is a union and the types refuse a list with neither |
| `tabs` | `readonly TabItem[]` | required | per tab: `value` (unique), `label` (also the name of the tab and of its panel), `panel`, `disabled` (natively disabled: not focusable, not selectable, skipped by the arrow keys) |
| `value`, `onValueChange` | `string`, `(value: string) => void` | none | CONTROLLED. `onValueChange` is called with the value of the tab just activated, never with the one the caller already holds |
| `defaultValue` | `string` | the first enabled tab | UNCONTROLLED start. A value no enabled tab has selects the first enabled tab |
| `orientation` | `'horizontal' \| 'vertical'` (`TabsOrientation`, listed in `TABS_ORIENTATIONS`) | `horizontal` | picks the arrow keys: Left and Right, or Up and Down; anything else (a cast) is `horizontal` |
| `activation` | `'automatic' \| 'manual'` (`TabsActivation`, listed in `TABS_ACTIVATIONS`) | `automatic` | `automatic` selects a tab when an arrow key, Home or End moves focus to it; `manual` selects only on Enter, Space or a click; anything else (a cast) is `automatic` |
| `role`, `children`, `onChange`, `aria-orientation` | not props | `tablist`, the orientation | `role` and `aria-orientation` are owned by the component, written after the rest props: a value passed through a cast is dropped. `children` and `onChange` are refused by the type only (a cast `onChange` lands on the tablist; the children of the tablist are the tabs). `defaultValue` is omitted from the native `div` type and declared again above as the tab to start on |
| `className`, `ref`, native `div` attributes | as on a `div` | none | the rest props, `className` and `ref` land on the TABLIST (inside an outer `div` the component owns); the caller's `onKeyDown` runs first and can cancel the component's |

Keys. In a horizontal list the arrows reverse in a right-to-left list (read from the computed `direction`); Up and Down are used when vertical. An arrow moves focus to the next or previous ENABLED tab and wraps; Home and End go to the first and last enabled tab. A `value` that names no enabled tab shows the first enabled tab, and a click on that tab still calls `onValueChange`, so the caller can recover. The selected panel always has `tabIndex` 0: the practices ask for it only when the panel has no focusable content first, which a component holding arbitrary content cannot know. A switch between controlled and uncontrolled is reported once per direction in development (`console.error`); going to uncontrolled keeps the last controlled value as the selection.

- **States covered**: the first tab selected, another selected, a disabled tab, controlled and uncontrolled, automatic and manual, horizontal and vertical, a `value` that names no tab, a caller class, a ref.
- **Accessibility**: tab and panel name each other (`getByRole('tab', { name })`, `getByRole('tabpanel', { name })`); `aria-selected` marks one tab; the selected tab is told apart by an edge border and a heavier weight, not by colour alone, and keeps its place in forced colours.
- **Not checked here**: how a screen reader announces a change of tab; arrow-key direction in a real right-to-left page (the code reads the computed `direction`; jsdom is the check); a tab list wider than its container (it is not scrolled by the component); contrast of the tab text on the page.

## Menu

The Authoring Practices "Menu Button", for ACTIONS: not navigation (use `Link`) and not a choice kept in a field (use `Select`). The trigger is a native `<button type="button">` with `aria-haspopup="menu"`, `aria-expanded` and, while open, `aria-controls`. The list is a `role="menu"` of `role="menuitem"` buttons, drawn only while open, positioned absolutely under the trigger by the stylesheet (no popover API, no script positioning), so a menu inside an `overflow` clip is clipped. Focus moves with real focus: every item has `tabindex="-1"`.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `items` | `readonly MenuItem[]` | required | per item: `id` (unique), `label` (its text, and what type-ahead matches), `onSelect()`, `disabled`. A disabled item is focusable and announced with `aria-disabled`, stays in the arrow-key order and is never activated. An empty list opens an empty menu |
| `children` | `ReactNode` | none | the trigger's content, and its name unless `aria-label` or `aria-labelledby` gives one. With no content and no non-blank name it still renders and is reported once in development |
| `type`, `role`, `aria-haspopup`, `aria-expanded`, `aria-controls`, `aria-owns`, `aria-activedescendant`, `dangerouslySetInnerHTML` | not props | `button`, `menu` and the state | owned by the component: written after the caller's props, so a value passed through a cast is dropped. `dangerouslySetInnerHTML` is refused by the type (the omitted key is any `...InnerHTML` prop of a `button`) and dropped at run time too, so a cast cannot inject markup into the trigger |
| `id`, `className`, `ref`, native `button` attributes | as on a `button` | none | the rest props land on the trigger; `ref` reaches the trigger; `id` becomes the trigger's id (else a generated one, which the menu's `aria-labelledby` points at); `className` is joined after the component's own. The caller's `onClick` and `onKeyDown` run first, and the menu does nothing for an event they cancel with `preventDefault` |

Keys. On the trigger: Enter and Space (the native click) open on the first item; ArrowDown opens on the first, ArrowUp on the last; Escape closes an open menu. In the menu: ArrowDown and ArrowUp wrap, Home and End go to the ends, a printable character moves to the next item whose label starts with it (wrapping, without Ctrl, Meta or Alt), Escape closes and focuses the trigger, Tab closes and lets focus go on from the trigger. Activating an item (click, Enter or Space) closes the menu, focuses the trigger, THEN calls `onSelect`. A `pointerdown` outside the menu and the trigger closes it and leaves focus where the press went. Focus moves only when the menu opens: a later change of `items` does not steal it.

- **States covered**: closed, open by each key, an empty list, a disabled item, type-ahead, Escape, Tab, a press outside, a caller handler that cancels, a caller class, a ref, an own `id`.
- **Accessibility**: `aria-expanded` follows the state; the menu is named by its trigger; the current item is the focused one, shown by a background and, in forced colours, an outline (`:focus`, so it also covers focus that arrives by the first press, not only by keyboard); the open trigger gets a thicker border and a disabled item the system disabled-text colour in forced colours.
- **Not checked here**: how a screen reader announces the menu and its items; placement near the edge of the viewport (the list does not flip); a menu inside an `overflow` clip (it is clipped); the stacking order against other overlays (the list takes `--ds-z-index-dropdown` and nothing more); a very long label (the list does not wrap).

## Num

A number for reading in tables and summaries: a native `<data value="<String(value)>">` whose text is the number formatted by `Intl.NumberFormat`. The text is the whole accessible content (no `aria-label`, and a caller's is dropped). Digits are tabular (`font-variant-numeric: tabular-nums`), so a column lines up where the engine supports it.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `value` | `number \| bigint` | required | NaN and the infinities do not format: they render the fallback |
| `format` | `'decimal' \| 'percent' \| 'currency' \| 'unit'` (`NumFormat`, listed in `NUM_FORMATS`) | `decimal` | `Intl.NumberFormat`'s `style` option, renamed so it does not shadow React's inline-CSS `style` |
| `currency` | `string` (an ISO 4217 code) | none | required with `format="currency"` and not allowed with any other format; `NumProps` is a union, so the types refuse the mismatch |
| `unit` | `string` (an `Intl` unit identifier) | none | required with `format="unit"` and not allowed with any other format |
| `locale` | `string` (a BCP 47 tag, `de-DE`) | the runtime's locale | passed to `Intl.NumberFormat` |
| `minimumFractionDigits`, `maximumFractionDigits` | `number` | `Intl`'s own | passed to `Intl.NumberFormat` |
| `signDisplay` | `'auto' \| 'always' \| 'exceptZero' \| 'never' \| 'negative'` (`NumSignDisplay`, listed in `NUM_SIGN_DISPLAYS`) | `auto` | passed to `Intl.NumberFormat` |
| `notation` | `'standard' \| 'compact'` (`NumNotation`, listed in `NUM_NOTATIONS`) | `standard` | `compact` writes `1.2K`; the element then carries a `title` with the full standard-notation number |
| `id`, `title`, `lang`, `dir`, lower-case `data-*` | as on a `data` | none | the only caller attributes that reach the DOM; in compact notation `title` is not accepted (it is ignored and reported once), because Num writes its own; a non-string `title` and a caller `data-raw` (Num writes that itself) are dropped and reported |
| `className`, `ref` | as on a `data` | none | `ref` reaches the `<data>`; `className` is joined after the component's own |
| everything else (`children`, `style`, `role`, `aria-*`, `tabIndex`, event handlers, upper-case keys, markup injection, the element's own `value` attribute) | not props | none | dropped at run time, whatever the types said, and reported once in development; `children` is the formatted number and `style` is left out so the Intl `style` option is spelled `format` |

```tsx
<Num value={1234.5} format="currency" currency="EUR" locale="de-DE" />
<Num value={0.256} format="percent" maximumFractionDigits={1} />
<Num value={1_200_000} notation="compact" />
```

It never throws. A `value` that is not a finite number or a bigint (NaN, an infinity, a string), a missing currency or unit, a bad locale, an invalid `format`, `signDisplay` or `notation` at run time, or bad digit options render an en dash with the raw value in `data-raw` and no `value` attribute. Each instance reports ONCE in development, naming what happened (the en dash, the dropped props, an ignored compact title, a non-string title).

- **States covered**: each format, currency, unit, a locale, fraction digits, each sign display, standard and compact notation, a bigint, a value that cannot be formatted, a caller class, a ref, an attribute that is not allowed, a compact title.
- **Accessibility**: the formatted text is the accessible content; the `<data>` element adds no role. The en dash fallback carries no number, so the raw value is in `data-raw` for tooling, not for assistive technology.
- **Not checked here**: how a screen reader reads the formatted text in each locale; the shapes `Intl` gives in an engine without full locale data; whether tabular digits are supported (without them the digits are proportional: legible, not aligned).

## Divider

A static separator (WAI-ARIA `separator`, not focusable): an `<hr>` by default, which carries the implicit separator role. Vertical renders a `div` with `role="separator"` and `aria-orientation="vertical"`; horizontal omits `aria-orientation`, it being the default. The rule is drawn with the subtle border token and stays visible in forced-colours mode.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `orientation` | `'horizontal' \| 'vertical'` (`DividerOrientation`, listed in `DIVIDER_ORIENTATIONS`) | `horizontal` | an invalid value at run time falls back to `horizontal` and is reported once in development |
| `decorative` | `boolean` | `false` | a purely visual rule inside a group: a `div` with `role="none"`, no `aria-*`, and the `title` is dropped (a title on the none role would make it an unknown in real browsers) |
| `spacing` | `'none' \| 'sm' \| 'md' \| 'lg'` (`DividerSpacing`, listed in `DIVIDER_SPACINGS`) | `none` | the margin across the rule, from the stack (horizontal) or inline (vertical) spacing tokens; an invalid value falls back to `none` and is reported once |
| `id`, `title`, `lang`, `dir`, lower-case `data-*` | as on an `hr` | none | the only caller attributes that reach the DOM; `title` is dropped when `decorative` |
| `className`, `ref` | as on an `hr` (`ref` is a `Ref<HTMLElement>`) | none | `className` is joined after the component's own; `ref` reaches the element |
| everything else (`role`, `aria-*`, `tabIndex`, event handlers, `children`, `style`, markup injection) | not props | none | dropped at run time, whatever the types said, and reported once in development |

```tsx
<Divider />
<Divider orientation="vertical" spacing="md" />
<Divider decorative />
```

- **States covered**: horizontal and vertical, decorative, each spacing, an invalid orientation or spacing, an attribute that is not allowed, a data attribute, a title (kept, and dropped when decorative), a caller class, a ref.
- **Accessibility**: a horizontal rule is an `hr` with the implicit separator role; a vertical one is a `div` with the separator role and `aria-orientation="vertical"`; a decorative one has the none role and no separator semantics. A separator is static and has no accessible name, so none is asked for.
- **Not checked here**: how a screen reader announces a separator; the rule's height or width against a real layout (a vertical rule stretches only inside a flex or grid container with a cross size); contrast of the subtle border colour on the page.

## Form-control rules the stylesheets follow

- Logical properties only (`inline-size`, `margin-inline-start`, `padding-inline`, `inset-inline-start`, `text-align: start`),
  so a control mirrors in a right-to-left page. Enforced per stylesheet by `physicalFindings` (`test/css.ts`, run from
  `test/css-contract.test.ts`), which refuses: `margin-`, `padding-`, `border-` (with `-width`, `-style`, `-color`), `inset-`,
  `scroll-margin-` and `scroll-padding-` with `left` or `right`; the four physical corner radii (`border-top-left-radius` and
  the rest: use `border-start-start-radius` and its three siblings); bare `left` and `right`; and `text-align`, `float` or `clear`
  set to `left` or `right` (for example `margin-left` and `text-align: left`), and `text-align` set to a vendor-prefixed
  `-webkit-left` / `-moz-right` and the like. Shorthands are read too: a four-value `margin`, `padding`, `inset`,
  `scroll-margin`, `scroll-padding`, `border-width`, `border-style` or `border-color` whose second (right) and fourth (left)
  values differ (`margin: 0 0 0 1rem`), and a `border-radius` whose top-left and top-right corners differ, or whose bottom-left
  and bottom-right corners differ, on either side of the `/` (`4px 0 0 4px`; also the two- and three-value forms that
  set them apart, `4px 0` and `4px 0 2px`, which round one diagonal only). For the box shorthands the one-, two- and three-value
  forms are symmetric left to right by definition and pass, as does a four-value one with equal right and left. There is no exemption. Not refused: `top` / `bottom`, `width` / `height`.
- Direction without a direction selector, enforced per stylesheet by `directionFindings` (`test/css.ts`, run from
  `test/css-contract.test.ts`). Refused: a `:dir()` selector (a production build may lower it to a `:lang()` list, so the
  mirror would follow the page language, not the `dir` attribute: use `inset-inline-start`, `margin-inline-start` or flex
  layout); `translate` whose first (x) value is not a literal zero (`translate: 1px`, `translate: var(--x) 0`, `translate: 50% 0`);
  in `transform`, `translateX(a)`, `translate(a, ...)` and `translate3d(a, ...)` with `a` not a literal zero, and `matrix()` /
  `matrix3d()`. Not refused: `translate: none`, a literal-zero x with any y (`translate: 0 12px`, `translateY(2px)`), `rotate`,
  `scale`, `skew` (Button's spinner turns with `rotate`). One pinned exemption list (`X_AXIS_EXEMPTIONS`, selector + declaration +
  reason) exists and is empty: no shipped stylesheet needs an x-axis movement. A custom property whose VALUE holds an x-axis translate
  function (`--m: translateX(4px)`, then `transform: var(--m)`) is refused where it is DECLARED, by the same rule; a `transform` or `translate`
  that is only a `var(...)` is not followed, so the variable's own declaration is where it is caught (a variable declared outside this
  package's stylesheets is not seen). Also not refused: a physical x offset in `box-shadow` (`box-shadow: 4px 0 ...`), which this scan
  does not read.
- Direction selectors: an attribute selector on direction (`[dir="rtl"] .x`) is allowed by the scan. It is not lowered by a build, but it
  only matches under an explicit `dir` attribute on an ancestor (a page that gets its direction from the document language or from a
  parent's computed direction alone does not match it). It is a last resort: logical properties come first, and a rule that needs a
  direction selector at all should be written as a logical property or flex layout instead.
- Browser floor, computed and not written from memory. `test/browser-floor.ts` holds ONE table: each CSS feature the stylesheets use, the first
  stable desktop release with it (unprefixed) in Chrome, Edge, Firefox and Safari, a `role` and a `source` (`unverified`, or `verified: <date>`
  once a row is checked against the published compatibility data). `required` means the component breaks or misrenders without the feature
  (a dropped `:focus-visible` rule leaves no focus indicator; a dropped `:is()` rule leaves an svg at the browser's default replaced-element size); `enhancement` means
  the control stays usable and legible and the row's note names the fallback (`accent-color`: the platform's default accent; `gap`: items touch;
  `overflow-wrap: anywhere`: a long word overflows; `@media (forced-colors)`: it only matters in that mode). `test/browser-floor.test.ts` walks
  EVERY stylesheet under `src/` and requires every property, custom property, value function (`calc()`, `var()`, `min()`, `color-mix()`, ...),
  pseudo-class and pseudo-element, at-rule and media feature it finds to be in that table or in `UNIVERSAL`, the short list of features that
  every browser had at or before the computed floor (the test checks that rule against the versions written there): an unlisted property, selector part,
  value function, at-rule or media feature fails the test naming the stylesheet and the feature, so each one forces a decision about the floor.
  What the collector cannot classify is REFUSED, not guessed, and the stylesheets stay flat by rule: a rule nested inside a style rule (with or without
  `&`), an at-rule other than `@media` and `@keyframes`, and a media query outside the shape `[all|screen|print] and (name) and (name: value)` (`or`,
  `not`, `only`, a comma list, a range with `<` `>` `=`, nested parentheses) fail the same test, quoting the rule or the query. Not collected: the keywords of a property
  (`overflow-wrap: anywhere` is a row because it is newer than its property and is matched as that exact pair; a new keyword of a known property is
  not found), units, and selector parts other than pseudos, attribute selectors and combinators. The package imports no stylesheet from the
  theme (the components name its tokens with `var()` and the consumer loads the theme), so there is no theme stylesheet to walk; the test checks
  that no `.css` import leaves the package. The floor is the per-browser MAXIMUM over the `required` rows that a stylesheet uses, and a test compares
  the sentence below with the computed one, word for word, so it cannot drift:

  Computed browser floor: Chrome 88 (`:is()`), Edge 88 (`:is()`), Firefox 85 (`:focus-visible`), Safari 15.4 (`:focus-visible`).

  Why it matters for direction: the Switch's thumb sits at `inset-inline-start`, which mirrors correctly only when the consumer's build targets
  browsers that support logical insets NATIVELY. With an older target, the CSS tooling lowers `inset-inline-start` to `left` / `right` under a list of
  right-to-left languages (`:lang(ar)`, `:lang(he)`, ...), which follows the page language and not the `dir` attribute, and the direction defect
  returns: a page that sets `dir="rtl"` with `lang="en"` mirrors wrongly. A consumer sets its build's CSS target (a browserslist query, the
  bundler's `build.cssTarget`, or the CSS compiler's `targets`) to at least the floor above and checks that the built stylesheet still contains
  `inset-inline-start`, not `left` / `right` under `:lang()`. Desktop browsers only; rows marked `unverified` in the table have not been checked
  against the compatibility data.
- Focus-ring targets: a `:focus-visible` rule counts as a component's ring only when its target names a class of that component's own
  stylesheet (`ds-<name>`, `ds-<name>__part`, `ds-<name>--modifier`; `ds-icon-button` for `IconButton`), or of the stylesheet it documents
  as its source (`RING_SOURCES` in `test/css.ts`: `IconButton` draws no ring and uses Button's; `test/interactive.test.tsx` pins the exact value, so adding a source means editing BOTH files). A target that can match another component's
  elements (a negation such as `:not(.x)`, a bare attribute such as `[class]`, an element selector such as `button`, `*`, or an `:is()` list with
  such an item) is reported like the universal one, by `foreignFocusRings` (`test/css.ts`, run from `test/interactive.test.tsx`). A ring on a CHILD element of the component's own class (`.ds-menu a:focus-visible`) is reported too, because the target is its last compound (`a`): the way out is a class on that element, `.ds-menu__link:focus-visible`; the finding's message says so (`FOREIGN_RING_MESSAGE`).
- Forced colours: a stylesheet may use the query `(forced-colors: active)` and may not name a system colour (the grammar
  refuses them as named colours). So a state a fill carries must also be carried by a border or a position.
- The size of a control's box comes from `space.inline.lg` (1.5rem) and its height from `controlHeight`; no token is named for a
  checkbox box, which is why the spacing scale is used (the Button spinner does the same with `space.inline.md`).

## Adding a component

The repository suite (`scripts/tests/ds-ui-selftest.sh`, live section) follows these seven steps literally, with the `ExampleWidget`
below, in a scratch copy, and requires the result to be green. Every step is tagged with how it is checked, the suite
fails when the README's numbered steps and the steps the walk-through performs are not the same set, and it proves the walk
bites by breaking a block. Replace `ExampleWidget` by your name.

1. `src/components/<Name>/<Name>.tsx` (PascalCase directory): start from the native element, use a named export (never
   `export default`), import `./<Name>.css`, name classes `ds-<name>` with `--modifier` suffixes, assemble them with `cx`
   from `src/internal/cx.ts`, extend `ComponentPropsWithRef<'<element>'>`; `ref` is an ordinary prop in React 19. No `any`,
   no `as`, no `style`, no `dangerouslySetInnerHTML`, no `document`/`window` at module scope. A state the component owns
   (`aria-busy`, `aria-disabled`, `type`) goes AFTER `{...rest}`, so a caller prop cannot override it; the text guard has NO
   spread-order rule, the order is checked at run time by the owned-attribute test of step 4, on every element the
   caller's rest props land on. *Checked by: `test/guard.test.ts` and `tsc` for everything above except the spread order;
   `test/rendered.test.tsx` (the owned-attribute test of step 4) for the spread order.*
2. `src/components/<Name>/<Name>.css` (or `<Name>.module.css`): every colour, space, radius, font size, weight, line height,
   z-index and motion value is a `var(--ds-...)` the theme contract offers (see the token rule below). An interactive
   component (one whose rows render a control, see step 4) draws `:focus-visible` from `--ds-color-border-focus`; every `animation` / `transition` has an off-switch for
   the same selector under `@media (prefers-reduced-motion: reduce)`. Every CSS feature the stylesheet uses (property, value function, pseudo,
   at-rule, media feature) is a row of `FLOOR_TABLE` or an item of `UNIVERSAL` in `test/browser-floor.ts` (see "Browser floor"): a new feature is
   added there with its role, and the README's computed floor sentence is updated if it moves. *Checked by: `test/guard.test.ts`,
   `test/css-contract.test.ts`, `test/browser-floor.test.ts`, and `test/interactive.test.tsx` for the focus ring.*
3. `src/components/<Name>/<Name>.test.tsx`: line 1 is a provenance header; test with `@testing-library/react` and
   `@testing-library/user-event` only (no jsdom APIs). The import form that passes both vitest and `tsc` under `nodenext`
   is the NAMED export, `import { userEvent } from '@testing-library/user-event';` then `const user = userEvent.setup();`.
   The default import (`import userEvent from ...`) is refused by `tsc` with TS2339. An interactive component's test calls
   `expectAccessibleName` from `test/support/a11y.ts`. *Checked by: `test/guard.test.ts`, `tsc`, `vitest`, and `test/interactive.test.tsx` for the `expectAccessibleName` call.*
4. `test/rows/<Name>.rows.tsx`: export `rows`, one `Row` (`test/support/rendered.ts`) per interesting state of the
   component (default, each variant, disabled, loading, icon-only ...), and `callbacks`, made with
   `declareCallbacks<Props, NativeProps>()([...])`: every callback prop a row passes a spy for (an `on*` prop the component
   declares itself and the list lacks does not compile; an entry no row passes a spy for fails the test). Also export
   `overridable` (`Overridable`, `{}` when nothing is): per component, the attributes a caller MAY override, each with its
   reason, declared once; a row names them in its own `overridable: ['type']`, and the suite pins the count per component.
   Attributes the component owns are found by the test, not declared (see "Owned attributes" below): any `aria-*`,
   `disabled`, `type` or `role` on an element that receives the caller's rest props, that the row did not pass, must hold
   when the caller passes the opposite, or be one of the component's `overridable` attributes.
   `test/rendered.test.tsx` renders every row and fails on a positive `tabindex`, an autofocus, an `<img>` with no `alt`, an
   interactive element with an empty accessible name, a click, mouse, pointer, key or touch handler on any element under
   `document.body` that is not a button, link, form control or focusable widget role, and an owned attribute that a caller prop
   overrides. A component exported from the index with no row is red. A component is INTERACTIVE when any of its rows renders a CONTROL (`rendersInteractive`
   in `test/support/rendered.ts`): a native interactive element, an editable region (`contenteditable`), or anything with a `tabindex` of 0 or
   more, DISABLED OR NOT (a disabled button is still a button; `tabindex="-1"` does not count). It is decided from the rendered rows, never
   from the source text, and it is what puts the focus-ring rule and the `expectAccessibleName` rule on a component. Because the focus-ring
   rule walks only the controls a keyboard user can reach, an interactive component whose rows are ALL disabled has nothing walked: the
   finding `noEnabledRow` says "no enabled row" and the fix is to add the plain, enabled row. A row that puts a control of the CALLER's own
   inside the component (a button as a card's child) marks it `data-row-content` so it is not counted, but ONLY in a row of a CONTAINER
   component: the marker is honoured for the pinned set `CONTAINER_COMPONENTS` (today `['Card']`), `rowMarkerFindings` reports it anywhere else
   (another component's row, a prop of a component, a wrapper around a component other than the pinned `CONTENT_COMPONENTS`, today `['Button']`: the package's own control a consumer puts inside a card, whose own rows run every rule on it, so the Card row's control meets the minimum target size), and a test pins both lists (`test/row-content.test.tsx`). To add a container component, a
   maintainer edits that one list, `CONTAINER_COMPONENTS` in `test/support/rendered.ts`, and the list pinned in `test/interactive.test.tsx`
   (the test named "the container components, the only ones ..."): a visible, reviewed edit. *Checked by:
   `test/rendered.test.tsx` and `test/interactive.test.tsx`.*
5. Add the export to `src/index.ts`: the value and its props type, from `./components/<Name>/<Name>.tsx`. *Checked by:
   `test/guard.test.ts` (`component-not-exported`, `export-without-test`) and the row coverage of step 4.*
6. Document it in this README: a `## <Name>` section with all four parts (an API table, `**States covered**`, `**Accessibility**`
   and `**Not checked here**`) and its name and props type in the public-surface paragraph at the top. *Checked by:
   `test/components-readme.test.ts`, which runs the four-part check over EVERY component directory (read from `src/components`, no list of
   names). The only exemption is the walk-through's own scratch example while its directory holds exactly the files the blocks below create
   for it (`.tsx`, `.css`, `.test.tsx`: no extra file, none missing), each byte-identical to its block; a real component with the same name differs, so it needs its section.*
   The section needs text of its own: a section whose body is only a code fence counts as undocumented (the README is read with
   its fenced blocks removed).
7. Run `pnpm -F @ds-scope/ui typecheck` and `pnpm -F @ds-scope/ui test`. *Checked by: the walk-through runs both.*

The worked example, one labelled block per file (the label names the step it performs):

<!-- file: src/components/ExampleWidget/ExampleWidget.tsx step: 1 -->
```tsx
import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import './ExampleWidget.css';

export type ExampleWidgetProps = ComponentPropsWithRef<'hr'>;

export function ExampleWidget({ className, ref, ...rest }: ExampleWidgetProps) {
  return <hr {...rest} ref={ref} className={cx('ds-example-widget', className)} />;
}
```

<!-- file: src/components/ExampleWidget/ExampleWidget.css step: 2 -->
```css
.ds-example-widget {
  margin-block: var(--ds-space-stack-sm);
  margin-inline: 0;
  border: 0;
  border-block-start: var(--ds-border-width-thin) solid var(--ds-color-border-subtle);
}
```

<!-- file: src/components/ExampleWidget/ExampleWidget.test.tsx step: 3 -->
```tsx
// provenance: candidate; ttl: 2027-06-30; subject: ExampleWidget renders a native hr with the separator role and its class contract
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { ExampleWidget } from './ExampleWidget.tsx';

describe('ExampleWidget', () => {
  it('renders a native <hr> with the separator role and the class contract', () => {
    render(<ExampleWidget className="extra" />);
    const rule = screen.getByRole('separator');
    expect(rule.tagName).toBe('HR');
    expect(rule.className).toBe('ds-example-widget extra');
  });

  it('is not interactive: a click leaves it as it was', async () => {
    const user = userEvent.setup();
    render(<ExampleWidget />);
    const rule = screen.getByRole('separator');
    await user.click(rule);
    expect(rule.className).toBe('ds-example-widget');
  });
});
```

<!-- file: test/rows/ExampleWidget.rows.tsx step: 4 -->
```tsx
import type { ComponentPropsWithRef } from 'react';
import { ExampleWidget } from '../../src/index.ts';
import type { ExampleWidgetProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// An <hr> declares no callback of its own, so there is nothing to list, and a caller may override none of its attributes.
export const callbacks = declareCallbacks<ExampleWidgetProps, ComponentPropsWithRef<'hr'>>()([]);
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'ExampleWidget', state: 'default', render: () => <ExampleWidget /> },
  { component: 'ExampleWidget', state: 'with a caller class', render: () => <ExampleWidget className="extra" /> },
];
```

<!-- append: src/index.ts step: 5 -->
```ts
export { ExampleWidget } from './components/ExampleWidget/ExampleWidget.tsx';
export type { ExampleWidgetProps } from './components/ExampleWidget/ExampleWidget.tsx';
```

<!-- insert: README.md step: 6 -->
```md
Also `ExampleWidget` and its type `ExampleWidgetProps`.
```

<!-- append: README.md step: 6 -->
```md
## ExampleWidget

A native `<hr>`: a thematic break with the `separator` role, drawn as a thin rule from the theme's subtle border colour.

| Prop | Type | Default | Notes |
|---|---|---|---|
| `className` | `string` | none | joined after `ds-example-widget` |

- **States covered**: default, with a caller class.
- **Accessibility**: the native `<hr>` is announced as a separator; it takes no focus and no handler.
- **Not checked here**: contrast of the rule against the page.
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
  in a property that TAKES a colour (a named colour), in CSS or in a TypeScript string. Exempt: `transparent`,
  `currentcolor`, `inherit`, `none`. The properties that take a colour are an explicit list, `COLOUR_PROPS` in `test/css.ts`
  (`color`, `background`, `background-color`, `border*` and `border-*-color`, `outline`, `outline-color`, `fill`, `stroke`,
  `caret-color`, `accent-color`, `text-decoration*`, `column-rule*`, `stop-color`, `flood-color`, `lighting-color`,
  `box-shadow`, `text-shadow`, `scrollbar-color`, ...), not a prefix match: `stroke-linecap: round` and
  `outline-style: dashed` are not colours, and an unknown word in them is `raw-value`.
- `raw-length`: a number with `px`, `rem`, `em`, `vh`, `vw`, `ch`, `pt`, ... in CSS (also in an `@media` query: a breakpoint
  is a token or nothing) or in a TypeScript string. Exempt: `0` with any unit; `1px` only on the sizes and margins of the
  visually-hidden idiom (`width`, `height`, `inline-size`, `block-size`, their `min-`/`max-` forms, `margin*`), never on a
  border or an outline: those use `--ds-border-width-thin`. Percentages, angles (`360deg`) and `fr` are not lengths.
- `raw-duration`: a number with `ms` or `s`. Exempt: `0s`, `0ms`.
- `raw-number`: a bare non-zero number where it is a design value. Allowed only on `flex`, `flex-grow`, `flex-shrink`,
  `order`, `opacity`, `animation-iteration-count`, `aspect-ratio`, `column-count`, `tab-size`, `orphans`, `widows`,
  `line-clamp` and the opacity of `fill`/`stroke`, on the SVG geometry properties below, and as the factor of `*` or `/` inside `calc()`/`min()`/`max()`/
  `clamp()`, and inside `scale()`. NEVER `z-index`, `font-weight` or `line-height`: the contract has tokens for them.
  `opacity` is allowed because the contract has no opacity token.
- SVG geometry has its own row, `SVG_GEOMETRY_PROPS` in `test/css.ts`: `stroke-width`, `stroke-dasharray`,
  `stroke-dashoffset`, `stroke-miterlimit` take unitless numbers (SVG user units: `stroke-width: 2`, `stroke-dasharray: 25 100`).
  The contract has no stroke-width token; one that matches a border is also fine (`stroke-width: var(--ds-border-width-medium)`).
  A length there (`2px`) is `raw-length`. The line-cap and line-join keywords (`round`, `butt`, `miter`, `bevel`) and the fill
  rules (`nonzero`, `evenodd`) are in `KEYWORDS`.
- Two idioms that look like values and are allowed by name: `clip: rect(0 0 0 0)` (the function `rect(` is accepted on `clip`
  only, for the visually-hidden idiom; any other property is `raw-value`) and a `transition` / `transition-property` that
  names `display` or `overlay` with `allow-discrete`.
- A private variable is not a hiding place. A `--_x` declaration's value must obey the grammar of EVERY property where
  `var(--_x)` is used in the same file (directly or through another private variable): `--_z: 9999; z-index: var(--_z)` is
  `raw-number`, `--_w: 700; font-weight: var(--_w)` too, while `--_z: var(--ds-z-index-raised)` passes. A private variable that
  nothing reads is checked on its own value (a bare number is allowed there).
- The `1px` exemption does not reach into math: `calc(1px * 240)` and `calc(var(--_n) * 1px)` are `raw-length`; inside `calc`
  a length factor is a token, and a bare number is the factor only of `*` and `/`.
- `raw-value`: any other identifier, a `var()` fallback, a function outside the list, a string outside `content`/`quotes`,
  an at-rule other than `@media`, `@keyframes`, `@layer`, `@starting-style`.
- `important`: `!important`.
- `unknown-token`: `var(--ds-...)` naming a variable the theme contract does not offer (a typo, or a token a component may
  not use yet), or a custom property declared without the `--_` prefix.

Values that reach a style or a presentational attribute from TypeScript obey the same grammar: the `fill`, `stroke`,
`stop-color`, `flood-color`, `lighting-color`, `color` and `bgColor` attributes of a JSX element (`<path fill="red" />` is a
finding; `currentColor`, `none`, `url(#id)` and a `var(--ds-...)` are not) and any string or template chunk that reads as a
CSS declaration (`` `color: red` ``). The attribute's value must be a string literal that passes, or a conditional made only of
such literals (`fill={on ? 'currentColor' : 'none'}`; `undefined` is "no attribute"). An identifier, a call or any other
expression (`fill={RED}`, `fill={getFill()}`) is `raw-value`, "not checkable": use a class and CSS. `style` itself stays refused.

A structural keyword the table lacks. A new word a property legitimately takes (a new `display` value, an `object-fit`
keyword) is `raw-value` until it is added to `KEYWORDS` in `test/css.ts`, in the same change as the stylesheet that uses it;
nothing else is needed. Colour names can never be added: `test/guard.test.ts` ("no CSS named colour and no system colour is a
keyword") holds a list of every CSS named and system colour and fails when one of them is in `KEYWORDS`. The live selftest
(`scripts/tests/ds-ui-selftest.sh`, `DS_UI_LIVE=1`) performs it: a made-up keyword is a finding, with the `KEYWORDS` entry it is
green, and `red` in `KEYWORDS` is RED.

Other guard rules over `src/`: `dangerous-html` (`dangerouslySetInnerHTML`, `innerHTML`, `outerHTML`,
`insertAdjacentHTML`), `module-scope-global` (`document`, `window`, `navigator`, ... read while the module loads, so an
import is safe on a server), `default-export`, `react-fc` (`FC`, `FunctionComponent`), `any`, `type-assertion` (`as`
except `as const` and import/export renames), `non-null` (postfix `!`), `ts-directive` (`@ts-ignore`, `@ts-expect-error`,
`@ts-nocheck`), `inline-style` (a `style` prop or key; exempt only the `style:` option of an object literal passed directly to `Intl.<Name>(`), `intl-rebind` (`Intl` written as anything but `Intl.<Name>`: the string `Intl`, `.Intl`, `{ Intl: x }`, `namespace Intl`), `server-directive` (`use client`, `use server`,
`react-server-dom`), `unterminated-string`.

Structure rules: `component-files` (the three files exist, PascalCase directory), `component-not-exported` (an entry in
`src/index.ts`), `export-without-test` (an export whose test file does not exist), `css-not-imported`,
`accessible-name-call` (an interactive component's test calls `expectAccessibleName`; "interactive" is a native control or a
WIDGET role, the one list in `test/roles.ts` that the rendered-tree check also uses: `role="status"` or `role="tooltip"` does
not make a component interactive). `test/css-contract.test.ts` adds,
over parsed declarations (a last declaration without `;` counts): an interactive component has a `:focus-visible` rule
drawn from `--ds-color-border-focus`; any `outline`, `outline-style` or `outline-width` that removes the outline (`none`,
`0`, `0px`, a transparent colour, with or without `!important`) is judged by the EFFECTIVE outline of its selector, in cascade
order within the file (and the same at-rule context): a later declaration or a later rule of an equal selector wins, `!important`
beats a later plain one, a longhand overrides only its own part of an earlier shorthand. If the effective result is removed it
needs a focus-token `box-shadow` (also the effective one); `outline: <ring>; outline: none` and a later
`.x:focus-visible { outline-style: none }` are findings, `outline: none; outline: <ring>` is not. Selectors that merely look
alike (`.a` and `.a:hover`) are different selectors; the guard does not model specificity between them; any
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

Never write the literal. Two cases, and they differ.

**A value that a declaration can read through `var()`** (a size, a colour, a duration): add the token to the theme contract
first, then use it. The measured example is a new control height, `2xl`. In this order: (1) put the value in
`packages/tokens/src/json/dimensions.json` under `controlHeight`; (2) regenerate the tokens snapshot (`vitest run -u` in
`packages/tokens`: the test "css matches the reviewed snapshot" is red until you do, and the diff of the snapshot is the
review); (3) add the key to `contractShape` in `packages/theme/src/contract.ts` (`controlHeight: { ..., '2xl': null }`). Nothing
is filled in per theme: `light.ts` and `dark.ts` are `createTheme('light')` and `createTheme('dark')`, and `createTheme` reads
every value from the tokens package. The test that asks for the pair is `packages/theme/test/theme.test.ts`: with the contract
key and no token, the theme module refuses to build ("theme ... is missing contract keys: controlHeight.2xl") and the whole
file is red; with the token and no contract key nothing is offered to components. Only when both exist does
`var(--ds-control-height-2xl)` pass `unknown-token` in this package (`test/guard.test.ts`, "no stylesheet has a finding").
`Button`'s own test ("one size per controlHeight") then asks for the matching size, which is the contract working. The live
selftest performs exactly this on a scratch copy: the contract edit alone is RED in the theme tests, the token and the contract
together are green and the guard accepts the new variable.

**A breakpoint: component CSS has none.** `var()` is not valid inside a media query, so a token cannot be read there, and the
prelude grammar of `test/css.ts` refuses a size query outright (a number with a unit in a query is `raw-length`, and the word
`min-width` is not a word a query may use). The tokens package does hold `breakpoint.compact`, `medium` and `expanded`
(`packages/tokens/src/json/dimensions.json`), but they are NOT in the theme contract today, so no `--ds-breakpoint-*` variable
exists and nothing here can use them. What a component does instead: lay itself out from what it is given (intrinsic CSS:
`flex-wrap`, `grid` with `min()` / `clamp()` of tokens, logical properties), and leave "which layout at which viewport" to the
consumer, which owns the page and may use its own container or media queries around the component. A future route would be
a size query whose value the guard reads from those tokens; it does not exist, so do not write one.

Other cases the contract cannot express today: a mixed colour (`color-mix(...)` is `raw-colour`), a hairline that is not a
border, an opacity step (a bare number on `opacity` is allowed because there is no token, but a named step is better).
They follow the first case: token, snapshot, contract, then the variable.

## What is tested here, and what is not

Tested here, in jsdom (a DOM emulation, no browser): the element type and attributes, ARIA attributes, accessible name,
click and keyboard activation (Enter, Space) through `user-event`, focus order (`tab`), `disabled` and loading behaviour,
form submission, the class-name contract, the stylesheet text (focus-visible rule on a component whose rendered rows are focusable, token use), and, for every exported
component in every row state, the rendered tree: no positive `tabindex`, no autofocus, an `alt` on every image, a name on
every control, and, read from React's own props on EVERY element under `document.body` (portals and labels included), no
handler (every event base of the `EVENT_BASES` table of `test/roles.ts` times its `Capture` form: click, double and aux click,
context menu, mouse and pointer down/up/enter/leave/over/out, key down/up/press, touch start/end, the drag family and drop;
hover-only interactivity counts, since a tooltip trigger must be focusable anyway) on an element
outside the interactive set (a native `button`, `a[href]`, `input`, `select`, `textarea`, `summary`, or an element with a
widget role from `test/roles.ts` that also carries a `tabindex`). A `<div role="button">` with no `tabindex` is a finding
(it cannot take focus) and so is a key-only handler on `<div tabIndex={0}>` (no role). There is NO exception: a handler on a
wrapper for event delegation is a finding too. The handler walk is the rule; a click probe that presses every non-interactive
element in the row stays as a second check. The walk reads React's `__reactProps$...` key, found by prefix at run time;
`test/rendered.test.tsx` asserts the key exists on a known element and that the walk reports "props key was not found" when it
sees nothing, so a React release that removes it turns the suite red instead of the check quiet.

Two more checks per rows file (`test/rows/<Name>.rows.tsx`). Callbacks: the file exports `callbacks`, made with
`declareCallbacks<Props, NativeProps>()([...])`, and a row of the file passes a spy named for each entry. A component's OWN
callbacks are the `on*` keys of its props whose TYPE differs from the native element's prop of the same name, plus the keys the
native element has no prop for (a Tabs `onChange(index)` that replaces the native `onChange` is own); one the list lacks fails
to compile, and the test fails when an entry has no spy in any row. Function props that do not start with `on`
(`renderItem`, `filter`) are out of scope of this check.

**Owned attributes are found, not declared.** Each instance of the component in a row is rendered again with a unique probe
attribute (`data-ds-probe`) passed as a prop; the element(s) that carry it are where the component spreads the caller's rest
props, wherever they are mounted (a portal's content, a Dialog's inner panel, a Checkbox's input inside a label wrapper), not
only the root. A component that spreads rest onto NO element or onto SEVERAL is a finding, unless the row declares
`restLanding: { allow: 'none' | 'several', reason }`. On each element that receives the rest props, every `aria-*`, `disabled`,
`type` or `role` attribute the row did not pass is owned: the component is rendered with the caller passing the opposite, and
the owned value must hold. An attribute that points at another element (`aria-labelledby`, `aria-controls`, ...) holds a
generated id that differs on every mount, so it holds when the caller's value did not win. A caller may override an attribute
only if it is in the rows file's `overridable` table for the component (Button's `type` is a default; the count is pinned in
`test/rendered.test.tsx`). Dropping a lock, or spreading rest AFTER the component's own attributes, turns this red without
anyone having declared it. Fixtures: `test/composite.test.tsx` (a Dialog with the spread on its inner panel, a Checkbox with
its input in a label wrapper: the caller's props after the component's own attributes are red, before them are green).

**Type-level refusals** (a prop the component owns, a nameless Checkbox or Switch, an `Input` type outside the list) are
`@ts-expect-error` lines in `test/form-types.test.tsx`: `tsc` fails when one stops being an error. They sit outside `src/` because
the `ts-directive` guard rule refuses the directive there. JSX does not check a hyphenated attribute name, so the `aria-checked`
refusal is shown on the props type, not on an element.

## Overlays and composite widgets: the idioms the checks accept

The handler rule says a click or key handler belongs on a native control or a focusable widget. The Authoring Practices patterns
for dialogs, tabs and listboxes need more than that, so the rules know them. Components of these idioms are in
`test/fixtures/idioms.tsx` and rendered by `test/composite.test.tsx` through the same checks a real component's rows go
through.

- **Composite roles** (`COMPOSITE_ROLES` in `test/roles.ts`: `dialog`, `alertdialog`, `tablist`, `listbox`, `menu`, `menubar`,
  `grid`, `tree`, `treegrid`, `radiogroup`, `toolbar`). Pattern: the keyboard interface of a composite widget. Key events reach a
  container only from a focused descendant (or from itself when it holds focus), so an element with a composite role may carry
  `onKeyDown` and `onKeyUp` (and their `Capture` forms). A click or pointer handler on it stays a finding: a keyboard user
  cannot reach it.
- **The scrim** of a modal is `<button type="button" tabIndex={-1} aria-label="...">`, not a `div` with `onClick`: it is a native
  control, so it may take the click; `tabIndex={-1}` keeps it out of the tab order (the dialog has its own Close button).
- **Escape for a dialog** goes on the element with `role="dialog"`: `onKeyDown` there, with focus moved into the dialog when it
  opens (give the panel `tabIndex={-1}` and focus it). Pattern: Dialog (Modal). Focus that moves INTO an element with role
  `dialog` or `alertdialog` on mount is not reported as an autofocus mistake; focus moved on mount anywhere else still is. A
  `document.addEventListener('keydown', ...)` in an effect also works at run time, but no check can see it: do not use it.
- **Tabs**: a roving tabindex (`tabIndex` 0 on the selected tab, -1 on the others) and the arrow keys as `onKeyDown` on the
  `tablist` element, or on each tab. Pattern: Tabs.
- **Listbox with an active descendant** (also `tree`, `grid`, `menu`): the container has a composite role, `tabIndex={0}`
  and the `aria-activedescendant` prop (undefined while nothing is active: the prop counts, not the attribute). It then manages
  focus for its widget-role children (`option`, `treeitem`, `gridcell`, `menuitem`, `menuitemcheckbox`, `menuitemradio`, `tab`; `ACTIVE_DESCENDANT_CHILD_ROLES`):
  they need NO tabindex, MAY carry click and pointer handlers, and each MUST have an `id`; a set `aria-activedescendant` must be
  the id of a descendant. Pattern: managing focus in composites with `aria-activedescendant`. Without `aria-activedescendant`
  on a focusable container the children follow the roving rule (tabindex required).

Still impossible, and why: a click or pointer handler on a composite container itself (a dialog's backdrop as a `div`, a listbox
`ul`); any handler on a `div` or `span` that is not a native control and not a widget role with a tabindex; a click handler on
an `option` that has no tabindex and sits outside an active-descendant container; hover-only handlers on non-interactive elements. Each of these is an
interaction a keyboard user cannot reach.

Not checked here, so review these by hand: that an element with `role="dialog"` really is a dialog (the focus-on-mount
allowance applies to any element carrying that role), has an accessible name and `aria-modal`, and returns focus when it
closes; that a component keeps a caller's `aria-labelledby` or other id reference (only the component's OWN reference is
checked, and an attribute a row passes is not probed); that option ids are unique. Two idioms are not written up yet and
have no fixture: a menu button (move focus to the first `menuitem` when the USER opens it, never on mount: a row that starts
open is reported as focus moved on mount) and a tooltip (put the hover and focus handlers on the trigger element itself; a
bubble that must stay open while hovered has no legal handler position). A row whose component renders nothing (a closed
dialog) fails with "no root element": give the row an open state.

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
