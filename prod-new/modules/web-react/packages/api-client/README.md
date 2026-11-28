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
- `request` builds URLs with every path and query parameter percent-encoded as one component (a path parameter of
  `..` or an empty string is refused), takes `fetch` as an injected dependency, passes `credentials` and `headers`
  explicitly (it never reads a token from storage, a cookie or the environment), and times out through an
  `AbortSignal`.
- `src/` is checked by `test/guard.test.ts`: no `fetch`, `.json()` or `.text()` outside `request.ts` / `parse.ts`, no
  type assertion (`as`, `<T>x`, `!`), no float coercion, no `any`, no `unknown` outside `parse.ts`, no `console`, no
  `z.object` / `z.number` / `coerce` / `transform` / `passthrough`, imports only inside `src/` or `zod`.

## What it does not guarantee

- That the schema matches the backend. A hand-written schema can drift; the replay fixtures are written by hand and
  are only as true as the person who recorded them. A generator from the service's contract would remove the drift.
- Semantics beyond shape: a well-formed balance can still be wrong. Business rules belong in the backend.
- A hard cap on body size, retries, caching or request de-duplication. Not provided.
- The guard cannot see a deliberate evasion: a computed property name, an alias of `fetch`, a bitwise `| 0`.
- The consuming app's lint configuration: documented below, not validated here.

## Error kinds and what a UI shows

A caller switches on `error.kind`; the compiler proves the switch exhaustive. `describeError(error)` maps each kind to
a view name and a retry hint.

| `kind` | When | UI view (from `describeError`) |
| --- | --- | --- |
| `schema` | 2xx JSON that is not the expected shape | `unexpected-data`, not retryable; show "unexpected data" and the request id |
| `body` | 2xx but wrong content type, empty, truncated JSON, or the stream broke | `unexpected-data` (retryable only when the stream broke) |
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

## Lint rule for a consuming app

The app must ban `fetch` and `.json()` outside this package and `as` on its results. In the app's ESLint flat config,
for every file except `packages/api-client/**`:

```js
'no-restricted-syntax': ['error',
  { selector: "CallExpression[callee.name='fetch']", message: 'Use @ds-scope/api-client.' },
  { selector: "CallExpression[callee.object.name='globalThis'][callee.property.name='fetch']", message: 'Use @ds-scope/api-client.' },
  { selector: "CallExpression[callee.property.name='json']", message: 'Responses are read by parseResponse only.' },
  { selector: "TSAsExpression[expression.type='AwaitExpression']", message: 'No assertion on an awaited result.' },
  { selector: "TSAsExpression[expression.property.name='value']", message: 'No assertion on a parsed value.' },
],
'@typescript-eslint/consistent-type-assertions': ['error', { assertionStyle: 'never' }],
```

NOT VALIDATED: ESLint is not a pinned dependency of this module, so these selectors are documented and checked only
for their text (`test/readme.test.ts`), not run against code samples. The app task that wires them must prove each
one red on a sample.

## Pins

Node `>=24 <27`, pnpm 10.34.3, TypeScript 7.0.2, vitest 5.1.1, zod 4.6.7, fast-check 4.10.3, all through the
workspace catalog (`"catalog:"` in the manifest). `package.json` scripts and `tsconfig.json` (extends the module's
strict base, builds `src` and `test`) are pinned by the guard test.
