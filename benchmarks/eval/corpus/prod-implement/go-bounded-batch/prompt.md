Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`go test ./...`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket OPS-77. `batch.Map` starts one goroutine per item, so a 50,000-item batch opens 50,000 connections at once, and it cannot be stopped. Add `MapN(ctx context.Context, workers int, items []string, fn func(context.Context, string) (string, error)) ([]string, error)` to the `batch` package, plus two exported sentinel errors, `ErrBadWorkers` and `ErrPanicked`. `Map` stays as it is.
- `workers < 1` returns `nil, ErrBadWorkers` and `fn` is never called. A `ctx` that is already cancelled returns `nil, ctx.Err()` and `fn` is never called.
- At most `workers` calls to `fn` are in flight at any moment, and a batch with enough items does reach `workers`.
- Results come back in input order. A batch with no items returns an empty result and a nil error.
- The first failure stops the batch: no item that has not started yet is started afterwards, the `context.Context` handed to the calls still in flight is cancelled, and `MapN` returns `nil` and THAT first error itself (so `errors.Is(err, thatError)` holds even though the in-flight calls then fail with `context.Canceled`). `MapN` does not return until every call it started has returned.
- If the caller's `ctx` is cancelled while the batch runs, no new item is started, the in-flight calls see the cancellation, and `MapN` returns `nil` and an error for which `errors.Is(err, context.Canceled)` holds (or `DeadlineExceeded` for a deadline), again only after every started call has returned.
- A panic inside `fn` does not crash the process: it counts as that item's failure, with an error for which `errors.Is(err, ErrPanicked)` holds and whose text contains the panic value.

Existing tests must keep passing.
