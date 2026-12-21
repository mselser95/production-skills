Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`go test ./...`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket API-1021. `api.MapError` compares errors with `==`, so as soon as a use case wraps an error (`fmt.Errorf("load order: %w", domain.ErrNotFound)`) the client gets a 500 whose message is the internal error text, and several of the service's errors are not mapped at all. Fix it; the `Problem` type and the signature stay. Match with `errors.Is` / `errors.As` so wrapped errors count, and use these rows (the first matching row in this order wins when an error (for example an `errors.Join`) matches several):
- `nil`: 200, code `ok`, empty message (as today).
- `domain.ErrNotFound`: 404, code `not_found`, message exactly `resource not found`.
- `domain.ErrConflict`: 409, code `conflict`, message exactly `conflict`.
- `*domain.ValidationError` (found with `errors.As`): 422, code `validation_failed`, message `<Field>: <Reason>` built from the error found.
- `*domain.RateLimitError` (found with `errors.As`): 429, code `rate_limited`, message exactly `rate limited`, `RetryAfter` = the error's `After` in whole seconds rounded UP, and at least 1.
- `context.DeadlineExceeded`: 504, code `timeout`, message exactly `upstream timed out`.
- `context.Canceled`: 499, code `client_closed`, message exactly `request canceled`.
- `domain.ErrUpstream`: 502, code `bad_gateway`, message exactly `upstream failure`.
- anything else: 500, code `internal`, message exactly `internal error`. The text of the original error must never reach the client, for any row: the messages above are fixed strings, never the wrapped chain's text (the only dynamic part is the validation row's `Field: Reason`).

Existing tests must keep passing.
