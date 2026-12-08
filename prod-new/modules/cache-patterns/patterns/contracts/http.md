# HTTP caching in a shared cache

What a SHARED cache (a reverse proxy or a CDN edge) may store, how long it may serve it, and when it must ask the origin first. The rules are written in this module's own words and cite the HTTP caching specification (RFC 9111) and the stale-while-revalidate / stale-if-error extension (RFC 5861) by section; where this contract is stricter or looser than the text, it says so. It is a model for vectors, not a proxy.

Reference subject: `http_shared_cache` (`patterns/ref/http.py`). Vectors: `patterns/vectors/http.json` (its own vector shape: `patterns/vectors/SCHEMA.md`, "The http pattern"). Header lint for a service's own routes: `scripts/http_cache_lint.py`.

## Contract

1. Model. Time is a whole number of seconds that only a `tick` moves. Dates (`Date`, `Expires`, `Last-Modified`) are integers on that clock, not HTTP-date text. The cache stores only the response to a GET with status 200, keyed by the URL and then by the request headers the response names in `Vary` (rule 6). The response delay between origin and cache is zero, so the stored age starts at the larger of the apparent age and the `Age` header (rule 8).
2. Storable (RFC 9111 section 3, section 5.2.2). Not stored: a response with `no-store`; a response with `private` (this cache is shared; the field-qualified form is treated as the plain form, which is stricter than the text); a response whose status is not 200; a response that sets a cookie (rule 4); a response to a request with `Authorization` unless rule 5 allows it. Everything else is stored, with a lifetime from rule 7.
3. `no-cache` in a response (RFC 9111 section 5.2.2.4) is NOT `no-store`: the response is stored, and every use is preceded by a successful validation. House rule, stricter than the text needs: such a response is never served stale, neither under stale-while-revalidate nor under stale-if-error.
4. `Set-Cookie` in a response. House rule (config `set_cookie: never-store`, the default): a response that sets a cookie is never stored, because replaying it hands one visitor's session to the next. The RFC itself does not forbid storing such a response (its security discussion says a cookie does not by itself prevent caching and tells servers to use `Cache-Control` for that), so config `set_cookie: store` follows the text and the vector `http.set-cookie-storage-leaks-the-cookie-to-the-next-user` records what that costs.
5. `Authorization` on the request (RFC 9111 section 3.5). A shared cache stores the response to such a request, and reuses a stored response for such a request, only when the response says `public`, `must-revalidate` or `s-maxage`. Both directions are checked: storing, and reusing something that an anonymous request stored.
6. Cache key and `Vary` (RFC 9111 section 2, section 4.1). A stored response matches a request when the URL is equal and, for each header named in the response's `Vary`, the request's value equals the value the stored response was made for (absent equals absent). Values are compared exactly: normalising `Accept-Encoding` or `Accept-Language` is a production concern outside this contract. `Vary: *` never matches. A header that `Vary` does not name is not part of the key. A new response replaces the stored variants that the request would have matched.
7. Freshness lifetime (RFC 9111 section 4.2.1). In order: `s-maxage`, then `max-age`, then `Expires` minus `Date`; the first present wins even when it is shorter. An unparsable value counts as 0. Heuristic freshness (section 4.2.2) is NOT used: a response with none of the three has lifetime 0, so every use is validated. A response is fresh while its age is below its lifetime.
8. Age (RFC 9111 section 4.2.3, section 5.1). Initial age = the larger of (now minus `Date`, floored at 0) and the `Age` header; current age = initial age + seconds since stored. A response served from the cache carries `Age: <current age>`. A response that arrives already aged therefore has less freshness left, and a stale `Date` ages it too.
9. Validation (RFC 9111 section 4.3). A stored response that is stale, or marked `no-cache`, or refused by the request (rule 13) is validated before use: a conditional request with the stored `ETag` as `If-None-Match`, else the stored `Last-Modified` as `If-Modified-Since`, else an unconditional one. A 304 refreshes the stored response (section 4.3.4): the 304's headers replace the stored ones (so a new `Cache-Control` takes effect) and the age restarts, with no second body transfer. A 200 replaces the stored response; when that 200 may not be stored the old copy is removed, never kept.
10. Stale serving (RFC 9111 section 4.2.4) is forbidden for `must-revalidate`, `proxy-revalidate` (the same for a shared cache) and `no-cache`, and never happens for a request that demanded a fresh answer (rule 13). `s-maxage` is the awkward case: RFC 9111 section 5.2.2.10 reads it as carrying `proxy-revalidate`, which would forbid the two stale windows below for every response that uses `s-maxage`, while CDNs commonly honour them. Config `strict_s_maxage` selects: `false` (default, a DEVIATION from the literal reading) lets `s-maxage` responses use the windows; `true` follows the text.
11. `stale-while-revalidate=N` (RFC 5861 section 3). A stale response whose staleness (age minus lifetime) is below N seconds is served at once, and one background validation is queued for that stored response (a second request does not queue another). The validation is triggered by a request, never by the clock; in the vectors it runs on the `drain` step. A failed background validation leaves the stored response in place. From N seconds of staleness on, the request waits for the validation. The window is counted from the end of freshness; freshness itself is unchanged.
12. `stale-if-error=N` (RFC 5861 section 4). When a validation meets a connection failure or an origin answer of 500, 502, 503 or 504, and the staleness is below N seconds, the stale response is served. Otherwise a connection failure becomes a 504 from the cache and an origin 5xx is passed through; neither is stored. Rule 10 gates this too: with `must-revalidate` the answer is the 504 or the 5xx.
13. Request directives honoured (RFC 9111 section 5.2.1): `no-cache` (validate before use), `max-age=N` (a stored response older than N seconds is validated even if still fresh), `only-if-cached` (answer from a fresh stored response, else 504; the origin is never contacted). Ignored: `max-stale`, `min-fresh`, `no-store` and `no-transform` on the request, `Pragma`.
14. Unsafe methods (RFC 9111 section 4.4). A POST, PUT, DELETE or PATCH is passed to the origin; if the origin answers below 400, every stored response for that URL is removed. An error answer invalidates nothing. Invalidation by `Location` / `Content-Location`, and by purge, is out of scope.

## Out of scope

Range requests and partial content; HEAD; `Cache-Status` and other cache diagnostics; targeted CDN cache control (`CDN-Cache-Control`, surrogate keys, purge by tag); cache groups; `Pragma`, `Warning`, `must-understand`; the `immutable` extension; the field-qualified forms of `private` and `no-cache`; Vary normalisation; heuristic freshness; request collapsing across clients (see `contracts/stampede.md` for the lock and lease shapes); real HTTP-date parsing; a real proxy or CDN. A vector here proves the contract's rule against the reference, not any product's behaviour.

## Failure modes

- A per-user response stored by the shared cache and replayed to another user (`private` ignored, `Authorization` ignored, a cookie-setting response stored).
- A variant served to a request it was not made for (`Vary` ignored, an absent header treated as a match).
- A revalidation that does not happen (`no-cache` treated as plain freshness), or one that happens and does not renew (a 304 that leaves the old age or the old headers).
- A stale copy served when the origin owner forbade it (`must-revalidate`), or beyond its window.
- A lifetime taken from the wrong header, or an `Age` ignored, so a response lives longer than the origin allowed.
- A write that does not pass through this cache is invisible until the lifetime ends (vector `http.origin-change-is-invisible-until-the-lifetime-ends`).

## Bound

A stored response is served without validation for at most its lifetime minus the age it arrived with. Beyond that it is served only (a) under `stale-while-revalidate`, for less than N more seconds, and the background validation only has to be asked for by a request inside that window, (b) under `stale-if-error`, while the origin is failing, for less than N more seconds. Never for `must-revalidate`, `proxy-revalidate`, `no-cache`, or a request that demanded freshness. A change made at the origin by any route except an unsafe request through this same cache is visible at the latest when the stored lifetime ends; with several cache nodes each holds its own copy and clock, so the bound is per node.

## Vectors

- `http.fresh-response-is-a-hit`: a response with a max-age is stored and served from the cache while its age is below the lifetime; the cache reports that age
- `http.private-response-is-never-served-to-a-second-user`: a private response is not stored by a shared cache: a second user is fetched their own page, never the first user's
- `http.no-store-is-never-stored`: a response marked no-store is not stored even with a max-age, so every request reaches the origin
- `http.no-cache-is-stored-but-never-used-unvalidated`: no-cache is not no-store: the response IS stored, and every use is preceded by a validation
- `http.no-cache-revalidation-304-sends-no-body`: a not-modified answer to the validation refreshes the stored response without the origin sending the body again
- `http.response-with-set-cookie-is-not-stored-under-the-house-rule`: house rule: a response that sets a cookie is never stored, even when it is declared public with a max-age
- `http.set-cookie-storage-leaks-the-cookie-to-the-next-user`: FAILURE MODE, the RFC-permitted setting set_cookie=store: the stored copy is replayed WITH its Set-Cookie to a second user
- `http.non-200-status-is-not-stored`: this contract stores only status 200: a response with another status is never stored
- `http.authorized-request-response-without-permission-is-not-stored`: a response to a request carrying Authorization is not stored unless it says public, must-revalidate or s-maxage: a later anonymous request gets its own page
- `http.authorized-request-response-with-public-may-be-shared`: contrast: the origin marks the response to an Authorization request public, so the shared copy may be reused
- `http.stored-response-is-not-reused-for-an-authorized-request`: a stored response that carries no permission for Authorization requests is not used to answer one
- `http.vary-separates-variants`: Vary: Accept-Encoding gives each distinct request value its own stored variant, each served only to its own kind
- `http.request-lacking-the-varied-header-gets-its-own-variant`: a request without the header named by Vary does not match a variant stored for a request that had it
- `http.vary-star-never-matches`: a response with Vary: * never matches a later request, so every request reaches the origin
- `http.header-not-named-by-vary-does-not-split-the-cache`: a request header that Vary does not name is not part of the key: two requests differing only in it share one entry
- `http.validation-304-extends-freshness`: a not-modified answer restarts the stored response's age: it is fresh again for a full lifetime without a second body transfer
- `http.validation-304-updates-the-stored-headers`: the headers of a not-modified answer replace the stored ones: a new Cache-Control lifetime takes effect
- `http.validation-200-replaces-the-stored-response`: a full answer to a validation replaces the stored response and is served; the next request hits the new copy
- `http.last-modified-validator-is-used-without-an-etag`: with no entity tag the stored Last-Modified is sent as If-Modified-Since and a not-modified answer refreshes the copy
- `http.non-storable-replacement-evicts-the-old-copy`: when a validation returns a full response that may not be stored (here private), the old stored copy is removed, not kept
- `http.no-explicit-freshness-is-stale-at-once`: heuristic freshness is not used: a response with only a Last-Modified is revalidated on its very next use
- `http.must-revalidate-forbids-stale-when-the-origin-is-down`: must-revalidate forbids serving a stale copy even inside a stale-if-error window: the cache answers 504
- `http.proxy-revalidate-forbids-stale-serving-too`: proxy-revalidate binds a shared cache like must-revalidate: no stale copy when the origin is down
- `http.stale-if-error-serves-stale-within-its-window`: contrast with must-revalidate: when the origin is down and the copy is stale by less than the stale-if-error window, the stale copy is served with its age
- `http.stale-if-error-ends-with-its-window`: once the copy is stale by more than the stale-if-error window the cache stops serving it and answers 504
- `http.origin-5xx-counts-as-an-error-for-stale-if-error`: an origin answering 503 is an error like a connection failure: within the window the stale copy is served, after it the 503 is passed through
- `http.must-revalidate-passes-an-origin-5xx-through`: with must-revalidate an origin 503 is passed through, never replaced by the stale copy
- `http.no-cache-response-is-never-served-stale-on-error`: house rule: a no-cache response is never served without a successful validation, so stale-if-error does not apply to it
- `http.stale-while-revalidate-serves-stale-then-refreshes-in-the-background`: inside the window a stale copy is served at once and one background validation is queued; after it runs the next request hits the refreshed copy
- `http.stale-while-revalidate-asks-the-origin-only-after-the-drain`: the stale answer itself costs no origin call: the validation is queued and the origin is first contacted when it runs
- `http.stale-while-revalidate-window-is-bounded`: past the stale-while-revalidate window the request waits for the validation instead of getting the stale copy
- `http.stale-while-revalidate-queues-one-validation-per-entry`: two requests that find the same stale entry queue ONE background validation
- `http.stale-while-revalidate-is-refused-by-must-revalidate`: must-revalidate wins over stale-while-revalidate: the request waits for the validation
- `http.failed-background-validation-keeps-the-stale-copy`: a background validation that fails leaves the stored copy in place, still served inside the window
- `http.s-maxage-keeps-the-stale-window-by-default`: default setting: s-maxage does not switch off stale-while-revalidate (a deliberate deviation from the literal reading of RFC 9111 5.2.2.10)
- `http.strict-s-maxage-forbids-the-stale-window`: with strict_s_maxage the literal reading holds: s-maxage carries proxy-revalidate, so no stale serving and the request waits for the validation
- `http.s-maxage-beats-max-age`: a shared cache takes s-maxage over max-age, whether it is the longer or the shorter of the two
- `http.max-age-beats-expires`: max-age takes precedence over Expires: the lifetime is 100 although Expires would give 10
- `http.expires-alone-gives-the-lifetime`: with no Cache-Control the lifetime is Expires minus Date
- `http.age-header-reduces-the-remaining-freshness`: a response that arrives already aged (Age: 40) with max-age 60 has 20 seconds left, not 60
- `http.date-header-in-the-past-ages-the-response`: the age also counts the time since the Date header: a response dated 30 seconds before it arrived starts at age 30
- `http.unsafe-method-invalidates-the-url`: a successful POST to a URL removes the stored copy: the next GET reaches the origin
- `http.failed-unsafe-method-invalidates-nothing`: a POST that the origin answers with an error does not invalidate: the stored copy is still served
- `http.origin-change-is-invisible-until-the-lifetime-ends`: FAILURE MODE, the unguarded bound: a change that reaches the origin by any route other than an unsafe request through this cache stays invisible until the stored lifetime ends
- `http.request-no-cache-forces-a-validation`: a request with Cache-Control: no-cache is never answered from a fresh copy without a validation
- `http.request-max-age-0-forces-a-validation`: a request with max-age=0 refuses any copy older than 0 seconds, so a copy that is fresh at age 1 is validated
- `http.request-max-age-limits-the-age-served`: a request max-age lower than the stored age forces a validation even though the copy is still fresh; a higher one does not
- `http.only-if-cached-never-contacts-the-origin`: only-if-cached is answered from a fresh copy or with 504, and the origin is never contacted for it
- `http.only-if-cached-is-not-answered-from-a-stale-copy`: only-if-cached does not trigger a validation and does not use a stale copy: it answers 504 and the origin is not contacted
- `http.forced-validation-is-never-answered-with-stale`: a request that demands a fresh answer (no-cache) is not given the stale copy when the origin is down, even though the copy is fresh and has a stale-if-error window
