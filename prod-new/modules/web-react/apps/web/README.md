# @ds-scope/web

The smallest real application that proves the web-react stack composes: ONE screen, an account summary, built from
`@ds-scope/api-client` (typed results from the backend), `@ds-scope/format` (display text from decimal strings),
`@ds-scope/ui` and `@ds-scope/theme` (components and tokens), and nothing else but React. It is a single-page app: a bundler
builds `index.html` and `src/main.tsx`; there is no server-side rendering, no server component and no `use client` directive.

The screen shows the account's display name and its balance, a `Refresh` button (the design system's `Button`), and one
live region that goes from loading to the value or to an error text.

## The layer rule: who may do what

| Work | Who may do it | How it is enforced |
|---|---|---|
| Call `fetch`, read a response body | `@ds-scope/api-client` only. The app hands the client a REFERENCE to the browser `fetch`, once, in `src/wiring.ts` (`globalThis.fetch.bind(globalThis)`); it never calls it | rule `fetch-reference` (an allow-list: that one shape in that one file) |
| Name an endpoint function (`getAccount`) | `src/wiring.ts` only. Everything else takes a `Source` (see the seam) and may take only `describeError` and `parseBase` as values from the client, plus any type | rule `endpoint-import` |
| Turn a decimal string into text | `@ds-scope/format` only: no `Intl`, no `toFixed`, no `toLocaleString`, no `Number(`, `parseFloat`, `parseInt` or `Math` | rules `format-api`, `float-coercion` |
| Style | tokens only: `var(--ds-...)` in a stylesheet, components from `@ds-scope/ui`; no `style` prop, no raw colour or length | rules `inline-style`, `raw-literal`, `raw-css` |
| Render a remote result | `DataView` only | `DataView` has four mandatory render props (a missing one does not compile) |
| Read the environment | `src/main.tsx` passes `import.meta.env` to `readConfig` in `src/config.ts`; nothing else reads it | rules `import-meta`, `secret-env-name` |

The importable module specifiers are an allow-list (rule `import-specifier`): `react`, `react-dom`, `react-dom/client`,
`@ds-scope/ui`, `@ds-scope/theme`, `@ds-scope/theme/css`, `@ds-scope/api-client`, `@ds-scope/format`, and the app's own
files (relative, with their extension). `import(` is refused (`dynamic-import`).

## The seam

Everything a screen knows about the backend is `Source` in `src/source.ts`: an object whose methods take the arguments and an
abort signal and return the client's typed result. A screen takes `source: Source` as a prop; there is no context and no global.
Tests pass a FAKE `Source` from `test/support/fakes.ts` (held-open calls the test resolves, never a network). The default
wiring to the real client, `createSource` in `src/wiring.ts`, is called from `src/main.tsx` and nowhere else, and no test
imports `main.tsx` or `wiring.ts` (the guard test checks that). So the real path (`globalThis.fetch.bind`, the base URL, the
timeout) is covered by `tsc` and by the production build, and is NOT executed by any test here.

## Data loading

`useRemote(fetcher)` in `src/useRemote.ts` is one small hook, not a library. It returns `{ status, value | error, reload }` where
`status` is `loading`, `ready` or `error`. Each request gets its own `AbortController` whose signal goes to the client; unmount
and a newer request abort it, and a response from a request that is no longer current is dropped, whatever order the answers
come in. A fetcher that REJECTS (the client never does) becomes the `bug` view instead of an unhandled rejection.

Why no server-state library (a query cache) in this slice: there is one screen and one read, so there is nothing yet to share,
deduplicate or invalidate; a cache adds a dependency, a provider and a second place where loading and error state live, and
every one of those would need its own guard. WHAT WOULD TRIGGER ONE: any of (a) two screens that show the same resource at the
same time and must agree, (b) a write (rename, delete) after which a read must be refreshed or rolled back, (c) a list that
pages or polls, (d) a need to keep stale data on screen while it revalidates. At that point adopt one library through the
catalog, keep `useRemote`'s `{ status, value, error, reload }` shape as the app's own hook over it, and keep every fetch inside
the api-client.

## `DataView`

`DataView` (`src/DataView.tsx`) takes the remote state and FIVE required props: `isEmpty`, `loading`, `empty`, `error`, `ready`.
Omitting any of them is a compile error (`test/DataView.test.tsx` holds one `@ts-expect-error` per prop; `tsc` is the test). It
owns the live region, so a screen cannot render a remote value outside it.

- `error` receives `{ error, view, retry }`. `view` is the client's `describeError` view (`offline`, `timeout`,
  `server-unavailable`, `not-found`, `forbidden`, `sign-in`, `rejected`, `unexpected-data`, `bug`, `cancelled`) and `retry` exists
  ONLY when the client says retrying can help (network failure, timeout, 408, 429, 5xx). `ErrorNotice` writes one text per view:
  could not reach the server, the server said no, and the response was not understood read differently. The `unexpected-data`
  text says the response was not understood and offers no retry. No text is read from the error or the response: a schema error
  never shows a path, a code or a value.
- EMPTY, for this screen: one account is there or it is an error, so the screen has NO empty state. It still writes `isEmpty={() => false}`
  and an `empty` branch, because a screen must decide; a list screen would say `isEmpty={(rows) => rows.length === 0}`.

## Accessibility

`App` renders the ONE `<main>` and the ONE `<h1>`; a screen renders a `<section>` labelled by its own `<h2>`. The live region is
`aria-live="polite"` with `aria-busy` while loading and stays mounted across the transition (a remounted region announces
nothing). `role="alert"` appears in an error text only. A retry moves focus to the live region first, because the button that was
clicked leaves the page; `Refresh` stays in place and uses the button's `loading` state, so it keeps focus. `test/App.test.tsx`
and `test/AccountSummary.test.tsx` assert these on the rendered tree.

## Configuration

The API base URL is `VITE_API_BASE_URL`, read at BUILD time by `src/config.ts` (`readConfig`), the only module that interprets
it. A missing, empty, malformed, credentialed, query-carrying or non-https value (plain http only for `localhost` and
`127.0.0.1`) gives a problem, and `src/main.tsx` then renders `StartupError`, a visible page, instead of the app. There is NO
default URL anywhere in `src/` (rule `url-literal` refuses a URL literal other than the two local origins). `.env.example` shows
the variable.

NO SECRET IS EVER IN THE BUNDLE. A `VITE_` variable is copied into the public bundle by design, so nothing secret may carry that
prefix; `vite.config.ts` sets no `envPrefix` and no `define` (the guard test refuses both); rule `secret-env-name` refuses any
identifier or string in `src/` that looks like a secret name (an upper-case name containing `KEY`, `SECRET`, `TOKEN` or `PASSWORD`);
`process` is not an allowed global. The live suite builds with a marker secret in an unprefixed environment variable and fails if
the marker appears in `dist/`, or if `dist/` carries a `sourceMappingURL`. This slice sends no credentials: `credentials: 'omit'`,
no header. Sign-in is a later task.

## The guard (`test/guard.test.ts`, `test/support/rules.ts`)

Twenty-two rules over the text of `src/` (the TypeScript is lexed so comments and strings are not code). Trust model: it guards
against mistakes by people and generators, not against a deliberate adversary: an alias built from string pieces gets past any
text recogniser. FIVE are ALLOW-LISTS: `import-specifier`, `endpoint-import`, `import-meta`, `fetch-reference`, `ambient-global`
(the browser and Node globals are a closed list, and a file may touch only the names listed for it: `document` in `main.tsx`,
`globalThis` in `wiring.ts`). The rest are DENY-LISTS of named APIs and literal shapes: `dynamic-import`, `network-api`
(`XMLHttpRequest`, `WebSocket`, `EventSource`, `sendBeacon`, ...), `storage` (`localStorage`, `sessionStorage`, cookies), `format-api`,
`float-coercion`, `dynamic-code` (`eval`, `Function`), `dangerous-html` (`dangerouslySetInnerHTML`, `innerHTML`, ...),
`inline-style`, `raw-literal`, `url-literal`, `secret-env-name`, `raw-css`, `type-assertion` (`as` other than `as const`), `any`,
`default-export`, `ts-directive`, `unterminated-string`. Each has a bad and a good fixture. The guard imports nothing from another
package: its lexer is a COPY of the api-client's `test/lexer.ts` (`test/support/lexer.ts`, with two changes for JSX written at its
head). Known limit: JSX text is not code, and an apostrophe in it looks like a string start, so the guard reports
`unterminated-string`; write the text without it. Also checked by the guard test: `index.html` (one module script, nothing inline), `vite.config.ts`, the manifest's
dependency set, and that no test imports the entry file or the wiring.

## Adding a screen

The repository suite (`scripts/tests/web-app-selftest.sh`, live section) follows these four steps literally, with a second
screen, `AccountName`, in a scratch copy, and requires the result to be green. The suite fails when the README's numbered steps
and the steps the walk-through performs are not the same set. Replace `AccountName` by your name.

1. `src/screens/<Name>.tsx`: a named export; props `{ source: Source; ... }`; load with `useRemote` over a `useCallback` of a
   `source` method; render ONLY through `DataView` with all five props (`isEmpty` included); take the error text from
   `ErrorNotice`; show money and dates only through `@ds-scope/format`; a `<section>` labelled by an `<h2>` with a unique id,
   never a `<main>` or an `<h1>`; user-facing text without an apostrophe. *Checked by: `tsc` (a missing prop does not compile),
   `test/guard.test.ts` (every rule above, over the new file).*
2. `test/<Name>.test.tsx`: line 1 is a provenance header; render the screen with `fakeSource()` from `test/support/fakes.ts`
   and cover loading, ready and at least one error; never import `src/wiring.ts` or `src/main.tsx`. *Checked by: `vitest`;
   `test/guard.test.ts` refuses a test that imports the entry or the wiring.*
3. Mount it: add `<Name source={source} accountId={accountId} />` inside the `<main>` of `src/App.tsx`. *Checked by:
   `test/App.test.tsx` (one main, one h1, every live region polite and one per section, an alert only on an error).*
4. Run `pnpm -F @ds-scope/web typecheck` and `pnpm -F @ds-scope/web test`. *Checked by: the walk-through runs both.*

The worked example, one labelled block per file (the label names the step it performs):

<!-- file: src/screens/AccountName.tsx step: 1 -->
```tsx
import { useCallback } from 'react';
import { DataView } from '../DataView.tsx';
import { ErrorNotice } from '../ErrorNotice.tsx';
import type { Source } from '../source.ts';
import { useRemote } from '../useRemote.ts';

export interface AccountNameProps {
  readonly source: Source;
  readonly accountId: number;
}

export function AccountName({ source, accountId }: AccountNameProps) {
  const load = useCallback((signal: AbortSignal) => source.getAccount(accountId, signal), [source, accountId]);
  const remote = useRemote(load);
  return (
    <section aria-labelledby="account-name-title">
      <h2 id="account-name-title">Account name</h2>
      <DataView
        remote={remote}
        isEmpty={() => false}
        loading={() => <p>Loading the name.</p>}
        empty={() => <p>There is no name to show.</p>}
        error={(info) => <ErrorNotice info={info} />}
        ready={(account) => <p>{account.displayName}</p>}
      />
    </section>
  );
}
```

<!-- file: test/AccountName.test.tsx step: 2 -->
```tsx
// provenance: candidate; ttl: 2027-06-30; subject: AccountName shows the display name once the source answers, and an error text when it does not
import { act, render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { AccountName } from '../src/screens/AccountName.tsx';
import { ACCOUNT, NETWORK, fail, fakeSource, ok } from './support/fakes.ts';

describe('AccountName', () => {
  it('loads, then shows the display name', async () => {
    const fake = fakeSource();
    render(<AccountName source={fake.source} accountId={4821} />);
    expect(screen.getByText('Loading the name.')).toBeTruthy();
    await act(async () => fake.calls[0]?.resolve(ok(ACCOUNT)));
    expect(screen.getByText('Operating account')).toBeTruthy();
  });

  it('shows an error text with a retry when the network fails', async () => {
    const fake = fakeSource();
    render(<AccountName source={fake.source} accountId={4821} />);
    await act(async () => fake.calls[0]?.resolve(fail(NETWORK)));
    expect(screen.getByRole('alert').textContent).toContain('Cannot reach the server');
    expect(screen.getByRole('button', { name: 'Try again' })).toBeTruthy();
  });
});
```

<!-- file: src/App.tsx step: 3 -->
```tsx
import { AccountName } from './screens/AccountName.tsx';
import { AccountSummary } from './screens/AccountSummary.tsx';
import type { Source } from './source.ts';

export interface AppProps {
  readonly source: Source;
  readonly accountId: number;
}

/** The page frame: the ONE `<main>` and the ONE `<h1>`. A screen renders a `<section>` with an `<h2>`, never either of these. */
export function App({ source, accountId }: AppProps) {
  return (
    <main className="web-app">
      <h1>Account summary</h1>
      <AccountSummary source={source} accountId={accountId} />
      <AccountName source={source} accountId={accountId} />
    </main>
  );
}
```

## What a DOM emulation cannot prove

The tests render in jsdom: a DOM emulation with no layout engine and no browser. It CANNOT prove: layout and overflow (a long display
name in a narrow column), the real focus ring and `:focus-visible` behaviour (jsdom moves `document.activeElement`, which is what
the retry test asserts, but draws nothing), colour contrast of the rendered page, what a screen reader says for the live region
(the attributes are asserted, the announcement is not), that the production bundle starts in a browser, the real `fetch` path
(`createSource` is not imported by any test), CORS, and the content security policy of a host. NOT VALIDATED here: a real browser.

## Not here yet

A router (the account id is a constant in `src/main.tsx`), a server-state library (trigger above), a lint tool, an end-to-end runner
and visual tests, a CSS framework, internationalisation beyond the one locale constant in `src/locale.ts`, sign-in and any
credential handling, error reporting, a content security policy header, a bundle-size budget, a service worker. Each is its
own later task; none is a dependency of this app yet.

## Decisions (checked against the package registry on 2026-11-29)

| Question | Choice | Why |
|---|---|---|
| Bundler | `vite` 8.3.8 (published 2026-11-11) | the stack's bundler; 8.4.0 (2026-11-26) is newer than the workspace's `minimumReleaseAge` (7 days), so the newest release older than that is 8.3.8 |
| React plugin | `@vitejs/plugin-react` 6.3.0 (published 2026-11-09) | needs `vite ^8`; its other peers (`oxc-transform-react`, `@rolldown/plugin-babel`, `babel-plugin-react-compiler`) are optional and not installed (no compiler in this slice) |
| React, DOM tests | the catalog's `react` 19.3.1, `react-dom` 19.3.1, `vitest` 5.1.1, `jsdom` 31.0.1 and the three Testing Library packages | already in the workspace catalog; nothing new |
| Tests and JSX | no plugin in `vitest.config.ts`; the tsconfig's `jsx: react-jsx` is enough | fewer moving parts in the test run |
| Source maps | off (`build.sourcemap: false`) | a production bundle carries no map and no `sourceMappingURL` |

Versions used to measure the app: Node 26.7.0, pnpm 10.34.3, TypeScript 7.0.2, `vite` 8.3.8, `react` 19.3.1, `vitest` 5.1.1.
The two catalog lines this app needs and the workspace file does not carry yet (the suite compares this block with the
workspace file and injects any missing line in its scratch copy only):

<!-- catalog-block -->
```
  "@vitejs/plugin-react": 6.3.0
  vite: 8.3.8
```

## Commands

`pnpm -F @ds-scope/web dev` serves the app (needs `VITE_API_BASE_URL`), `build` makes `dist/` (build `@ds-scope/theme` first: its
`build` script writes the stylesheet this app imports), `typecheck` runs `tsc -p tsconfig.json`, `test` runs `vitest run`.
