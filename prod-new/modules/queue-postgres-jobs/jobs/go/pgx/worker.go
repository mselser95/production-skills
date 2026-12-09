package pgx

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"math/rand/v2"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"pgjobs/core"
)

const (
	pollEvery = 5 * time.Second // the worker polls at least this often, whatever LISTEN says
	reapEvery = 10 * time.Second
)

type Job struct {
	ID      int64
	Kind    string
	Payload []byte
	Attempt int32
}

// Handler must be idempotent: delivery is at least once. Return Permanent(err) for an error no retry can fix.
type Handler func(ctx context.Context, j Job) error

type permanent struct{ error }

func Permanent(err error) error { return permanent{err} }

type Worker struct {
	Pool     *pgxpool.Pool
	Handlers map[string]Handler
	Owner    string
	Queue    string
	LeaseMs  int64 // 0 = 60000

	// Zero values mean the defaults; tests shorten them.
	PollEvery     time.Duration // 0 = 5 s
	ReapEvery     time.Duration // 0 = 10 s
	BackoffBaseMs int64         // 0 = core.BaseMs
	BackoffCapMs  int64         // 0 = core.CapMs
}

// Run claims and runs jobs until ctx ends. Claim, heartbeat, complete and fail are each their own short autocommit statement
// on a pooled connection: no connection or transaction is held while a handler runs.
func (w *Worker) Run(ctx context.Context) error {
	if w.LeaseMs == 0 {
		w.LeaseMs = 60_000
	}
	if w.PollEvery == 0 {
		w.PollEvery = pollEvery
	}
	if w.ReapEvery == 0 {
		w.ReapEvery = reapEvery
	}
	if w.BackoffBaseMs == 0 {
		w.BackoffBaseMs = core.BaseMs
	}
	if w.BackoffCapMs == 0 {
		w.BackoffCapMs = core.CapMs
	}
	listen, err := w.Pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer listen.Release()
	if _, err := listen.Exec(ctx, "LISTEN jobs"); err != nil {
		return err
	}
	var lastReap time.Time
	for ctx.Err() == nil {
		if time.Since(lastReap) >= w.ReapEvery {
			rows, err := w.Pool.Query(ctx, "SELECT job_id, job_queue, new_state FROM jobs.reap()")
			if err != nil {
				return err
			}
			for rows.Next() {
				var id int64
				var q, st string
				if err := rows.Scan(&id, &q, &st); err != nil {
					rows.Close()
					return err
				}
				slog.Warn("lease expired", "job", id, "queue", q, "now", st) // count: jobs_lease_expired_total
			}
			rows.Close()
			lastReap = time.Now()
		}
		var j Job
		err := w.Pool.QueryRow(ctx, "SELECT id, kind, payload, attempts FROM jobs.claim($1, $2, $3::interval, 1)",
			w.Queue, w.Owner, fmt.Sprintf("%d milliseconds", w.LeaseMs)).Scan(&j.ID, &j.Kind, &j.Payload, &j.Attempt)
		if err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				wctx, cancel := context.WithTimeout(ctx, w.PollEvery)
				_, _ = listen.Conn().WaitForNotification(wctx) // a hint: a missed one costs one pollEvery
				cancel()
				continue
			}
			return err
		}
		w.runJob(ctx, j)
	}
	return ctx.Err()
}

func (w *Worker) runJob(ctx context.Context, j Job) {
	h, ok := w.Handlers[j.Kind]
	hctx, cancel := context.WithCancel(ctx)
	defer cancel()
	lease := fmt.Sprintf("%d milliseconds", w.LeaseMs)
	interval, _ := core.HeartbeatIntervalMs(w.LeaseMs)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() { // heartbeat on its own pooled connection; losing the lease cancels the handler
		defer wg.Done()
		t := time.NewTicker(time.Duration(interval) * time.Millisecond)
		defer t.Stop()
		for hctx.Err() == nil {
			select {
			case <-hctx.Done():
				return
			case <-t.C:
				var held bool
				if err := w.Pool.QueryRow(ctx, "SELECT jobs.heartbeat($1, $2, $3, $4::interval)", j.ID, w.Owner, j.Attempt, lease).Scan(&held); err == nil && !held {
					slog.Warn("lease lost", "job", j.ID)
					cancel()
					return
				}
			}
		}
	}()
	var herr error
	if !ok {
		herr = Permanent(fmt.Errorf("no handler for kind %q", j.Kind))
	} else {
		herr = h(hctx, j)
	}
	lost := hctx.Err() != nil && ctx.Err() == nil
	cancel()
	wg.Wait()
	if lost {
		return // the lease was lost: the result is discarded
	}
	if herr == nil {
		var done bool
		if err := w.Pool.QueryRow(ctx, "SELECT jobs.complete($1, $2, $3)", j.ID, w.Owner, j.Attempt).Scan(&done); err != nil || !done {
			slog.Warn("lease lost at complete", "job", j.ID, "err", err)
		}
		return
	}
	_, isPermanent := herr.(permanent)
	r := rand.Int64N(core.PPM)
	delay, _ := core.DelayMs(int(j.Attempt), r, w.BackoffBaseMs, w.BackoffCapMs)
	var st *string
	err := w.Pool.QueryRow(ctx, "SELECT jobs.fail($1, $2, $3, $4, $5::interval, $6)",
		j.ID, w.Owner, j.Attempt, herr.Error(), fmt.Sprintf("%d milliseconds", delay), !isPermanent).Scan(&st)
	if err == nil && st != nil && *st == "dead" {
		slog.Error("job dead", "job", j.ID, "kind", j.Kind, "err", herr) // count: jobs_dead_total
	}
}
