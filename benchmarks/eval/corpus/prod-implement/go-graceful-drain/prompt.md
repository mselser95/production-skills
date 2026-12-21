Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`go test ./...`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket OPS-310. On a deploy the pod gets SIGTERM, the service cancels the context it passed to `Pool.Run`, and `Run` returns at once while handlers are still halfway through a job: orders are left half-written. Give the pool a graceful shutdown in `pool.go`. Add a field `DrainTimeout time.Duration` to `Pool` and two exported sentinel errors `ErrBadConfig` and `ErrDrainTimeout`.
- Before doing anything, `Run` returns `ErrBadConfig` (and starts no goroutine and no job) if `Workers < 1`, `Handle` is nil, `Jobs` is nil, or `DrainTimeout < 0`. A zero `DrainTimeout` means the default of 30 seconds, so existing callers keep working.
- Until the context is cancelled the pool behaves as today: up to `Workers` handlers at once, `Run` returns nil once `Jobs` is closed and every received job has been handled.
- When the context is cancelled, no worker takes another job from `Jobs`: a handler that is already running is left to finish, and whatever is still queued in the channel stays there unread. (A job a worker had already received when the cancellation arrived is that worker's and is handled.) A context that is already cancelled when `Run` is called starts no job.
- `Run` then waits for the handlers that are running. If they all finish within `DrainTimeout` (counted from the cancellation) `Run` returns nil, and only after the last of them has returned. If some are still running when it expires, `Run` returns `ErrDrainTimeout` (`errors.Is` must hold, wrapping it with the number of handlers still running is fine) without waiting further.
- `Run` no longer returns `ctx.Err()`.

Existing tests must keep passing.
