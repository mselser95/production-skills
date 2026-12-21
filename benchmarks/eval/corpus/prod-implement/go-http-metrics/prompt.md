Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`go test ./...`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket OBS-58. The API has no request metrics. Add an instrumentation middleware to the `obs` package (a new file; the registry stays as it is): `Instrument(reg *Registry, routes []string, now func() time.Time, next http.Handler) http.Handler`.
- It records two metrics in `reg`. The counter `http_requests_total` has the labels `method`, `route` and `code`, and goes up by one per request, after `next` has run. The histogram `http_request_duration_seconds` has the label `route` and the buckets 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10 (register it on `reg` with those buckets), and observes the request's duration in seconds.
- The duration comes from `now`, never from the system clock: call `now()` exactly once before `next` runs and exactly once after it returns (or panics), and observe `after.Sub(before).Seconds()`.
- `route` is the template that matches the request path, taken from `routes` (the first match in the order given); a template is a path whose `{name}` segments match any one non-empty segment, everything else matches literally, and the segment counts must be equal (`/orders/{id}` matches `/orders/17`, not `/orders/17/lines` and not `/orders/`). A path that matches no template is labelled `other`: the raw path must never become a label value.
- `method` is the request method when it is one of GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS, and `other` for any other value.
- `code` is the status the handler wrote, as a decimal string: the first status passed to `WriteHeader` counts (later calls do not change it); a handler that calls `Write` without `WriteHeader` is `200`; a handler that writes nothing at all is `200` too.
- If `next` panics, the request is still recorded, with code `500` and its duration, and then the same panic continues up the stack unchanged.
- The middleware must not change what the client sees (headers, status and body pass through).

Existing tests must keep passing.
