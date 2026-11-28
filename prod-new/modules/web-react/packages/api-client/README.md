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
  on its final text. Query values, as measured by the tests: `undefined` is DROPPED (the key is not sent, so `{ cursor: undefined }` is the same as no cursor), a string is written (an empty string as `key=`), a safe integer and a boolean are written as their text (`0`, `true`, `false`), and `null`, an array (no repeated keys), an object, a float and a bigint are refused as `bad-query`. After building, the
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
- A success status is declared, never guessed: `request` accepts the ONE 2xx its spec names (`status`, default 200; a create says
  `status: 201`), and any other 2xx is an `http` error carrying that status, so a 202 where a 201 was promised is not a result.
- A response with no content is declared, never guessed: `request(config, { ..., expect: 'no-content' })` (no schema)
  returns `{ ok: true, value: undefined }` ONLY for a 204 / 205 whose body is EMPTY: zero characters. A body of one
  space or a newline is a body, so it is an error too (an unexpected response stays an error; nothing is trimmed). A
  `content-length` header is not read: only the text the body read returns counts. A body on a 204 / 205, a 200 with a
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
  - schemas are BUILT in `src/schemas/` only, and everywhere else a schema is passed along by its imported name (a rule
    on member NAMES outside `src/schemas/` cannot tell a schema from a string or a promise, so there is none; the rules
    there are about syntax):
    - inside `src/schemas/`, an allow-list: after `z.` only `strictObject`, `string`, `int`, `boolean`, `literal`,
      `enum`, `array`, `iso.datetime`, `ZodType`, `ZodError`, `output`, and down a chain only `regex`, `min`, `max`, `positive`, `nonnegative`,
      `nullable`, `superRefine`; EVERY member name on ANY receiver (a named schema included: `DecimalString.catch('0')`,
      `AccountSchema.loose()`, `.partial()`, `.default()`, `.extend()`, `.or()`, `.optional()`) must be one of those
      methods or a listed plain member (`SCHEMA_NON_ZOD_MEMBERS`: `ctx.addIssue`, `items`, `page`, `limit`, `total`,
      `length`), and a computed member `x[...]` is a finding. A `superRefine` that READS a field (`value.amount`) needs
      that field name added to `SCHEMA_NON_ZOD_MEMBERS` in `test/guard.test.ts`, with a reason: the example is
      `['amount', 'value.amount: the decimal string a cross-field check measures']`. Only `import { z } from 'zod'` and
      `import type { z } from 'zod'` are accepted (not `import * as z`, not an alias). A schema file imports ONLY from
      `zod` and from other files under `src/schemas/` (`schema-import-outside`: a refinement written in a helper file
      elsewhere and imported would be a way to relax a schema), and it never WRITES to a value (`schema-write`: no
      assignment to a member such as `a.b = x`, `a.b += x`, `a.b++`, a member as a destructuring target such as
      `[a.b] = x`, `({ c: a.b } = x)` or `for (a.b of xs)`, no `delete`; the mutating methods `push`, `splice`,
      `sort`, `Object.assign` and the rest are member names, which the allow-list above already refuses). A refinement
      reads and reports; the package never transforms a value;
    - R1, outside `src/schemas/`: zod is a TYPE. The only form is `import type { z } from 'zod'`, so a value use does
      not compile, and after `z.` only `output`, `ZodType` and `ZodError` (`parse.ts` and `request.ts` use nothing
      else: there is no exception). A value import, a dynamic `import('zod')` or `z.strictObject(...)` is a finding;
    - R2, outside `src/schemas/`: every NON-type name imported from a path under `schemas` (`import { AccountSchema }`,
      with its alias) is a schema binding, and it may appear ONLY in its import; as the whole value of a `schema:`
      property (`schema: AccountSchema`); as the whole argument of `pageOf(`, that call being the whole value of a
      `schema:` property; in a `typeof X` type query; and in the export list of `src/index.ts`. Followed by `.`, `[`,
      `(` or `?.`, assigned to a variable, passed to a function, spread, put in an array or under another key, or
      returned, it is a finding: a schema is used as written in `src/schemas/`; to change it, change it there. A
      namespace import, a default import, `export *` and a dynamic `import()` of a schemas path are findings. Type
      imports (`import type { Account }`, `import { type Account }`) are not bindings. What leaves `src/schemas/` for
      other files: `src/schemas/index.ts` exports only whole-resource schemas (`...Schema`), `pageOf` and types (a test
      pins it); leaf schemas (`DecimalString`, `CurrencyCode`, `IsoTimestamp`) and the constants stay in their schema
      file, and a name imported straight from a schema file is a binding like any other;
    - R3, outside `src/schemas/`: a schema is handed to the package in two places, and R3 reads those two and no other
      `schema` token (a parameter, a string, an OpenAPI-style `{ schema: {...} }`, an interface member and a
      destructuring are ordinary code). The spec argument of `request(` must BE an object literal written at the call (a
      variable, a spread, a call, a conditional or a member is a finding), with no spread and no computed key inside it;
      its `schema` property is a schema binding or `pageOf(` a schema binding `)` (a member expression, a call, a
      conditional, a local, a parameter or a shorthand `{ schema }` is a finding), or it says `expect: 'no-content'` and
      has no schema. The first argument of `parseResponse(` is a schema binding or `pageOf(` a schema binding `)`. The one
      exception is two files, `request.ts` and `parse.ts`, which carry the parameter on: they may spell exactly
      `schema: S` (the parameter's type), `parseResponse(spec.schema, ...` (request.ts) and `schema.safeParse(`
      (parse.ts), and nothing else with that name. R2 is unchanged and covers every other position of a schema binding.
      A call may carry type arguments (`request<typeof AccountSchema>(config, { ... })`): the matcher skips balanced `<...>`,
      so `request<Foo<Bar<Baz>>>(` is read as the call it is;
    - `self-barrel-import`: no file under `src/` imports the package's own public barrel `src/index.ts` (`./index.ts`,
      `../index.ts`, `.`, `./`, `./index`; as an import, an `export ... from`, a bare import or a dynamic import).
      `index.ts` is the OUTSIDE surface; inside, a file imports from the file that defines the thing. (R2 counts a name as
      a schema binding only when it comes from a `schemas` path, so a schema re-imported through the barrel would be
      invisible to it: this rule closes that road);
    - `pinned-name`: the identifiers `request` and `parseResponse`, in every `src/` file but `request.ts` and `parse.ts`
      (the files that define and forward them), may appear ONLY in their import, under their OWN name (`request as send`
      is a finding, so is `x as request`), and as a call: `request(` or `request<balanced type arguments>(`. Assigned,
      passed on, wrapped, `.call` / `.apply` / `.bind`, a key, a member, `typeof request`, a declaration of the same name,
      or re-exported from a file other than `src/index.ts`: a finding. So a generic wrapper `send(config, spec)` is not
      possible by design (see "Adding an endpoint", "Headers on every call");
    Every finding says how to fix it. The old by-name rule for members outside `src/schemas/` is gone;
  - `test/schema-walk.test.ts` is the RUNTIME backstop: it reads the directory `src/schemas/` (every `.ts` file at any
    depth, whether or not an index re-exports it), imports each, and walks EVERY export through zod's `_zod.def`
    (pinned to the zod version it was written for). It fails when an object is not strict at any level, or a node is a
    catch, default, transform, pipe, optional, union, record, any, unknown, date, bigint or coercing leaf, or a nullable
    outside the `ALLOWED` `(path, reason)` list of that file (the one list a maintainer edits; the failure prints the
    entry to add). An `ALLOWED` entry that matches no nullable node of any walked schema is a failure too (a stale entry
    stays a silent permission otherwise), and it names the entry.
    A function a schema file exports (such as `pageOf`) is a factory only when that file's `FACTORY_EXAMPLES` declares
    it with an example argument: the walk applies it and walks the result. A number, string, boolean or regular
    expression is a constant. Any other export (a plain object, an array, an undeclared function) is a problem, so
    nothing escapes by being exported in an unexpected shape. A schema built inline in an endpoint is never exported
    and the walk cannot see it: that is what R2 and R3 are for;
  - `test/replay.test.ts` is the second backstop, on what a schema DOES: for each good fixture, deep-frozen first, the
    value a schema returns must equal its input exactly (same keys, same values, same order) and the input must be
    untouched, so a schema that rewrites anything fails whatever its source looks like; and every `...Schema` the
    schemas barrel exports, and every declared factory applied to its example, must have a good fixture in `TARGETS`
    (the failure names the schema and the steps below);
  - what an endpoint does with a response is guarded by THREE layers, each blind to what the others see. (1) The SHAPE RULE
    (`endpoint-shape` in `test/guard.test.ts`) reads the source: `request` is called only as the whole body of a top-level
    exported function, `return request(...);`, or as the expression of a top-level exported arrow `=> request(...)`, so
    nothing can happen to a response after `request` returns, on any path (no `await`, `.then`, variable, `try`,
    conditional, object, class, nested function or callback). It cannot see what the arguments say. (2) `test/endpoints.test.ts`
    RUNS each endpoint function against a fake `fetch` and proves its behaviour on every path the fixtures of ITS schema show:
    the good body, each other fixture of the schema and each null of a nullable path come back `toStrictEqual` the body
    served; a body with one unknown key at each object level, with each field removed and with each node type-flipped (the
    generator of the replay, `test/support/variants.ts`) is a `schema` error at that path; the error table (a network
    failure, an abort, 401, 403, 404, 429, 500, a wrong content type, a cut body, a 2xx other than the declared one) is the
    right typed error; the method, URL and body sent are the row's, and the row's method and URL are the ones its fixture
    recorded. It cannot see a relaxation on a path NO fixture shows. (3) The schema walk and the replay read each schema
    and require every path of it to be shown by a fixture. A row is BOUND to its schema: it names a `TARGETS` schema, its
    fixture is one of that target's fixtures, and the spec `request` receives carries that very schema object (seen at the
    `request` boundary), so an endpoint is never tested against a poorer fixture than its schema's target has (an array
    shown with an element, a nullable shown as null in one fixture and as a value in another).
    `ENDPOINTS` is the one list a maintainer edits for it: one row per endpoint function (the function by name, example
    arguments with the `options` last, the good fixture, the schema, the method and URL it must send). THE CRITERION: an
    endpoint is every function exported from `src/index.ts` except the names of `NOT_ENDPOINTS`; a NEW exported function
    is an endpoint by default, and without a row (or a pinned entry) the suite fails naming it and the step to follow.
    `src/index.ts` exports functions, types and the values pinned in `PINNED_VALUES` only (an exported object, a class, a
    function that carries properties or an unpinned constant is red, so nothing callable hides in a value), and the
    `exports` map of `package.json` is exactly `"."`. `NOT_ENDPOINTS` is PINNED: its names are a sorted literal
    (`PINNED_NOT_ENDPOINTS`), so an entry is a visible diff in two places, and each entry is PROVEN: it is called with its
    own example arguments and must never call `fetch` (only `request` and `parseResponse` are exempt, by name);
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
- Anything but JSON in a request body: `body` is a JSON value, sent with `content-type: application/json`. There is no multipart upload, form post or binary body. A call that needs one is written in the app (its own `fetch` wrapper, outside this package), where its response is validated with `parseResponse` and a schema from this package; it is not an endpoint here.
- The guard cannot see a deliberate evasion: a computed property name outside the schema files, an alias of `fetch`, a
  destructured PARAMETER such as `({ body }) => ...` (a destructuring declaration is seen). Bitwise operators: `~`, `^` and the compound assignments are flagged; `>>`, `>>>`, `<<`, `&`
  and `|` are NOT flagged at all (telling them from generics and union/intersection types needs a parser). That is
  harmless for amounts, which are strings: `tsc` refuses those operators on a string operand. A member written to through a
  destructuring pattern the matcher does not read (a computed key inside the pattern, for example) is not seen by
  `schema-write` either: the value it changes is caught at run time, by the replay's output-equals-input test and by
  `test/endpoints.test.ts`, not by the guard.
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

Follow these in order; the suite is green after the last one and no other edit is needed. The live case "the README's
steps, followed literally, keep the suite green" of `scripts/tests/web-api-client-selftest.sh` applies them to a
scratch copy for a new `Transaction` resource (with a nullable `memo`, a nullable nested object `billing`, an array `lines` that is empty in one fixture, a boolean `settled` and an enum `status`), with a list endpoint, a POST answered 201 and a DELETE answered 204, and runs the typecheck and the tests.

1. Write the schema in a NEW file `src/schemas/<resource>.ts`: `import { z } from 'zod'` (the one place a value import
   is allowed), strict objects only (`z.strictObject`), decimals as the `DecimalString` rule (import it from
   `./account.ts`), ids as `z.int()`, flags as `z.boolean()`, closed sets as `z.enum([...])` and constants as
   `z.literal(...)` (see "Leaf kinds" below). Export the whole-resource schema as `<Resource>Schema` and its type
   (`export type <Resource> = z.output<typeof <Resource>Schema>`). A resource with a list endpoint also exports its page
   schema from the same file, as `AccountPageSchema` does: `export const <Resource>PageSchema = pageOf(<Resource>Schema)`
   (`import { pageOf } from './page.ts'`), so the list row can name it. A leaf schema stays in the file or is exported from a
   schema file only.
2. Export `<Resource>Schema`, `<Resource>PageSchema` (when there is one) and the type from `src/schemas/index.ts` (the only names that leave `src/schemas/`:
   `...Schema`, `pageOf`, types). A factory function you export from a schema file must be listed in that file's
   `FACTORY_EXAMPLES` with an example argument.
3. If the schema has a nullable field: add `{ path: '$.<field>', kind: 'nullable', reason: '<why the API sends null>' }`
   to `ALLOWED` in `test/schema-walk.test.ts`. The PATH GRAMMAR is the same in every list a maintainer edits (this one,
   `nullable` of `TARGETS` and `nullable` of `ENDPOINTS`): `$` is the root, `.key` an object member and `[]` EVERY
   element of an array, so a nullable `note` inside an array of objects is `$.items[].note` (never `$.items[0].note`). A nullable OBJECT is listed the same way (`$.billing`; its members are `$.billing.name`). A resource with a list endpoint has a SECOND schema, the page, in which the same field sits one level down: list `$.items[].memo` too, for the page schema, and give the list rows the same path in `nullable`. That is the only edit the walk ever needs: it finds the new file by
   reading the directory. A key the API sometimes OMITS is not a nullable: see "Optional fields". If a `superRefine` reads a field, add the field name to `SCHEMA_NON_ZOD_MEMBERS` in
   `test/guard.test.ts` with a reason.
4. Record or hand-write a good response in `fixtures/<name>.<status>.json` (`description`, `request`, `status`,
   `headers`, `body`). The status is any the package accepts with a body (a 2xx other than 204 / 205): a POST recorded
   as `fixtures/invoice-create.201.json` is as good as a GET recorded as a 200, and its `TARGETS` row needs nothing
   else. The fixtures of ONE schema show it TOGETHER (the union over all of them, not each alone): every schema path appears in at least one fixture, so a single fixture may hold an empty array or a null object as long as another shows what it hides; every array is non-empty in some fixture; every nullable is `null` in one fixture and a value in another, so a nullable needs two fixtures (`accounts-list-last.200.json` shows the null cursor, `statement-empty.200.json` a null object and an empty array beside `statement-get.200.json`).
5. Add the schema to the import from `../../src/index.ts` in `test/support/targets.ts` and one row per fixture to its
   `TARGETS` (the table the replay and `ENDPOINTS` share), listing the nullable paths in `nullable`, in the grammar of step 3 (`'$.items[].note'` for a nullable in
   every element of a list). No count is pinned by hand. The bad
   variants are generated from the fixture: each field removed, each field type-flipped (a boolean to `"true"`, `0` and
   `null`; an enum to a value outside its set; a literal to another value), an unknown field at each object level, a
   truncated body, a wrong content type and every non-2xx status. Every schema path must be shown by SOME fixture of the schema (`every schema path is shown by SOME fixture`: it names the paths no fixture shows); an array no fixture shows with an element, and a nullable path that is not
   null in one fixture and a value in another, fail `the fixtures of each schema show it whole TOGETHER`. Each path gets its variants from the fixtures that show it, and the replay fails if any schema path loses its variants.
6. Add a function to `src/endpoints.ts` that imports the schema from `./schemas/index.ts` and calls `request` with a
   constant route template and `schema: <Resource>Schema` (a list: `schema: <Resource>PageSchema`; the guard also accepts an
   inline `pageOf(<Resource>Schema)`, but a row cannot name an inline schema, so use the named one) (R2, R3). Do not build, change or wrap a schema in an endpoint file; change it in
   `src/schemas/`. Import from the file that defines a thing, never from `./index.ts` (`self-barrel-import`). TYPE the
   return as `Promise<ParseResult<Account>>`, and a list endpoint as `Promise<ParseResult<PageOf<Account>>>`:
   `PageOf<T>` is exported by the schemas barrel and by `src/index.ts` (a test proves it is the type `pageOf(...)`
   returns), so nobody writes `ReturnType<typeof pageOf<...>>`. THE SHAPE: the body of the function is exactly
   `return request(...);` (or `export const f = (...) => request(...);`; redundant parentheses around the call are fine): no `await`, `.then`, variable, `try` or
   conditional, no `async`, and no call in an object, a class or a callback; anything a response needs belongs to the
   caller, which sees the typed result (`endpoint-shape` names the call). A return type with braces in it (`Promise<ParseResult<{ readonly id: number }>>`) is read; if the guard still refuses a body, name the return type (`type Row = { ... }`, then `Promise<ParseResult<Row>>`) and try again. THE ROUTE is one plain string literal, `route: '/invoices/{invoiceId}'`: never a template (`` `/invoices/${id}` ``), a concatenation or a name, because the client encodes what goes in `params` (an id such as `INV/2026/1` is sent as `INV%2F2026%2F1`); every `{name}` in the route has a `params` key and every `params` key a placeholder (`route-literal`). NOTHING else may sit between an endpoint and its caller (`src-content`): every other exported function in `src/` is a PURE HELPER (it builds a config, a params object or a route string) and may not USE an endpoint it IMPORTS from another file (call it, pass it on, assign, return or export it, under its name or an alias, or through a namespace import; a type-only import and `typeof` are fine) nor CALL one declared in its own file, `await`, be `async`, use `.then(` / `.catch(` / `.finally(` or `new Promise`. A function such as `getInvoiceTidy` (call `getInvoice`, then trim the memo) is written in YOUR code, where the typed result is visible, never in `src/`. The rule reads imports, not scopes: a word that merely equals an endpoint's name (a parameter, a local, a destructured name, a key, a type member, a shorthand) is not a finding, with two exceptions that still go by the name: a CALL of that word inside the file that declares the endpoint (a parameter or local with the endpoint's name, called there, is refused: rename it), and a value imported by a relative path under an endpoint's name, whichever file it comes from. `request.ts` and `parse.ts` are not read by `src-content` (they define and forward `request`); each may export only the names it exports today, pinned in `EXPORT_PINS` of `test/guard.test.ts` (`export-pin`), so a new function goes in a file of its own. Advice, not something the guard depends on: name an endpoint `<verb><Resource>` (`getAccount`, `listAccounts`, `renameAccount`), which keeps names unlikely to collide with ordinary words. The success status is the spec's `status`
   (default 200: a create writes `status: 201`); any other 2xx is an `http` error carrying that status.
7. Export the function and its types from `src/index.ts` (the package's public surface; the only file that may
   re-export a schema binding). `src/index.ts` holds ONLY `export ... from '...'` and `export type ... from '...'` statements (and comments): no function, constant or import is written there (`src-content`). A schema is a value: each `...Schema` that `src/index.ts` exports goes into `PINNED_VALUES`
   in `test/endpoints.test.ts` (step 8), or the suite names it as an unpinned export.
8. Add one row to `ENDPOINTS` in `test/endpoints.test.ts`: the function by name, example arguments (`config` first and
   `options` last: `(c, o) => [c, id, o]`, so an abort is tried), the good fixture of step 4 that answers it, the
   method and URL it sends (they must equal the `request` the fixture recorded, so a fixture recorded for a GET is not
   reused by a PATCH: record its own) and `schema` (REQUIRED on a JSON row: a schema of `TARGETS`, and the fixture is one
   of that schema's fixtures), plus `nullable` in the grammar of step 3; and add the new `...Schema` names exported in step 7
   to `PINNED_VALUES` in the same file. A new exported function with no row fails
   `every exported function is a row of ENDPOINTS`, naming it and this step. A function that is not an endpoint (a
   helper such as `withTrace`, written in a file next to `src/endpoints.ts` and re-exported from `src/index.ts`) needs a PINNED entry in `NOT_ENDPOINTS` with its reason and
   example arguments, and its name in `PINNED_NOT_ENDPOINTS`; the suite calls it with those arguments and fails if it
   fetches. Do not re-export a helper that need not be public.

An endpoint that returns NO content (a DELETE answering 204) has no schema: call `request` with
`expect: 'no-content'` (see `deleteAccount`), which yields `{ ok: true, value: undefined }` only for an empty 204 / 205.
Record `fixtures/<name>.204.json` (`bodyText: ""`; a 205 is recorded the same way) and the two that must NOT pass (a
204 carrying a body, a 200 carrying a body) and list them in `test/replay.test.ts`: `NO_CONTENT_GOOD` is a LIST (add
each empty answer to it) and `NO_CONTENT_BAD` the ones that must fail. Its `ENDPOINTS` row (step 8) says `noContent: true`:
ONE no-content row per DELETE is enough (a test requires a 204 row and a 205 row among all rows, and `deleteAccount`
already has both), and a new DELETE adds its 204 fixture to `NO_CONTENT_GOOD` and its row; a DELETE that answers 205 adds a second.

### Headers on every call

A generic wrapper around `request` that takes a spec (`send(config, spec)`) is NOT possible, by design: the spec literal,
schema included, is written at every call, which is what lets the guard read it (`schema-form`, `pinned-name`). The
sanctioned way to send a header on every call is a CONFIG helper, a function that returns a `config` with the header, with
the literal spec still written at each call:

```ts
export function withTrace(config: ClientConfig, traceId: string): ClientConfig {
  return { ...config, headers: { ...config.headers, 'x-trace-id': traceId } };
}
// each endpoint still returns request(...) directly, with the literal spec written in it (`endpoint-shape`):
export function listAccountsTraced(config: ClientConfig, traceId: string): Promise<ParseResult<PageOf<Account>>> {
  return request(withTrace(config, traceId), { method: 'GET', route: '/accounts', schema: AccountPageSchema });
}
```

A helper such as `withTrace` is not an endpoint. Write it in a `src/` file next to `endpoints.ts` (never in `src/index.ts`, which only re-exports) and, if you re-export it there, give it a PINNED
entry in `NOT_ENDPOINTS` (reason and example arguments) and its name in `PINNED_NOT_ENDPOINTS` in `test/endpoints.test.ts`:
the suite calls it and fails if it fetches.

### Optional fields

This client REFUSES optional keys. A key the API sometimes omits cannot be declared (`.optional()`, `.nullish()` and `z.optional(...)` are findings of the guard, and the schema walk refuses an `optional` node): ask the API to always send the key, `null` when it is empty, and declare it `.nullable()` (steps 3 to 5). The reason is the contract at the top of this file: a missing key and a present one are two shapes, and a client that accepts both has to say what the missing one means, which is a coerced value or a blank.

### Leaf kinds

The schema leaves that exist, each STRICT (no coercion, no default, no catch):

- `z.string()` with `.min`, `.max`, `.regex` (and `z.iso.datetime()`);
- `z.int()` with `.positive`, `.nonnegative` (and `.min`, `.max`);
- `z.boolean()`: only `true` and `false`; `"true"`, `1` and `null` are refused;
- `z.literal(<a string, number or boolean>)`: exactly that value; the walk fails on `null`, `undefined`, a bigint or an
  object;
- `z.enum([<string literals>])`: one of the listed strings; the walk fails when a member is not a string;
- structure: `z.strictObject`, `z.array`, `.nullable()` (only on an `ALLOWED` path), `.superRefine` that reports a path and
  a code.

`z.union`, `z.optional` / `.optional()` (see "Optional fields"), `z.record`, `z.any`, `z.unknown`, `z.coerce.*`, `z.date` and `z.bigint` are NOT
supported and are refused with a message (the guard: "not on the zod allow-list"; the walk: "a '<kind>' node is
refused", and for `z.coerce.*` "a coercing <kind>", for example "a coercing number").

To add another leaf kind there are two lists, and each is pinned by one line in the test file next to it (edit that line
too: it is how a widening shows in review):

- `ZOD_MEMBERS` in `test/guard.test.ts` (so that `z.<kind>` may be written in a schema file; its pin is the
  `[...ZOD_MEMBERS].sort()` line of "every shipped form is clean");
- `LEAF_KINDS` in `test/schema-walk.ts` (so that the walk checks the node as a strict leaf; its pin is the `LEAF_KINDS`
  line of `test/schema-walk.test.ts`).

A STRING FORMAT (`z.uuid()`, `z.email()`) is a `string` node to the walk, which already checks it: it needs only the first
list. A kind with a node type of its own (`z.null()`) needs both: with only the first the walk says "a 'null' node ... needs
'null' on LEAF_KINDS in test/schema-walk.ts"; with only the second the guard says it is not on the zod allow-list and names
`ZOD_MEMBERS`. Then add its flips to the generator in `test/support/variants.ts` if it needs any beyond the generic ones, and a
control for it in the tests of those files. The live case "a new leaf kind" of `scripts/tests/web-api-client-selftest.sh`
does exactly this on a scratch copy (`z.uuid()` with the first list, `z.null()` with both, and each with a list left out).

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
