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
| Turn a decimal string into text | `@ds-scope/format` only: no `Intl`, no `toFixed`, no `toLocaleString`, no `Number(`, `parseFloat`, `parseInt` or `Math` (a page size needs none of them: see "When the guard refuses something legitimate") | rules `format-api`, `float-coercion` |
| Style | tokens only: `var(--ds-...)` in a stylesheet, components from `@ds-scope/ui`; no `style` prop, no raw colour or length | rules `inline-style`, `raw-literal`, `raw-css` |
| Render a remote result | `DataView` only. `useRemote` returns an OPAQUE `Remote` with no `value`, `status` or `error`; `DataView` opens it through `src/openRemote.ts`, and only `DataView.tsx` may import that file | the TYPE (`remote.value` does not compile: `test/opaque.test.tsx`, one `@ts-expect-error` per bypass) and rule `remote-open`; `DataView` has five mandatory render props (a missing one does not compile) |
| Read the environment | `src/main.tsx` reads each variable BY NAME (`import.meta.env.VITE_API_BASE_URL`) into the object it passes to `readConfig` in `src/config.ts`; nothing else reads it | rules `import-meta` (only in `main.tsx`, only `import.meta.env.<NAME>` for a NAME on the pinned list `ENV_NAMES`, never the whole object), `secret-env-name`; `src/env.d.ts` declares exactly those names (a test compares) |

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

```ts
useRemote<T>(
  key: string | readonly (string | number | boolean | null)[],
  fetcher: (signal: AbortSignal) => Promise<ParseResult<T>>,
): Remote<T>
```

`useRemote` in `src/useRemote.ts` is one small hook, not a library. It runs `fetcher` when the component mounts, when `key`
changes and when `reload` is called. It does NOT re-run because `fetcher` is a new function on every render: the latest
`fetcher` is kept in a ref and only the KEY decides, so an inline arrow is the normal, safe way to call it:
`useRemote(['account', accountId], (signal) => source.getAccount(accountId, signal))`.

HOW TO CHOOSE THE KEY: it names everything the request depends on, as primitives: a constant name first, then every argument
the fetcher reads (`['account', accountId]`, `['accounts', pageSize]`). The key identifies the request of ONE hook instance: it decides when THAT
hook runs its fetcher again. Two hooks that use the same key make two requests (nothing is shared or deduplicated between them). A
value the fetcher reads but the key leaves out is a STALE answer (the hook cannot see it; this is not caught by a tool, review it
by hand). A key that changes too often (a timestamp, a fresh object) makes a request on every render; the type allows only
strings, numbers, booleans and null.

Each request gets its own `AbortController` whose signal goes to the client; unmount, a new key and a reload abort it, and a
response from a request that is no longer current is dropped, whatever order the answers come in. The state is recorded WITH the
request it answers (key and reload round), and a state recorded for another request reads as loading: after a key change or a
reload the very next render is loading, never the old value. A fetcher that REJECTS (the client never does) or THROWS becomes
the `bug` view instead of an unhandled rejection or a crashed tree.

WHAT A SCREEN GETS: a `Remote<T>`, an opaque handle. Its PUBLIC surface is exactly two members: `isLoading` (a boolean, to
disable or mark a button while a request is in flight) and `reload` (to ask again). The value and the error are inside, reachable
only through `openRemote` (`src/openRemote.ts`), which only `DataView.tsx` may import (rule `remote-open`; `useRemote.ts` and
`openRemote.ts` are the only files that may import a VALUE from `src/remote.ts`, where the handle is built). So "a screen renders a
remote value only through `DataView`" is a compile-time fact: `remote.value`, `remote.status` and `remote.error` do not compile
(`test/opaque.test.tsx`). The `error` render prop gets `{ view, retry }` and NOT the error object, so a screen cannot print
`info.error` or `JSON.stringify` it either; `ErrorNotice` writes one text per view. What the type cannot stop: a `ready` callback
that copies the value into a variable outside it. Review that by hand.

A PAGED LIST IS NOT SUPPORTED BY THIS SLICE'S HOOK. `useRemote` holds ONE answer, and a screen cannot reach it outside `DataView`,
so a list that accumulates pages (load more by cursor) has nowhere to keep the earlier pages: the type design breaks exactly
there. Accumulating pages is trigger (c) below. The documented path is to adopt a server-state library, and that needs TWO edits
in the same change: add the package to the workspace catalog (and to this app's manifest as `catalog:`), AND add its module
specifier to `IMPORTABLE` in `test/support/rules.ts` (the guard's list of importable modules; the `allow-lists` test pins the
list). A screen that shows a single page, with an empty state and an error state, is fine (the worked example below).

Why no server-state library (a query cache) in this slice: there is one screen and one read, so there is nothing yet to share,
deduplicate or invalidate; a cache adds a dependency, a provider and a second place where loading and error state live, and
every one of those would need its own guard. WHAT WOULD TRIGGER ONE: any of (a) two screens that show the same resource at the
same time and must agree, (b) a write (rename, delete) after which a read must be refreshed or rolled back, (c) a list that
pages or polls, (d) a need to keep stale data on screen while it revalidates. At that point adopt one library through the
catalog and the guard's list (both places, above), keep `Remote`'s public surface as the app's own hook over it, and keep every
fetch inside the api-client.

## `DataView`

`DataView` (`src/DataView.tsx`) takes the `Remote` and FIVE required props: `isEmpty`, `loading`, `empty`, `error`, `ready`.
Omitting any of them is a compile error (`test/DataView.test.tsx` holds one `@ts-expect-error` per prop; `tsc` is the test). It
owns the live region and it is the only module that opens the handle, so a screen cannot render a remote value outside it.

- `error` receives `{ view, retry }`. `view` is the client's `describeError` view (`offline`, `timeout`,
  `server-unavailable`, `not-found`, `forbidden`, `sign-in`, `rejected`, `unexpected-data`, `bug`, `cancelled`) and `retry` exists
  ONLY when the client says retrying can help (network failure, timeout, 408, 429, 5xx). `ErrorNotice` writes one text per view:
  could not reach the server, the server said no, and the response was not understood read differently. The `unexpected-data`
  text says the response was not understood and offers no retry. No text is read from the error or the response: a schema error
  never shows a path, a code or a value, and the error object is not handed to a screen at all.
- EMPTY: a screen decides what empty means. A single account is there or it is an error, so `AccountSummary` has NO empty state; it
  still writes `isEmpty={() => false}` and an `empty` branch, because a screen must decide. A list screen says
  `isEmpty={(page) => page.items.length === 0}` and its `empty` branch is reachable (the worked example).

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

NO SECRET IS EVER IN THE BUNDLE, in the sense that follows, and no further. WHAT IS GUARANTEED: `src/main.tsx` reads each build
variable BY NAME (`readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL })`), so the bundler inlines only the names
written there: a variable that merely exists in the build environment with the exposure prefix, and that no code names, is NOT in
`dist/` (the live suite plants one and checks; passing the whole `import.meta.env` object would inline every one of them, and
rule `import-meta` refuses that shape and the spread, iteration, destructuring and computed forms). A variable WITHOUT the prefix
is never exposed (`vite.config.ts` sets no `envPrefix` and no `define`; the guard test refuses both); `process` is not an allowed
global; `dist/` carries no `sourceMappingURL`. WHAT IS NOT: a variable the code DOES reference by name is in the bundle by
design, whatever it holds. Never put a secret in one. The guard refuses a name that LOOKS like a secret (rule `secret-env-name`:
an upper-case identifier or string in `src/` containing `KEY`, `SECRET`, `TOKEN` or `PASSWORD`), which is a recogniser of names:
a secret named `VITE_API_CREDENTIAL` passes it. The pinned list of names the app may read is `ENV_NAMES` in
`test/support/rules.ts` (one today); adding a name means adding it there, to `src/env.d.ts` (a test compares the two) and to
`.env.example`. This slice sends no credentials: `credentials: 'omit'`, no header. Sign-in is a later task.

## The guard (`test/guard.test.ts`, `test/support/rules.ts`)

Twenty-seven rules over the text of `src/` (the TypeScript is lexed so comments, strings and JSX text are not code). Trust model: it
guards against mistakes by people and generators, not against a deliberate adversary: an alias built from string pieces gets past
any text recogniser. SIX are ALLOW-LISTS: `import-specifier`, `endpoint-import`, `import-meta`, `fetch-reference`,
`ambient-global`, `remote-open`. `remote-open` compares the FULL path relative to `src/` (`DataView.tsx` may import
`openRemote.ts`; a copy at `screens/x/DataView.tsx` may not). `ambient-global` is an allow-list of names: a FREE identifier used as
a value (called, read with `.`, constructed, returned, spread, or standing alone after `=`, `(`, `,` and the like) must be on
`APP_GLOBALS` in `test/support/rules.ts`, each entry with its reason, or on the file's own list (`document` in `main.tsx`,
`globalThis` in `wiring.ts`); anything else (`open(u)`, `top.location`, `console.log`, `setInterval`, `setTimeout`, `new Image()`)
is a finding. WHAT THE APPROXIMATION IS: the lexer is not a parser, so "free" is a recogniser over tokens, not scope analysis. A
name is DECLARED when anywhere in the file it is imported, follows `function` / `class` / `interface` / `type` / `enum`, is a
member of an `enum` body, sits between `const` / `let` / `var` and the next `=`, is inside a parameter list or is a lone arrow
parameter; a label before `:` at the start of a statement is a declaration too. Its REAL LIMITS: it over-declares, so a
parameter or variable that shadows a global (`window`, `open`, `history`, `name`) hides a real use of that global ELSEWHERE in the
same file (do not shadow a global); it can still report a name in a type or declaration position it does not recognise (change
that line, or give it an `ALLOW` entry); and it judges a name by its position, so a use in an unusual position is not seen. JSX
text is not code: the lexer makes everything between an element's tags, up to the next `<` or `{`, ONE text token, so prose with
commas, parentheses, `!`, `?`, `;`, dashes, entities and apostrophes raises nothing, and a spaced hyphen in prose is not a minus.
The rest are DENY-LISTS of named APIs and literal shapes: `dynamic-import`, `network-api` (`XMLHttpRequest`, `WebSocket`,
`EventSource`, `sendBeacon`, ...), `storage` (`localStorage`, `sessionStorage`, cookies), `format-api`, `float-coercion`
(`Number`, `parseFloat`, `parseInt`, `Math`: strict by default, because a text rule cannot tell money from a page size),
`arithmetic` (any `+x`, `x * 1`, `x - 0`, `x / y`, `%`, `++`, `+=`, `a-b` on a non-literal operand, and a binary `+` unless one
side is a string: row numbers need none, an `<ol>` numbers its items; the reload counter's `r + 1` is an `ALLOW` entry),
`dynamic-code` (`eval`, `Function`), `dangerous-html` (`dangerouslySetInnerHTML`, `innerHTML`, `srcdoc` and `srcDoc`, ...),
`blank-target` (`target` other than `_self` without `rel="noopener"` in the same tag), `url-expression` (`src`, `href`, `action`,
... given an expression, or assigned from code: a URL in markup is a string literal, or the whole expression is ONE call of a
helper on `URL_HELPERS` with a string-literal path: `appPath`), `inline-style`, `raw-literal`, `url-literal`, `secret-env-name`,
`raw-css`, `type-assertion` (`as` other than `as const`), `any`, `default-export`, `ts-directive`, `unterminated-string`, `unterminated-jsx` (the lexer
could not read the file to its end: a `<` it took for a JSX element never closes, so what follows was NOT checked. Three findings
share the rule: at the end of the file, the finding sits on the line of that `<`; for a line of JSX text that has the shape of a
statement it sits ON the statement line and names the `<` line in its text; for a closing tag that does not match (`<div>x</dv>`)
it sits on the closing tag and names the line of the element it should close). Each has a bad and a good fixture. Every finding says what matched, why the rule exists and the two ways forward (change the code, or
an `ALLOW` entry). The guard imports nothing from another package: its lexer is a COPY of the api-client's `test/lexer.ts`
(`test/support/lexer.ts`), extended to tokenise JSX; the heuristic that tells a tag from a comparison or a generic (by the
previous token, and no JSX at all inside a `type` or `interface` statement) and its known limits are written at its head. A
wrong guess that leaves an element open is a finding (`unterminated-jsx`), never silence. In a `.ts` file there is no JSX. Also checked by the guard test:
`index.html` (one module script, nothing inline, a `lang` attribute and a title), `vite.config.ts`, the manifest's dependency
set, and that no test imports the entry file or the wiring (matched by the resolved module name, any quote style, with or
without the extension). The guard's lists are PINNED by one test ("the guard's lists are exactly these"): `APP_GLOBALS` (the
sorted names, which fix the size), `URL_LITERALS`, `URL_HELPERS`, `IMPORTABLE`, `ENV_NAMES`, `CLIENT_VALUES`, `REMOTE_MAKERS`, `REMOTE_OPENERS`
and the per-file names, so an addition shows in two places.

### What catches which silent mistake

| Mistake | Caught by |
|---|---|
| a remote value rendered outside `DataView` (`{earlier.map(...)}`, `remote.value`) | the type: `Remote` has no `value`; `test/opaque.test.tsx` |
| `info.error.<anything>` or `JSON.stringify(info.error)` in a screen | the type: `ErrorInfo` has no `error` |
| every exposed build variable shipped in the bundle (`readConfig(import.meta.env)`) | rule `import-meta`; the live build check (an unreferenced exposed variable must be absent) |
| an inline arrow fetcher looping forever; a stale value for a new key; a fetcher that throws | `useRemote`'s key and recorded state; `test/useRemote.test.tsx` |
| `top.location.href = u`, `open(u)`, `new Image().src = u`, `console.log(value)`, `setInterval(...)` | rule `ambient-global` (allow-list) |
| `+amount > 0`, `amount * 1` | rule `arithmetic` |
| `<iframe srcDoc={...}>` | rule `dangerous-html` |
| `target="_blank"` without `rel="noopener"`; a URL from an expression in `src` / `href` | rules `blank-target`, `url-expression` |
| a test importing the wiring or the entry file | the guard test, by resolved module name |

NOT CAUGHT, review by hand: rendering a raw decimal (`{account.balance.amount}`) or hand-formatting it
(`` `${amount} ${currency}` ``): the client's money type is a plain string pair, and branding it would mean re-mapping every value
in `src/wiring.ts` (the client is not changed from here); a list rendered without `key`; a `ready` callback that stores the value
outside itself; a key that leaves out an argument the fetcher reads; a secret in a variable named without a secret-looking word.

## When the guard refuses something legitimate

The guard is strict by default, so an ordinary need can be refused. The message names what matched, why the rule exists, and the
two ways forward. The procedure is the same for every rule, and the live suite performs it (a line using `Math.min` on a page
size is a finding; with its `ALLOW` entry and the count bumped it is green; an entry without the bump is RED; the bump without
an entry is RED):

1. CHANGE THE CODE first. A page size needs no number: a `<select>` over the fixed strings `'10'`, `'25'`, `'50'`, and a check
   that the chosen string is one of them (`PAGE_SIZES.some((size) => size === value)`), so `Math.min`, `parseInt(size, 10)` and
   `Number.isInteger` never appear. Row numbers: an `<ol>`, not `index + 1`. Plural: `count === 1 ? '' : 's'` is a comparison.
2. A FREE NAME the app really needs (`setTimeout`, `clearTimeout`, `URLSearchParams`, `String`, `Array`, `crypto`): add it to
   `APP_GLOBALS` in `test/support/rules.ts` WITH a reason (`name: 'why this file needs it'`), and add it to the sorted list in
   the test "the guard's lists are exactly these" (the one pin of that list, so the diff shows the addition twice). The entry must be
   used somewhere in `src/` (a test refuses an entry nobody uses).
3. ONE LINE a rule refuses and the code cannot avoid (a `Math.min` on a value that is NOT money): add an entry to `ALLOW` in
   `test/support/rules.ts`: `{ file: 'screens/Pager.tsx', rule: 'float-coercion', text: '<the exact trimmed source line>', why: '<the
   reason: at least twenty characters and three words, not a placeholder such as `todo`>' }`, and raise `ALLOW_COUNT` in `test/guard.test.ts` by one, in the same change. An entry
   covers ONE line of ONE file for ONE rule. Refused: an entry whose line no longer produces the finding (STALE: delete it and
   lower the count), an entry without a reason, an entry added without the bump, the bump without an entry. A line that two rules refuse needs one entry per rule.
4. A LINK. In-app, with a value: `href={appPath('/accounts/{id}', { id })}` (`src/appPath.ts`: each parameter fills one `{name}`
   as one path segment, encoded; a value that would leave the segment, that is empty, `.` or `..` throws, and so does a template
   that is not one absolute path). The call must be the WHOLE expression and its path a string literal; an in-app link with no
   value is a plain literal (`href="/accounts"`). External: add the ORIGIN (`https://docs.example.org`, no path) to
   `URL_LITERALS`, with the pin updated in the same test; any path under a listed origin is then accepted. STATIC ASSETS
   (`import logo from './logo.svg'`, `src={logo}`) are NOT supported in this slice: no asset import is on `IMPORTABLE`, the
   import rule accepts only `.ts`, `.tsx` and `.css` from the app's own files, and `src={logo}` is an expression. Adding them
   means: a module declaration for the extension next to `css.d.ts`, the extension in the relative-import rule, a `url-expression`
   exception for a name imported from such a file, and a build assertion that the asset is emitted (not inlined) and referenced.
4b. TEXT THAT LOOKS LIKE CODE. The finding `unterminated-jsx` on a line inside JSX text, saying "this line inside JSX text looks like
    a statement", has two causes: an element opened at the named line really never closed (close it), or the line is ordinary copy
    that has the shape of a statement on a continuation line (`type A = admin, owner or guest`, or `const x = 1` in a `<pre>`). The workaround is a string expression: `{'type A = admin, owner or guest'}`. Plain
    prose that only STARTS with a keyword (`import contacts from a CSV file.`, `export your data`, `function keys (F1 to F12)`) is
    not refused: the guard needs the shape of code (`import x from '…'`, `export const x =`, `function f(…) {`, `type X =`, `class X {`).
5. Run `pnpm test`; the guard test names every remaining finding, every stale entry and every count that does not match.

## Adding a screen

The repository suite (`scripts/tests/web-app-selftest.sh`, live section) follows these five steps literally, with a second
screen, `AccountList`, in a scratch copy, and requires the result to be green. The second screen reads an endpoint the first
one does not (the api-client's list endpoint), so step 1 is performed too. The suite fails when the README's numbered steps and
the steps the walk-through performs are not the same set. Replace `AccountList` by your name. Step 1 applies only when the
screen reads something no `Source` method returns yet; skip it when it does not.

1. A screen that reads something new: add the method to `Source` (`src/source.ts`), map it to the client's endpoint function in
   `src/wiring.ts` (the one file that names an endpoint function), and add its fake to `fakeSource()` in
   `test/support/fakes.ts` (a held-open call the test resolves). A test that builds a `Source` by hand spreads `fakeSource().source`
   first, so a new method does not break it. *Checked by: `tsc` (`createSource` must return a complete
   `Source`, and every test that builds one through `fakeSource` must still compile), rule `endpoint-import` over `src/`.*
2. `src/screens/<Name>.tsx`: a named export; props `{ source: Source; ... }`; load with `useRemote(key, (signal) => ...)` where
   the key names everything the request depends on (see Data loading); render ONLY through `DataView` with all five props
   (`isEmpty` included, and an `empty` branch that is reachable when the screen can be empty); take the error text from
   `ErrorNotice`; show money and dates only through `@ds-scope/format`; a `<section>` labelled by an `<h2>` with a unique id,
   never a `<main>` or an `<h1>`; user-facing text. A list shows ONE page: accumulating pages is not
   supported (Data loading says what to do instead). *Checked by: `tsc` (a missing prop does not compile, and neither does
   `remote.value`), `test/guard.test.ts` (every rule above, over the new file).*
3. `test/<Name>.test.tsx`: line 1 is a provenance header; render the screen with `fakeSource()` from `test/support/fakes.ts`
   and cover loading, ready, empty (when reachable) and at least one error; never import `src/wiring.ts` or `src/main.tsx`.
   *Checked by: `vitest`; `test/guard.test.ts` refuses a test that imports the entry or the wiring.*
4. Mount it: add `<Name source={source} />` inside the `<main>` of `src/App.tsx`. *Checked by: `test/App.test.tsx` (one main, one
   h1, every live region polite and one per section, an alert only on an error).*
5. Run `pnpm -F @ds-scope/web typecheck` and `pnpm -F @ds-scope/web test`. *Checked by: the walk-through runs both.*

The worked example, one labelled block per file (the label names the step it performs). Each of the first three blocks is the
shipped file plus the new lines (a test keeps them in step):

<!-- file: src/source.ts step: 1 -->
```ts
import type { Account, PageOf, ParseResult } from '@ds-scope/api-client';
/**
 * THE SEAM. Everything a screen knows about the backend is this interface: screens take a `Source` as a prop, tests pass a
 * fake, `src/wiring.ts` builds the real one over `@ds-scope/api-client`. A screen never imports an endpoint function.
 * Each method takes the abort signal and returns the client's typed result; none of them rejects.
 */
export interface Source {
  readonly getAccount: (id: number, signal: AbortSignal) => Promise<ParseResult<Account>>;
  readonly listAccounts: (query: { readonly limit: number }, signal: AbortSignal) => Promise<ParseResult<PageOf<Account>>>;
}
```

<!-- file: src/wiring.ts step: 1 -->
```ts
import { getAccount, listAccounts } from '@ds-scope/api-client';
import type { ClientConfig } from '@ds-scope/api-client';
import { REQUEST_TIMEOUT_MS } from './config.ts';
import type { AppConfig } from './config.ts';
import type { Source } from './source.ts';
/**
 * The default wiring: the ONE file that names an endpoint function and hands the browser's `fetch` to the client. The client
 * takes `fetch` as an injected dependency; this file passes a REFERENCE (`globalThis.fetch.bind(globalThis)`), it never calls it.
 * The guard allows that one member read here and nowhere else. Tests never import this file: they pass a fake `Source`.
 * No credentials, no token, no cookie: this slice has no sign-in.
 */
export function createSource(config: AppConfig): Source {
  const client: ClientConfig = {
    baseUrl: config.apiBaseUrl,
    fetch: globalThis.fetch.bind(globalThis),
    credentials: 'omit',
    headers: {},
    timeoutMs: REQUEST_TIMEOUT_MS,
  };
  return {
    getAccount: (id, signal) => getAccount(client, id, { signal }),
    listAccounts: (query, signal) => listAccounts(client, query, { signal }),
  };
}
```

<!-- file: test/support/fakes.ts step: 1 -->
```ts
import type { Account, ApiError, PageOf, ParseResult } from '@ds-scope/api-client';
import type { Source } from '../../src/source.ts';

/** The shape of the api-client's account-get.200 fixture (a decimal STRING with trailing zeros, a currency code). */
export const ACCOUNT: Account = {
  id: 4821,
  displayName: 'Operating account',
  balance: { amount: '1234567.8900', currency: 'EUR' },
  updatedAt: '2026-11-24T09:14:06.512Z',
};

/** PAGE: one page of the list endpoint, two accounts and no next cursor. */
export const PAGE: PageOf<Account> = { items: [ACCOUNT, { ...ACCOUNT, id: 4822, displayName: 'Savings account' }], page: { limit: 20, total: 2, nextCursor: null } };

const ENDPOINT = 'GET /accounts/{accountId}';
export const NETWORK: ApiError = { kind: 'network', endpoint: ENDPOINT, reason: 'failed' };
export const TIMEOUT: ApiError = { kind: 'network', endpoint: ENDPOINT, reason: 'timeout' };
export const SCHEMA: ApiError = { kind: 'schema', endpoint: ENDPOINT, requestId: 'req-1', issues: [{ path: '$.balance.amount', code: 'format' }] };
export const http = (status: number): ApiError => ({ kind: 'http', endpoint: ENDPOINT, requestId: 'req-1', status });

export const ok = <T>(value: T): ParseResult<T> => ({ ok: true, value });
export const fail = (error: ApiError): ParseResult<never> => ({ ok: false, error });

/** One call of a fake endpoint, held open: the test decides when and how it ends. Nothing here touches a network. */
export interface Pending<T> {
  readonly id: number;
  readonly signal: AbortSignal;
  readonly resolve: (result: ParseResult<T>) => void;
  readonly reject: (reason: unknown) => void;
}

export function controllable<T>(): { readonly fetcher: (signal: AbortSignal) => Promise<ParseResult<T>>; readonly calls: Pending<T>[] } {
  const calls: Pending<T>[] = [];
  return {
    calls,
    fetcher: (signal) => new Promise((resolve, reject) => void calls.push({ id: 0, signal, resolve, reject })),
  };
}

/** A fake `Source`: every `getAccount` call is recorded with its id and held open. */
export function fakeSource(): {
  readonly source: Source;
  readonly calls: Pending<Account>[];
  readonly listCalls: Pending<PageOf<Account>>[];
} {
  const calls: Pending<Account>[] = [];
  const listCalls: Pending<PageOf<Account>>[] = [];
  const source: Source = {
    getAccount: (id, signal) => new Promise((resolve, reject) => void calls.push({ id, signal, resolve, reject })),
    listAccounts: (query, signal) => new Promise((resolve, reject) => void listCalls.push({ id: query.limit, signal, resolve, reject })),
  };
  return {
    source,
    calls,
    listCalls,
  };
}
```

<!-- file: src/screens/AccountList.tsx step: 2 -->
```tsx
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import { Button } from '@ds-scope/ui';
import { DataView } from '../DataView.tsx';
import { ErrorNotice } from '../ErrorNotice.tsx';
import { LOCALE } from '../locale.ts';
import type { Source } from '../source.ts';
import { useRemote } from '../useRemote.ts';

/** The first page only: this slice's hook holds one answer, so there is no load more (see Data loading). */
const PAGE_SIZE = 20;

export interface AccountListProps {
  readonly source: Source;
}

export function AccountList({ source }: AccountListProps) {
  const remote = useRemote(['accounts', PAGE_SIZE], (signal) => source.listAccounts({ limit: PAGE_SIZE }, signal));
  return (
    <section aria-labelledby="account-list-title">
      <h2 id="account-list-title">Accounts</h2>
      <Button variant="secondary" loading={remote.isLoading} onClick={remote.reload}>
        Reload list
      </Button>
      <DataView
        remote={remote}
        isEmpty={(page) => page.items.length === 0}
        loading={() => <p>Loading the accounts.</p>}
        empty={() => <p>There are no accounts to show.</p>}
        error={(info) => <ErrorNotice info={info} />}
        ready={(page) => (
          <ul>
            {page.items.map((account) => (
              <li key={account.id}>
                <span>{account.displayName}</span> <span>{orPlaceholder(formatMoney(account.balance.amount, account.balance.currency, { locale: LOCALE }))}</span>
              </li>
            ))}
          </ul>
        )}
      />
    </section>
  );
}
```

<!-- file: test/AccountList.test.tsx step: 3 -->
```tsx
// provenance: candidate; ttl: 2027-06-30; subject: AccountList asks for one page, shows a row per account, says so when the page is empty, and shows an error text with a working retry
import { act, render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { AccountList } from '../src/screens/AccountList.tsx';
import { NETWORK, PAGE, fail, fakeSource, ok } from './support/fakes.ts';

describe('AccountList', () => {
  it('asks the source for one page of twenty, with an abort signal', () => {
    const fake = fakeSource();
    render(<AccountList source={fake.source} />);
    expect(fake.listCalls).toHaveLength(1);
    expect(fake.listCalls[0]?.id).toBe(20);
    expect(fake.listCalls[0]?.signal.aborted).toBe(false);
    expect(screen.getByText('Loading the accounts.')).toBeTruthy();
  });

  it('ready: one row per account', async () => {
    const fake = fakeSource();
    render(<AccountList source={fake.source} />);
    await act(async () => fake.listCalls[0]?.resolve(ok(PAGE)));
    expect(screen.getAllByRole('listitem')).toHaveLength(2);
    expect(screen.getByText('Operating account')).toBeTruthy();
    expect(screen.getByText('Savings account')).toBeTruthy();
  });

  it('empty: an empty page says so, with no rows', async () => {
    const fake = fakeSource();
    render(<AccountList source={fake.source} />);
    await act(async () => fake.listCalls[0]?.resolve(ok({ ...PAGE, items: [] })));
    expect(screen.getByText('There are no accounts to show.')).toBeTruthy();
    expect(screen.queryAllByRole('listitem')).toHaveLength(0);
  });

  it('error: its own text and a retry that asks again', async () => {
    const fake = fakeSource();
    const user = userEvent.setup();
    render(<AccountList source={fake.source} />);
    await act(async () => fake.listCalls[0]?.resolve(fail(NETWORK)));
    expect(screen.getByRole('alert').textContent).toContain('Cannot reach the server');
    await user.click(screen.getByRole('button', { name: 'Try again' }));
    expect(fake.listCalls).toHaveLength(2);
    await act(async () => fake.listCalls[1]?.resolve(ok(PAGE)));
    expect(screen.getAllByRole('listitem')).toHaveLength(2);
  });
});
```

<!-- file: src/App.tsx step: 4 -->
```tsx
import { AccountList } from './screens/AccountList.tsx';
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
      <AccountList source={source} />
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

A router (the account id is a constant in `src/main.tsx`), a server-state library (trigger above), a lint tool, visual tests, a
CSS framework, internationalisation beyond the one locale constant in `src/locale.ts`, sign-in and any credential handling, error
reporting, a content security policy header, a bundle-size budget, a service worker. The browser test tier (next section) is here;
what it still lacks is listed at its end. Each is its own later task; none is a dependency of this app yet.

## Browser tests

`e2e/` is a second test tier that runs the PRODUCTION build in a real browser (one engine) at three viewport classes
(narrow 360 px, medium 768 px, wide 1280 px) under the light colour scheme, plus a fourth project, `narrow-dark`, that runs the same
flows at 360 px under `prefers-color-scheme: dark` (the theme ships a dark palette, which no width class would show; the overflow, console
and scan guards run there too). It is not part of `test`: the unit tests stay fast and browser-free.

What it proves that the DOM emulation above could not: the bundle starts in a browser; the real `fetch` path and CORS work across
two origins (`createSource` is exercised); the error states appear for REAL failures (a dropped connection, real 404 and 502
answers), not for a fake source; the layout does not overflow sideways at the three widths in any state; every state passes the
accessibility scan described below, at the three widths; a retry works with the keyboard; the page makes no request outside the two local origins; the browser logs no console error and no uncaught error.
What it does NOT prove: any other browser engine, real assistive technology (the live region's attributes and its persistence are
asserted, what a screen reader says is not), visual appearance (colours, spacing, fonts are not compared; only the contrast the scan can compute is checked), everything
the scan cannot decide (see below), or behaviour against the real service.

How it works. The runner builds the app twice (`vite build`, once WITH `VITE_API_BASE_URL` pointing at the fake API and once
WITHOUT it) and serves each build with the bundler's own `vite preview`, a static file server for checking a build locally: it is
not for production use. (`E2E_PREVIEW_ONLY=1` is a speed switch for the selftest's own mutants that touch only `e2e/`: it serves the two
outputs an earlier run built instead of building them again. It is refused unless both output directories already hold a build, and any value
other than `1` is refused, and so is any use of it while `CI` is set (a CI run builds both outputs itself; the selftest runs under `CI` and unsets it for the one process that uses the switch); nothing checks that the outputs are fresh, so a change under `src/` needs the default path, which is what every normal
run uses.) A fake API (`e2e/support/fake-api.ts`, plain `node:http`) replays the RECORDED fixtures of
`@ds-scope/api-client`; no payload is written by hand. Each test gets its own session: it scripts the answers (`api.script(...)`:
a recorded fixture, a schema-invalid body made from the good fixture, a dropped connection, a delay) and the page's request is
sent to `/t/<session>/accounts/4821`, so tests run in parallel without sharing state. Every spec imports `test` from
`e2e/support/fixtures.ts`: its `page` fails the test when a console or page error was seen on ANY page of the test's browser
context, when a request left the local origins (the app's own origin is the project's `baseURL`, which must be one of the two
pinned app origins of `e2e/support/constants.ts`: a spec cannot widen the list, a spec that points `baseURL` elsewhere is refused),
or when no state was checked with `settled(page, label)` (which runs `assertNoOverflow` and the accessibility scan). Teardown runs
both once more as the FINAL state on every page of the context that is still open, so a change made after the last `settled`, or on a second
page opened with `context.newPage()`, is checked too (the console, error and request events of a second page are watched like the
first one's). A test that skips itself (`test.skip(...)` in its body) fails at teardown, naming the test: flow tests run or are
deleted. The shared fixture cannot be bypassed by a plain mistake: when the config loads, `e2e/support/preflight.ts` refuses any
spec that imports the runner package directly (any quote style, `require(`, dynamic `import(`; `import type` is fine; the scan reads
one statement at a time, so a type import without a semicolon cannot hide the next line) and names the file and line; and a
reporter of the config (`e2e/support/guard-reporter.ts`) fails the run for any executed test whose guarded `page` did not run. The
guarded `page` marks the test just before it hands the page over, so a test on the runner's own `test`, and a test that overrides
`page` with its own `test.extend({ page })`, both have no mark and fail the run, whatever the imports looked like. A test that never
names `page` still gets the guarded one (an automatic fixture asks for it) and then fails for having checked no state: a flow test
drives the guarded page and calls `settled` on it. `newContext()` and `newPage()` called on the `browser` fixture are refused while
a flow test runs, because they open pages outside the context the guard watches; open a second page with `context.newPage()`. A
test that registers its own `page.route` for the API origin must end its handler with `route.fallback()`, not `route.continue()`:
a page route runs before the guard's context route, and `continue()` skips the rewrite that sends the request to the test's own
session, so the fake API answers 404. NOT covered, as the guard is against mistakes and not against an adversary: a browser
launched by hand (`playwright.chromium.launch()`), a browser object reached another way than the fixture
(`page.context().browser()`: a page it opens is not watched and nothing refuses it), a context closed before teardown, and
`test.fail()` in a body (only the text scan of the hermetic selftest rejects it).
The only exceptions are the specs named in ONE list, `RAW_RUNNER_SPECS` in `e2e/support/guard-policy.ts`
(today `guard-policy.spec.ts` and `overflow.spec.ts`, which test the tier's own helpers); a listed spec must be tagged `@support`
and carry no flow tag, and the list is pinned again in `guard-policy.spec.ts` and in the hermetic selftest. A command line that
replaces the reporters (`--reporter=...`) is refused unless it names the guard reporter or only lists tests: to add a reporter, keep
the guard one in the list (the third command of the run list below). `assertNoOverflow`
has its own self-test (`e2e/overflow.spec.ts`): a page with a 2000 px element must fail it, while the standard visually-hidden
label (absolute, at most 1 px, `overflow: hidden`, with `clip` or `clip-path`) is skipped and the same box without the clip is
still reported. The three ports are fixed; the same pre-flight fails fast with "port N is in use" when one is taken (a listener
that never answers would otherwise hang the start-up probe), and `globalTimeout` bounds the whole run to three minutes (the
environment variable `E2E_GLOBAL_TIMEOUT_MS` may only shorten it; the live selftest measures it firing with the bound shortened to
5 s and a deliberately slow spec, and does not exercise the three-minute default or the clamp that refuses a longer bound). The F1 money cases are a table of hand-written strings: the
recorded single account (EUR, thousands), a zero (EUR), a negative amount (USD) and a zero-decimal currency (JPY); the last
three are accounts found in the recorded create and list answers and served one each (`account-of`). Expected texts are written by hand in the spec,
next to the fixture they belong to. The flow list is `e2e/flows.yaml`, and `e2e/support/flow-coverage.ts` fails when a flow has
no test in some project or a test names no known flow. The runner is configured with `forbidOnly`, `retries: 0` and
`failOnFlakyTests`: a flaky test is a failure.

The accessibility scan. `settled(page, label)` runs it on the state, and the teardown runs it again on the final state of every page
still open (except a page that is still the empty blank page of a new tab: it holds nothing of the app), so a test cannot forget it; it runs in every viewport project. It lives in `e2e/support/a11y.ts`, the only file that
imports the scan library (`@axe-core/playwright`), and it runs the library's builder on exactly the WCAG tag set `wcag2a`, `wcag2aa`,
`wcag21a`, `wcag21aa`, `wcag22aa`: the engine's rules for WCAG 2.0 and 2.1 levels A and AA, plus the one rule it ships for WCAG 2.2
AA (`target-size`, the 24 by 24 px minimum). To keep the tier fast, a page with no child frame is scanned in the library's
single-document mode (its default mode opens an extra page for every scan) and a page with frames keeps the default mode. Every checked state is
really scanned: there is NO memo of results. A reused result needs a key for "the same state", and a key built from the page's source (HTML, focused
element, rule count) missed six kinds of change that a reviewer reproduced (a `:checked` or `:invalid` style, the colour scheme, `:hover`, a shadow
root's content, a frame's content, an in-place edit of a rule), so a key patched hole by hole was not kept. Measured on 2 CPUs in the runner image, three runs per
variant (a second set of three for the first two), on a shared host that was loaded by other work (so the spread is wide), the runner's own figure for the whole tier (70
tests then): no memo 15.0, 16.9, 17.5, 27.9, 28.3 and 39.9 s (the outer wall 16 to 42 s); the source-keyed memo 22.4, 22.6, 25.3, 27.3, 30.5 and 31.0 s;
a memo keyed on a full-page screenshot hash plus the accessibility tree 24.3, 24.6 and 25.9 s. The memo saved nothing the noise did not hide, and the key
computation costs about what a scan does, so the simplest variant stayed. Wall of the tier with four projects and no memo (88 tests when it was measured; 96 now, the extra eight are pure-function self-tests), as a reviewer measured it on 2 CPUs
in the runner image: 30.4 to 33.4 s on an idle host and 47 to 72 s while other work loaded the host. No time bound is claimed beyond the three-minute `globalTimeout`. The self-test (`e2e/a11y.spec.ts`, run in the narrow project only: nothing in it depends on the viewport) builds a page with one known problem for each of
`image-alt`, `label`, `color-contrast`, `button-name`, `duplicate-id-aria`, `aria-hidden-focus` and `target-size`, and each is
reported under its rule id, while a clean page and an unchanged policy table are not. The scan fails on every `violation` AND on
every `incomplete` result (the engine could not decide, for example a text colour over a background image): an undecided result is
a finding until a person decides it. A finding names the state, the viewport width, the rule id, the impact, the element's selector
and a snippet of its HTML (at most 160 characters). On this app the scan found nothing at any of the three widths in any of the six
flows' states, so the exception table is empty. The library's own documentation says that automated testing cannot detect all types of WCAG violations: a clean scan is
a floor, not a verdict. What stays manual: what a screen reader says and in which order, whether a text alternative or a label
means the right thing, whether the focus order makes sense beyond the keys the flows press, zoom and reflow at 200 to 400 percent,
motion, timing and cognitive load, and every success criterion that needs a person's judgement. Of the success criteria with no automated
rule in the scan, these matter most for this app and are checked by a person (or not at all): non-text contrast of controls and focus
indicators (1.4.11); that a keyboard focus indicator is visible (2.4.7); that status messages reach assistive technology without moving focus
(4.1.3; the flows assert the live region's attributes, not what is announced); reflow at 320 CSS px without two-dimensional scrolling (1.4.10;
partly covered, since the overflow check fails a page wider than its viewport at 360 px, which is a floor and not the 320 px criterion or
the 400 percent zoom); a meaningful focus order (2.4.3); and that a focused element is not hidden behind other content (2.4.11).

Exceptions. There is no per-test opt-out and no rule is disabled anywhere. The ONE place an exception can be written is the
table `EXCEPTIONS` in `e2e/support/a11y-policy.ts`; an entry is `{ rule, kind, reason, states, selector, nodes, widths?, schemes? }`: the rule
id, `violation` or `incomplete`, why it is accepted today, the `settled` labels it applies to, the engine's own target of the
element, and how many elements match (counted: a second element with the same problem is a new finding). To add one: run the tier,
copy the rule id, state label and selector from the failure message, write the entry with a real reason (an entry for a problem that exists
under one colour scheme only also names it with `schemes: ['dark']` or `['light']`, since the flows run under both), and raise `pinned_exceptions`
in `scripts/tests/web-e2e-selftest.sh` in the same change, so growth is deliberate. That count is pinned in that ONE place, the hermetic selftest,
which also requires a reason of 20 characters or more for each entry; the browser tier itself pins nothing, so after the two edits the tier is green
and the whole hermetic selftest passes (the selftest performs these steps on a scratch copy: it removes the retry button's name, so that the scan reports a
`button-name` finding in the F2 error state; with the entry added exactly like this, the F2 flow runs green; the whole tier is NOT green with the name
removed, because flow F3 locates the button by that name; then it restores the name and sees F2 go red with the stale message, and it runs the whole hermetic
selftest on the copy that holds the entry). An entry that matches a different number of
elements than it says, in a state it names, FAILS as stale at that state's `settled` call: when the problem is fixed, the entry must
be deleted, so the table can only shrink honestly (the final-state check uses the page's last settled label to apply entries but
never judges staleness). Every coordinate of an entry must exist, and that is checked when the config loads (the pre-flight), so a plain run, `--list`, a
`--grep` or a file argument all get it and nothing depends on what ran: each `states` label must be one of `STATES` in `e2e/support/constants.ts`, the closed, declared list of state labels (no flow spec is read to find them: `settled(page, label)` takes `label: StateLabel`, a type derived from the list, so the type check that is part of `pnpm e2e` refuses an unknown or misspelled label in a plain call, through an aliased import and through a wrapper typed with the label type; `settled` also checks the membership at run time and fails the test naming the valid states, which is what stops a label the type check was told to ignore (a cast, `any`, a compiler-silencing comment). A new state: add its label to `STATES` and pass it to `settled`). What the list does not cover: a dead state, a label that is in the list but that no test passes to `settled` any more; an exception naming it is accepted and never judged. One hermetic check narrows it, by TEXT search: every label of `STATES` must appear as a quoted string in at least one flow spec; it cannot tell a call to `settled` from any other quoted string, so a label that survives only in a title or a comment passes it), each `widths` value a viewport width of a configured project, each `schemes` value a scheme of a configured project, and the two together a (width, scheme) pair some project runs: an entry must apply to at least one project, and each width and each scheme it names must appear in a project it applies to (so `widths: [360, 768], schemes: ['dark']` is refused for the dead 768, and the message lists the existing pairs). The projects are defined in ONE place, `PROJECT_DEFS` in `e2e/support/constants.ts`; the config's `projects` is exactly the list built from it, so no project can run outside this validation; an entry with an unknown coordinate fails the run, naming the entry and the valid values, and an empty list
could never apply and is refused too (`states` is required and names at least one state; leave `widths` or `schemes` out to apply under every one). An entry with no `widths` or no `schemes` applies at every width or under every scheme. What this does NOT catch: an
entry for a real state, width and scheme whose tests a filter skips is simply not judged in that filtered run (a full run judges it at `settled`), and an entry that
names real coordinates but no longer matches anything in them is stale only where a run reaches that state. The builder's `include`, `exclude`, `disableRules`, `withRules`, `withTags` and `disableFrame` calls are refused in every file of
`e2e/`, and `options` and `setLegacyMode` outside `e2e/support/a11y.ts`, by the hermetic selftest, and a spec that imports the scan library itself is refused when the config loads.

What the unit declares to the monorepo root: the script `e2e`; the file `e2e/runner-image` (one line, the runner's official image
pinned by tag and digest, shape `<registry>/<path>:<tag>@sha256:<64 hex>`); and the script `e2e:prepare`
(`pnpm --filter @ds-scope/theme run build`, the one thing the tier needs from another workspace package: the generated stylesheet the
app imports; the workspace filter carries the same scope slot as the dependencies, so the assembler fills it, and it needs no
path to the theme package). The root's CI job and its `make e2e` target run the same two scripts: `pnpm --dir apps/web run e2e:prepare`, then
`pnpm --dir apps/web run e2e`. ONLY the CI job runs `pnpm install --frozen-lockfile --ignore-scripts` first and then the two scripts IN that
image, as uid 1001 with the host's IPC namespace; `make e2e` installs nothing (it expects an existing install), starts no container and
runs the two scripts wherever it is invoked, so the browsers must already be there (inside that image, or installed by the developer), and without
them it fails with the runner's own message and an install hint. This is true only together with the root module that carries the job and the target; both land
together. The CI job has never run on the hosting platform: it was measured in a container only. The install downloads no browser
(the browsers come with the image), so nothing at install time needs a runner-specific variable.

How to run it. The runner refuses a browser build that does not match its own version, so the tier runs inside the browser test
runner's OWN official image, whose tag matches the pinned version (`@playwright/test` 1.65.1 and the image named in
`e2e/runner-image`, tag and digest), as a non-root user; no browser is installed on the host. The image has
node 26.x (inside `engines`); install pnpm at the workspace's pinned version first.

```
docker run -d --init --name e2e-web --cpus 2 --memory 4g --ipc=host -v "$PWD":/src:ro mcr.microsoft.com/playwright:v1.65.1-noble@sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579 sleep 7200
docker exec -u root e2e-web npm install -g pnpm@10.34.3
# inside the container, as the image's non-root user: copy the monorepo (root files, the packages, the app) to a writable directory,
# `pnpm install --frozen-lockfile --ignore-scripts` at its root (no browser is downloaded), then
#   `pnpm --dir apps/web run e2e:prepare`   (builds the theme package)
#   `pnpm --dir apps/web run e2e`           (type-checks e2e/ with `tsc -p e2e/tsconfig.json`, then runs the tier)
docker stop e2e-web && docker container rm e2e-web
```

Running part of the tier (in `apps/web`, inside the container, after the install and the theme build above). Each line below is run
literally by the live selftest, from a scratch copy:

<!-- e2e-run-commands -->
```
pnpm e2e
pnpm exec playwright test e2e/overflow.spec.ts
pnpm exec playwright test --project=narrow --grep @flow:F6 --reporter=list,./e2e/support/guard-reporter.ts
pnpm exec playwright test --list
```

In order: the whole tier after the type check (what to run before finishing); one spec file (`e2e/overflow.spec.ts` here; any
`e2e/<name>.spec.ts` works the same way); one viewport project (`--project=narrow`, `medium` or `wide`) together with one flow by its
tag (`--grep @flow:F6`, or `--grep @support` for the helpers' self-tests) and an extra reporter beside the guard one (the config's
own reporters are replaced by `--reporter`, so the list must name `./e2e/support/guard-reporter.ts`; `--reporter=list` alone is
refused before any server starts); and the list of the tests that would run, which starts no server and no browser. The runner
invoked directly skips the type check of `e2e/`; run `pnpm e2e` at the end. Not supported or not verified here: the interactive UI
mode, the debug mode, headed runs and the trace viewer (the container has no display and the selftest never starts them, so nothing
is claimed about them), and sharding.

The scan library is pinned exactly as well, as a catalog entry, and it is a devDependency of this app spelled `catalog:`: `@axe-core/playwright` 4.14.0
(published 2026-10-15; licence MPL-2.0; its only dependency is the scan engine `axe-core` at `~4.14.0`, and its peer dependency is
`playwright-core` at `>= 1.0.0`, which the runner's own 1.65.1 satisfies; it has no install script). It is not the newest release: 4.14.1
(2026-11-24) is younger than the workspace's `minimumReleaseAge` (7 days) when it was chosen. The engine itself is NOT pinned exactly: the wrapper
asks for `axe-core` at `~4.14.0`, so an install takes the newest patch the release-age rule allows (4.14.1, published 2026-11-16, at the time of writing; 4.14.0 was
published 2026-10-05), and a patch release of the engine can change findings. The workspace refuses `overrides` (rule `supply-override` of the monorepo root), so no
exact transitive pin exists in this template. In an assembled repository the committed lockfile fixes the engine's version (the root demands a lockfile, and CI installs
with it frozen), so findings change with the engine only when the lockfile is regenerated: review that diff. Pinning it in the template itself needs a decision on the root
(for example an `overrides` entry for this one package, with the root's checker widened to accept exactly it). Its line:

<!-- e2e-scan-catalog-line -->
```
  "@axe-core/playwright": 4.14.0
```

The runner version is pinned exactly: 1.65.1 (published 2026-11-13, the newest release older than the workspace's
`minimumReleaseAge` when it was chosen). The workspace's `pnpm-workspace.yaml` carries its catalog line; the selftest injects it in its
scratch copy only when the workspace file lacks it:

<!-- e2e-catalog-line -->
```
  "@playwright/test": 1.65.1
```

`scripts/tests/web-e2e-selftest.sh` does all of that in scratch directories when `WEB_E2E_LIVE=1` and the browsers are present.
The `e2e` script type-checks `e2e/` with its own `e2e/tsconfig.json` first (the app's `tsconfig.json` is left as it is, and the
runner itself does not type-check), so a type error in a spec fails `pnpm e2e`.

Flows:

| Id | Flow | States |
|---|---|---|
| F1 | the account summary renders the name and the exact formatted balance | ready |
| F2 | a network failure shows the error view; Tab then Enter on the retry control shows the account once the server recovers | offline, recovered |
| F3 | 404 and 5xx show their own texts; the retry control exists only for the 5xx | not-found, server-unavailable |
| F4 | a schema-invalid body shows the not-understood text and nothing from the body | unexpected-data |
| F5 | loading is visible and one live region announces the result | loading, ready |
| F6 | a build without its API address shows the startup error | startup-error |

Adding a flow:

1. Add a block to `e2e/flows.yaml` with the next id, a title, the screen and the states. Checked by: `e2e/support/flow-coverage.ts`
   (an id with no test in some project fails).
2. Add the row to the flows table above (the same id, in the same order). Checked by: the hermetic section of
   `scripts/tests/web-e2e-selftest.sh` (every manifest id must have a row).
3. Write the test in a spec under `e2e/` with `{ tag: '@flow:<id>' }`, importing `test` and `expect` from `./support/fixtures.ts`.
   Script the answer with `api.script(...)` using a recorded fixture, never a hand-written payload. Checked by: the same script
   (a tag naming an id that is not in the manifest fails) and the type check.
4. Write every expected text by hand in the spec, and every money value as the exact formatted string. Checked by: the spec itself
   (a wrong formatter makes it fail; the live section of `scripts/tests/web-e2e-selftest.sh` proves that with a broken formatter).
5. Call `await settled(page, '<state>')` after each state the flow reaches (it runs the overflow check and the accessibility scan
   on that state, so a new state with a problem fails here, with the rule id and the element). Checked by: the fixture (a test
   that never calls it fails at teardown, and the final state is checked once more there) and by the overflow and scan
   self-tests (a helper that never fails would fail them).
6. Run the tier in the container as above. Checked by: `scripts/tests/web-e2e-selftest.sh` with `WEB_E2E_LIVE=1`, and its
   hermetic section for the tags and the manifest; its live section performs these six steps on a seventh flow of its own.

Not here yet: other browser engines, visual comparison, adversarial data (very
long names, huge amounts, right-to-left text), and a first run of the declared CI job on the hosting platform (it needs the official image,
so it is its own job).

## Flows

One list of user flows is kept in three places, and a gate fails when they drift apart:

- `acceptance/account-summary.yaml`, the acceptance spec, has a top-level `flows:` block. Each flow is a block of plain scalars: `id`, `title`, `covers` (the case ids it exercises), `screen` and `states`.
- `e2e/flows.yaml` is the manifest the browser tier reads: the same flows, with `id`, `title`, `screen` and `states`.
- Each flow has at least one test in `e2e/*.spec.ts` carrying the tag `@flow:<id>`, in EVERY viewport project. A test of the tier itself carries `@support` instead.

The gate, `e2e/support/spec-flow-coverage.ts`, checks four things and prints one `FAIL ...` line per problem (exit 1; exit 2 on a usage error):

1. every flow of the spec is in `e2e/flows.yaml` with the same id, title, screen and states;
2. every flow of `e2e/flows.yaml` is in the spec;
3. the tag check of `e2e/support/flow-coverage.ts` over the runner's own test list: every flow tagged in every project, every `@flow:` tag naming a flow;
4. with `--probe`, the spec passes `acceptance-coverage.sh --spec-only` (lanes, matrix rows, flows). The probe is not part of this app, so the caller names it.

A duplicate id in either file fails, and so does an empty `flows:` block or a missing one: a gate over a list must not pass on an empty list.

The command, from the app directory:

```
pnpm run flows:check
FLOWS_PROBE=/path/to/acceptance-coverage.sh pnpm run flows:check
```

The script first refuses (exit 2, with a message) a `FLOWS_PROBE` that starts with `-`, which a later program would read as an option. Then it is `playwright test --list --reporter=json | node e2e/support/spec-flow-coverage.ts acceptance/account-summary.yaml e2e/flows.yaml`, plus `--probe "$FLOWS_PROBE"` only when the environment variable `FLOWS_PROBE` is set and not empty. The value reaches the CLI as ONE quoted argument; no shell command is built from a file of the repository. The probe is python and needs python3 with PyYAML on the same machine as node.

To add a flow: add its block to the spec and to `e2e/flows.yaml` (same four fields), tag its test `@flow:<id>`, add its row to the table of the Browser tests section, and run the command. The selftest `scripts/tests/web-e2e-selftest.sh` runs this CLI over the real files and over mutants of them (a flow dropped, a duplicate id, a tag removed, a screen changed, an empty block, an emptied lane through the probe); `WEB_E2E_ONLY=flows` runs only that section.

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
