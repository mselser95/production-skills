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
	"os"
	"os/signal"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib" // registers the "pgx" database/sql driver

	"github.com/<OWNER>/<SERVICE>/internal/adapter/in/healthhttp"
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
	// root's. The CRUD Service has no span port yet (owed), so nothing starts
	// spans from it today; the OTLP failure counter below is live regardless.
	_, shutdownTraces, err := observability.NewTracer(ctx, observability.TracerOptions{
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

	dsn := os.Getenv(databaseURLEnv)
	if dsn == "" {
		return errNoDatabaseURL
	}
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

	// The use-case surface. No inbound transport is wired for it yet (the
	// event-sourced root has none either: health and pprof only); it is built
	// here so a wiring fault fails the boot, and the inbound adapter that
	// takes it is where a new service starts.
	if _, err := app.NewService(invoicerepo.NewSQL(db)); err != nil {
		return err
	}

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

	if cfg.PprofPort != 0 {
		pprofLis, err := net.Listen("tcp", portAddr(cfg.PprofPort))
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

// portAddr returns the listen address for port, or an ephemeral loopback
// port ("127.0.0.1:0") when port is 0.
func portAddr(port int) string {
	if port == 0 {
		return "127.0.0.1:0"
	}
	return ":" + strconv.Itoa(port)
}
