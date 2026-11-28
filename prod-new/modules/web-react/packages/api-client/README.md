# @ds-scope/api-client

The ONE place of a generated web app that talks to the backend API. A response becomes either a value that passed
a strict schema or a typed error the UI can render. Never a coerced value, a blank, `NaN` or `undefined` on screen.

Trust model: this package guards against the MISTAKES of an ordinary maintainer and against a backend that returns
something the UI did not expect: a renamed field, a number sent as a string, a `null`, an extra field, a 500 with an
HTML body, a truncated JSON body. It is not a defence against a malicious dependency or a deliberate evasion of its
own lint rules.

## Validation library

Zod 4.6.7, pinned exactly through the workspace catalog. Chosen over valibot because `z.strictObject` and `z.int()`
(a safe integer) are the strict forms we need, its issues carry a path and a code and NO input value by default, and
`z.iso.datetime()` validates a timestamp while keeping it a string. Valibot is smaller; the bundle is not the risk here.

Catalog line a later task must add to `pnpm-workspace.yaml` of the monorepo-root module (under `catalog:`):

```
  zod: 4.6.7
```

`fast-check` (a devDependency, used by the property tests) needs its own catalog line too, the same one the `format`
package needs.

## What it guarantees

- `parseResponse(schema, response, { endpoint })` is the only code that reads a response body, and `request` the only
  code that calls `fetch`. It returns `{ ok: true, value } | { ok: false, error }`, never throws for anything a server
  or the network can do, and never returns a value that did not pass the schema.
- Schemas are strict: an unknown key is an error. Money and quantities are decimal STRINGS and stay strings (this
  package never converts them with `Number`, `parseFloat` or `+x`; `@ds-scope/format` formats them). Ids and counts
  are safe integers. Timestamps are ISO strings and stay strings.
- Errors carry paths, codes, statuses, the endpoint label and the request id (when the header is a plain token), and
  NEVER a value from the response or the underlying exception message: responses can hold personal data and errors
  get logged. At most twenty issues are listed.
- `request` builds URLs with every path and query parameter percent-encoded as one component. Only a string, a safe
  integer or a boolean is converted, by `typeof`: an array, an object, `null`, a symbol, a bigint, `NaN`, `Infinity`
  and `-0` are refused as a `request` error before any `toString` runs, and an empty, `.` or `..` path value is refused
  on its final text. A query value that is an array is NOT supported (no repeated keys): refused. After building, the
  URL is parsed and must have the base's origin, a path equal to the base prefix plus the built segments, as many
  query pairs as were built and no fragment; otherwise `url-escaped`. `baseUrl` must be absolute `https:` or `http:`
  with no credentials, query or fragment (`bad-base-url`); a trailing slash and dot segments are normalised.
- `request` takes `fetch` as an injected dependency, passes `credentials` and `headers` explicitly (it never reads a
  token from storage, a cookie or the environment), and times out by itself: the whole exchange (fetch and body read)
  is raced against the deadline and the caller's abort, so the typed `timeout` or `abort` arrives on time even from a
  `fetch` that ignores its signal; an abandoned exchange that fails later raises no unhandled rejection. `timeoutMs`
  is an integer in `[1, 2147483647]`: anything else is `bad-timeout`. The bound is measured, not assumed: on Node 26.7.0
  a `setTimeout` of 2**31 ms prints a `TimeoutOverflowWarning` and fires after about 1 ms (a "long" timeout would be an
  instant one), while 2**31 - 1 does not; `test/request.test.ts` measures it in a child process and fails if Node changes.
  The deadline is the package's own timer, cleared on every path and NOT unref'd, so a result is delivered even when
  nothing else keeps the process alive (a `fetch` that holds no handle). A caller signal that is already aborted gives
  `abort` and `fetch` is not called.
- A response with no content is declared, never guessed: `request(config, { ..., expect: 'no-content' })` (no schema)
  returns `{ ok: true, value: undefined }` ONLY for a 204 / 205 with an empty body. A body on a 204 / 205, a 200 with a
  JSON body, and any 2xx other than 204 / 205 are a `body` error `unexpected-body`; a non-2xx is the usual `http`
  error. Without `expect`, an empty 204 stays `body:empty`: the default is "a JSON body that passes the schema". No
  body is ever read without a schema.
- Amounts follow ONE decimal rule with `@ds-scope/format`: at most 128 characters (`MAX_DECIMAL_LENGTH` here,
  `MAX_INPUT_LENGTH` there) and the same grammar. A list page also refuses more items than its `limit` and a `total`
  below its items (an `other` issue at `$.page.limit` / `$.page.total`, no value). The repo-level selftest reads both
  files and fails, naming both places, when the two limits or grammars differ.
- `src/` is checked by `test/guard.test.ts`, mostly by ALLOW-LISTS (a deny-list of spellings loses):
  - numbers: `Number` only as `Number.isSafeInteger` / `Number.isInteger`; `parseFloat`, `parseInt`, `String`,
    `BigInt`, `isFinite`, `isNaN` and every `Math` use are findings wherever they appear (a call, a callback such as
    `.map(Number)`, an alias, an object key); unary `+`, `*` `/` `%` `**` and `.toFixed` / `.toString` / `.valueOf`
    style members too. A property that is merely NAMED `parseFloat` is refused as well (src has no reason to spell it);
    `x.Number` on another receiver is not the global and passes;
  - the response body: no member access named `body`, `json`, `text`, `arrayBuffer`, `blob`, `formData`, `bytes` or
    `getReader` outside `parse.ts` (which reads `.text()` exactly once), no `TextDecoder`, `ReadableStream` or `Blob`;
    the request payload `spec.body` in `request.ts` and the `body` key of fetch's init are not member reads and pass;
  - schemas, an allow-list in three layers: after `z.` only `strictObject`, `string`, `int`, `array`, `iso.datetime`,
    `ZodType`, `ZodError`, `output`, and down a chain only `regex`, `min`, `max`, `positive`, `nonnegative`, `nullable`,
    `superRefine`; in every file under `src/schemas/` EVERY member name on ANY receiver (a named schema included:
    `DecimalString.catch('0')`, `AccountSchema.loose()`, `.partial()`, `.default()`, `.extend()`, `.or()`,
    `.optional()`) must be one of those methods or a listed plain member (`ctx.addIssue`, `items`, `page`, `limit`,
    `total`, `length`), and a computed member `x[...]` is a finding; in the other `src/` files a member named like ANY
    zod schema member is a finding (a schema built inline in an endpoint), except a short listed set (`parse`,
    `safeParse`, `trim`, `toLowerCase`, `length`, `startsWith`, `size`, `url`). That set of zod names is read from the
    installed `zod` when the test runs, so a method a later zod adds is refused by default. Every finding says how to
    extend the list. Only `import { z } from 'zod'` and `import type { z } from 'zod'` are accepted (not
    `import * as z`, not an alias);
  - `test/schema-walk.test.ts` is the RUNTIME backstop: it walks every exported schema through zod's `_zod.def`
    (pinned to the zod version it was written for) and fails when an object is not strict at any level, or a node is a
    catch, default, transform, pipe, optional, union, any or coercing leaf, or a nullable outside its short
    `(path, reason)` list, whatever the source text looked like;
  - also: `fetch` only in `request.ts` (one call), no type assertion (`as`, `<T>x`, `!`), no `any`, no `unknown`
    outside `parse.ts`, no `console` or storage, imports only inside `src/` or `zod`. `Date` and `Intl` are refused as
    names in `src/` (it uses neither: a timestamp stays an ISO string and is converted for display by the format
    package). A generic ARROW `<T,>(v: T) => v` reads as an angle-bracket assertion and is a finding: write a `function`
    declaration for a generic helper. A destructuring declaration whose key is a body member
    (`const { body } = res`, `const { json: j } = res`) is a finding.

## What it does not guarantee

- That the schema matches the backend. A hand-written schema can drift; the replay fixtures are written by hand and
  are only as true as the person who recorded them. A generator from the service's contract would remove the drift.
- Semantics beyond shape: a well-formed balance can still be wrong. Business rules belong in the backend.
- A hard cap on body size, retries, caching or request de-duplication. Not provided.
- The guard cannot see a deliberate evasion: a computed property name outside the schema files, an alias of `fetch`, a
  destructured PARAMETER such as `({ body }) => ...` (a destructuring declaration is seen). Bitwise operators: `~`, `^` and the compound assignments are flagged; `>>`, `>>>`, `<<`, `&`
  and `|` are NOT flagged at all (telling them from generics and union/intersection types needs a parser). That is
  harmless for amounts, which are strings: `tsc` refuses those operators on a string operand.
- The consuming app's lint configuration: documented below, not validated here.

## Error kinds and what a UI shows

A caller switches on `error.kind`; the compiler proves the switch exhaustive. `describeError(error)` maps each kind to
a view name and a retry hint.

| `kind` | When | UI view (from `describeError`) |
| --- | --- | --- |
| `schema` | 2xx JSON that is not the expected shape | `unexpected-data`, not retryable; show "unexpected data" and the request id |
| `body` | 2xx but wrong content type, empty, truncated JSON, or the stream broke; for a no-content endpoint, anything but an empty 204 / 205 (`unexpected-body`) | `unexpected-data` (retryable only when the stream broke) |
| `http` | non-2xx; the body is not read as data | `sign-in` (401), `forbidden` (403), `not-found` (404), `server-unavailable` (408, 429, 5xx, retryable), `rejected` (other) |
| `network` | fetch rejected, aborted or timed out | `offline` (failed), `timeout`, `cancelled` (abort; show nothing) |
| `request` | the call itself was malformed; nothing was sent | `bug`; log it, it is a programming error |

Never render a field of a failed response, and never fall back to a blank: show the view.

## Adding an endpoint

1. Write the schema in `src/schemas/` (strict objects only; decimals as `DecimalString`; ids as `z.int()`), and export
   it from `src/schemas/index.ts`.
2. Record or hand-write a good response in `fixtures/<name>.<status>.json` (`description`, `request`, `status`,
   `headers`, `body`).
3. Add one row to `TARGETS` in `test/replay.test.ts`. The bad variants are generated from the fixture: each field
   removed, each field type-flipped, an unknown field at each object level, a truncated body, a wrong content type and
   every non-2xx status. A schema path no fixture shows fails `every schema path is shown by a fixture`.
4. Add a function to `src/endpoints.ts` that calls `request` with a constant route template.

An endpoint that returns NO content (a DELETE answering 204) has no schema: call `request` with
`expect: 'no-content'` (see `deleteAccount`), which yields `{ ok: true, value: undefined }` only for an empty 204 / 205.
Record `fixtures/<name>.204.json` (`bodyText: ""`) and the two that must NOT pass (a 204 carrying a body, a 200
carrying a body) and list them in `test/replay.test.ts` (`NO_CONTENT_GOOD`, `NO_CONTENT_BAD`).

## Lint rule for a consuming app

The app must ban `fetch` and `.json()` outside this package and `as` on its results. In the app's ESLint flat config,
for every file except `packages/api-client/**`:

```js
'no-restricted-syntax': ['error',
  { selector: "CallExpression[callee.name='fetch']", message: 'Use @ds-scope/api-client.' },
  { selector: "CallExpression[callee.type='MemberExpression'][callee.property.name='fetch'][callee.object.name=/^(globalThis|window|self)$/]", message: 'Use @ds-scope/api-client.' },
  { selector: "CallExpression[callee.property.name='json']", message: 'Responses are read by parseResponse only.' },
  { selector: "TSAsExpression[expression.type='AwaitExpression']", message: 'No assertion on an awaited result.' },
  { selector: "TSAsExpression[expression.property.name='value']", message: 'No assertion on a parsed value.' },
],
'@typescript-eslint/consistent-type-assertions': ['error', { assertionStyle: 'never' }],
```

The first selector matches `fetch(...)` by name, the second `globalThis.fetch(...)`, `window.fetch(...)` and
`self.fetch(...)`. NOT VALIDATED: ESLint is not a pinned dependency of this module, so these selectors are documented and checked only
for their text (`test/readme.test.ts`), not run against code samples. The app task that wires them must prove each
one red on a sample.

## Pins

Node `>=24 <27`, pnpm 10.34.3, TypeScript 7.0.2, vitest 5.1.1, zod 4.6.7, fast-check 4.10.3, all through the
workspace catalog (`"catalog:"` in the manifest). `package.json` scripts and `tsconfig.json` (extends the module's
strict base, builds `src` and `test`) are pinned by the guard test.
