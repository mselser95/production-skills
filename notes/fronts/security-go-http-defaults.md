# Go net/http server: secure defaults (security front, p12)

Sources: net/http package docs (https://pkg.go.dev/net/http#Server,
https://pkg.go.dev/net/http#MaxBytesReader), Cloudflare's write-up on Go
server timeouts (https://blog.cloudflare.com/the-complete-guide-to-golang-net-http-timeouts/),
OWASP denial-of-service cheat sheet (https://cheatsheetseries.owasp.org/cheatsheets/Denial_of_Service_Cheat_Sheet.html),
gosec rule G112, the Slowloris lint (https://github.com/securego/gosec).

## Findings, in our words

- A zero-valued `http.Server` limits nothing. A client that sends headers one
  byte at a time keeps a goroutine and a socket alive as long as it likes.
  `ReadHeaderTimeout` is the cheapest control against that.
- `http.ListenAndServe` and its siblings build such a zero-valued server inside
  the call, so they cannot be hardened; code should construct the `Server`.
- `ReadTimeout` bounds header plus body; `WriteTimeout` bounds the response;
  `IdleTimeout` bounds a keep-alive between requests (unset, it falls back to
  ReadTimeout, which may also be unset). A streaming endpoint (pprof profile
  and trace) is the legitimate exception for `WriteTimeout`.
- `MaxHeaderBytes` defaults to 1 MiB per request; lowering it caps memory per
  connection. Body size is a separate control: wrap `r.Body` with
  `http.MaxBytesReader` on every write endpoint and map its `*http.MaxBytesError`
  to 413, not a generic 400, so a caller can tell "too big" from "malformed".
- `Shutdown(ctx)` drains in-flight requests but waits forever when ctx has no
  deadline; pass a bounded context that is not derived from the already
  cancelled signal context.

## Audit of prod-new/template and template-crud

| server | before | after |
|---|---|---|
| health/metrics (healthhttp) | ReadHeaderTimeout only | + Read/Write/Idle timeouts, MaxHeaderBytes |
| pprof (pprofhttp) | ReadHeaderTimeout only | + ReadTimeout, Idle, MaxHeaderBytes; no WriteTimeout by design |
| API (template-crud serveAPI) | ReadHeaderTimeout only; oversize body gave 400 | + Read/Write/Idle, MaxHeaderBytes; oversize body gives 413 |
| all | Shutdown with a 5s deadline | unchanged |

Enforcement: `internal/architecture/httpserver_test.go` (AST scan; fails on a
bare ListenAndServe or a Server literal lacking ReadHeaderTimeout, IdleTimeout
or MaxHeaderBytes; a self-test proves the scan is not vacuous) and
`invoicehttp/bodylimit_test.go` (oversized body gives 413).
