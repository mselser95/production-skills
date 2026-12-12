// Command svc is the composition root of the CRUD example -- and ONLY the
// composition root. The Service is wired over the SQL repository (pgx stdlib
// driver); there is no event log, outbox or relay: the current row is the
// state. Same process surface as the event-sourced root: health/ready/metrics
// on HEALTH_PORT, optional pprof, structured logs and traces, graceful stop
// on SIGINT/SIGTERM.
package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib" // registers the "pgx" database/sql driver

	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/healthhttp"
	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/invoicehttp"
	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/pprofhttp"
	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/platform/buildinfo"
	"github.com/<OWNER>/<SERVICE>/internal/platform/config"
	"github.com/<OWNER>/<SERVICE>/internal/platform/observability"
)

// serviceName identifies this process in the exported OTel resource and is
// the instrumentation scope name on every bridged log record.
const serviceName = "<SERVICE>"

// databaseURLEnv names the Postgres connection string. Read here, not in
// internal/platform/config, because the config package is shared with the
// event-sourced example; moving it there is owed (see template-crud/README).
const databaseURLEnv = "DATABASE_URL"

// apiPortEnv names the invoice API's port (default 8080; 0 = ephemeral
// loopback, as the health and pprof ports). Read here for the same reason as
// databaseURLEnv.
const apiPortEnv = "API_PORT"

// API_ADDR is the invoice API's full listen address. Unset, the API binds
// 127.0.0.1:API_PORT. A non-loopback address (":8080", "0.0.0.0:8080", a
// pod IP) is a deliberate act AND requires authentication: the process refuses
// to start on one unless API_AUTH_TOKENS (comma-separated) or
// API_AUTH_TOKENS_FILE (one per line) names at least one bearer token.
const (
	apiAddrEnv       = "API_ADDR"
	apiTokensEnv     = "API_AUTH_TOKENS"
	apiTokensFileEnv = "API_AUTH_TOKENS_FILE"
)

// errAPIAuthRequired is a start-up fault: a non-loopback API without a credential.
var errAPIAuthRequired = errors.New(apiAddrEnv + " is not loopback: refusing to serve the invoice API without " + apiTokensEnv + " or " + apiTokensFileEnv)

// errNoDatabaseURL is a start-up fault: the process cannot serve without it.
var errNoDatabaseURL = errors.New(databaseURLEnv + " is not set")

// Process exit codes: 0 clean stop, 1 failed to start.
const exitFailedToStart = 1

// exitCodeFor maps a boot error to the process exit code. A CRUD service has
// no journal that can refuse recovery, so every boot error is the same code.
func exitCodeFor(error) int { return exitFailedToStart }

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()

	if err := run(ctx); err != nil {
		// A LOCAL bootstrap logger: the process logger may not exist yet.
		boot := observability.NewBootstrapLogger(os.Stderr)
		boot.ErrorContext(ctx, "svc: fatal", "error", err)
		cancel()
		os.Exit(exitCodeFor(err))
	}
}

// dbHealth adapts the connection pool to healthhttp's writability gate: the
// store is writable when the database answers a ping.
type dbHealth struct{ db *sql.DB }

// Writable reports whether the database answered within a short deadline.
func (h dbHealth) Writable() bool {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	return h.db.PingContext(ctx) == nil
}

func run(ctx context.Context) error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	build := buildinfo.Get()

	logger, shutdownLogs, err := observability.NewLogger(ctx, os.Stdout, observability.LogOptions{
		Level:          cfg.LogLevel,
		Export:         cfg.LogExport,
		ServiceName:    serviceName,
		ServiceVersion: build.Revision,
	})
	if err != nil {
		return err
	}
	defer func() {
		flushCtx, cancelFlush := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancelFlush()
		_ = shutdownLogs(flushCtx)
	}()

	// The trace backend is initialised and flushed like the event-sourced
	// root's, and handed to the Service below (svc.SetTracer(adaptTracer(..))).
	observability.InstallPropagation()
	tracer, shutdownTraces, err := observability.NewTracer(ctx, observability.TracerOptions{
		Mode:           cfg.Tracing,
		Endpoint:       cfg.TracingEndpoint,
		ServiceName:    serviceName,
		ServiceVersion: build.Revision,
		Logger:         logger,
	})
	if err != nil {
		return err
	}
	defer func() {
		flushCtx, cancelFlush := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancelFlush()
		if err := shutdownTraces(flushCtx); err != nil {
			logger.ErrorContext(flushCtx, "svc: trace flush failed; the last batch of spans was lost", "error", err)
		}
	}()

	apiPort := 8080
	if v := os.Getenv(apiPortEnv); v != "" {
		if apiPort, err = strconv.Atoi(v); err != nil {
			return fmt.Errorf("%s: %w", apiPortEnv, err)
		}
	}
	apiAddr, apiAuth, err := resolveAPI(apiPort, os.Getenv(apiAddrEnv), os.Getenv(apiTokensEnv), os.Getenv(apiTokensFileEnv))
	if err != nil {
		return err
	}

	dsn := os.Getenv(databaseURLEnv)
	if dsn == "" {
		return errNoDatabaseURL
	}

	// Bound (and the no-auth loopback rule enforced) BEFORE anything else is
	// opened: a refused address fails fast, with nothing to unwind.
	apiLis, err := listenAPI(apiAddr, apiAuth)
	if err != nil {
		return err
	}
	defer func() { _ = apiLis.Close() }() // no-op once serveAPI closed it

	db, err := sql.Open("pgx", dsn)
	if err != nil {
		return fmt.Errorf("open database: %w", err)
	}
	defer func() { _ = db.Close() }()

	// Ready only once the database has answered at least once: the CRUD
	// analogue of "recovery succeeded".
	var recovered atomic.Bool
	pingCtx, cancelPing := context.WithTimeout(ctx, 10*time.Second)
	pingErr := db.PingContext(pingCtx)
	cancelPing()
	if pingErr != nil {
		return fmt.Errorf("ping database: %w", pingErr)
	}
	recovered.Store(true)

	svc, err := app.NewService(invoicerepo.NewSQL(db))
	if err != nil {
		return err
	}
	svc.SetTracer(adaptTracer(tracer))

	healthSrv := healthhttp.New(nil, healthhttp.Options{
		Log:                dbHealth{db: db},
		Recovered:          recovered.Load,
		PodID:              cfg.PodID,
		ConfigIdentity:     cfg.Identity(),
		ViolationCooldown:  cfg.InvariantViolationCooldown,
		OTLPExportFailures: observability.OTLPExportFailures,
	})

	var wg sync.WaitGroup

	healthLis, err := net.Listen("tcp", portAddr(cfg.HealthPort))
	if err != nil {
		return err
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		if err := healthSrv.ServeListener(ctx, healthLis); err != nil {
			logger.ErrorContext(ctx, "svc: health server", "error", err)
		}
	}()
	logger.InfoContext(ctx, "svc: serving health", "addr", healthLis.Addr().String())

	var apiOpts []invoicehttp.Option
	if apiAuth != nil {
		apiOpts = append(apiOpts, invoicehttp.WithAuthenticator(apiAuth))
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		if err := serveAPI(ctx, apiLis, withTraceContext(invoicehttp.New(svc, apiOpts...))); err != nil {
			logger.ErrorContext(ctx, "svc: invoice api", "error", err)
		}
	}()
	logger.InfoContext(ctx, "svc: serving invoice api", "addr", apiLis.Addr().String())

	if cfg.PprofPort != 0 {
		pprofLis, err := net.Listen("tcp", pprofAddr(cfg.PprofPort, cfg.PprofAddr))
		if err != nil {
			return err
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := pprofhttp.ServeListener(ctx, pprofLis); err != nil {
				logger.ErrorContext(ctx, "svc: pprof server", "error", err)
			}
		}()
		logger.InfoContext(ctx, "svc: serving pprof", "addr", pprofLis.Addr().String())
	}

	<-ctx.Done()
	logger.InfoContext(ctx, "svc: shutting down")
	wg.Wait()
	return nil
}

// adaptTracer bridges observability.Tracer into app.SpanFunc: the ONE place
// that knows both types. The context is threaded through in both directions
// (a child of the caller's span; the span's context handed to the repository).
func adaptTracer(tr observability.Tracer) app.SpanFunc {
	return func(ctx context.Context, name string, attrs map[string]string) (context.Context, func(error)) {
		ctx, span := tr.StartSpan(ctx, name, attrs)
		return ctx, func(err error) {
			span.RecordError(err)
			span.End()
		}
	}
}

// withTraceContext makes a request's span a child of the caller's trace by
// extracting the W3C traceparent from the headers into the request context.
func withTraceContext(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		next.ServeHTTP(w, r.WithContext(observability.ExtractTraceContext(r.Context(), r.Header)))
	})
}

// serveAPI serves h on lis until ctx is cancelled, then shuts down gracefully
// (same conventions as healthhttp.ServeListener: ReadHeaderTimeout against
// Slowloris, a bounded drain).
func serveAPI(ctx context.Context, lis net.Listener, h http.Handler) error {
	srv := &http.Server{
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    1 << 16,
	}
	errCh := make(chan error, 1)
	go func() { errCh <- srv.Serve(lis) }()
	select {
	case <-ctx.Done():
		shutdownCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancel()
		return srv.Shutdown(shutdownCtx)
	case err := <-errCh:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	}
}

// portAddr returns the listen address for port, or an ephemeral loopback
// port ("127.0.0.1:0") when port is 0.
//
// Health keeps the all-interfaces binding on purpose: kubelet probes reach
// the pod IP, not loopback (deploy/k8s liveness/readiness), so a loopback
// health listener would fail every probe. pprof does NOT use this helper.
func portAddr(port int) string {
	if port == 0 {
		return "127.0.0.1:0"
	}
	return ":" + strconv.Itoa(port)
}

// listenAPI binds addr and decides on the BOUND address, never on the name:
// without auth the listener must be loopback (a hosts/resolver entry can map
// "localhost" elsewhere, and ":8080" binds every interface). Otherwise the
// listener is closed and errAPIAuthRequired returned.
func listenAPI(addr string, auth invoicehttp.Authenticator) (net.Listener, error) {
	lis, err := net.Listen("tcp", addr)
	if err != nil {
		return nil, err
	}
	if auth == nil {
		ta, ok := lis.Addr().(*net.TCPAddr)
		if !ok || !ta.IP.IsLoopback() {
			_ = lis.Close()
			return nil, errAPIAuthRequired
		}
	}
	return lis, nil
}

// resolveAPI decides the API's listen address and authenticator. The default
// is loopback; listenAPI refuses a non-loopback BOUND address without a token source.
// A token source is honoured on loopback too (the API then requires it).
// Errors never carry token values.
func resolveAPI(port int, addrOverride, tokens, tokensFile string) (string, invoicehttp.Authenticator, error) {
	addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
	if addrOverride != "" {
		addr = addrOverride
	}
	var list []string
	if tokens != "" {
		list = append(list, invoicehttp.ParseTokens(tokens)...)
	}
	if tokensFile != "" {
		fromFile, err := invoicehttp.TokensFromFile(tokensFile)
		if err != nil {
			return "", nil, fmt.Errorf("%s: %w", apiTokensFileEnv, err)
		}
		list = append(list, fromFile...)
	}
	if len(list) == 0 {
		return addr, nil, nil
	}
	auth, err := invoicehttp.NewBearerTokens(list)
	if err != nil {
		return "", nil, fmt.Errorf("api auth tokens: %w", err)
	}
	return addr, auth, nil
}

// pprofAddr returns pprof's listen address. pprof hands out heap and
// goroutine dumps and CPU profiles, so it binds LOOPBACK by default
// ("127.0.0.1:<port>"); exposing it beyond the pod is an explicit opt-in
// through PPROF_ADDR (override, a full host:port).
func pprofAddr(port int, override string) string {
	if override != "" {
		return override
	}
	return "127.0.0.1:" + strconv.Itoa(port)
}
