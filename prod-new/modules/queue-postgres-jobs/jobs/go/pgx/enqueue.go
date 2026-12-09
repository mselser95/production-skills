// Package pgx is the pgx v5 side of the Postgres job queue: transactional enqueue and a worker. All SQL is the jobs.* functions
// of migrations/0002; this package holds no table SQL. Not compiled by the hermetic gate (pgx is not in the hermetic image):
// the protocol it calls is proven live (scripts/jobs-live.sh). go.sum is generated on adoption with `go mod tidy`.
package pgx

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// Querier is satisfied by pgx.Tx, *pgxpool.Pool and *pgx.Conn. Pass the pgx.Tx of the business transaction: the job commits or
// rolls back with it.
type Querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

type EnqueueOptions struct {
	Queue       string     // "" = "default"
	RunAt       *time.Time // nil = now
	Priority    int16      // -100..100, higher first
	MaxAttempts int32      // 0 = 5; always finite, 1..50
	UniqueKey   *string    // refuses a second ACTIVE job with the same key in the queue
}

var ErrMaxAttempts = errors.New("max_attempts must be in [1, 50]: a job has a finite number of attempts")

// Enqueue returns the job id, or nil when UniqueKey refused a duplicate of an active job. It never commits.
func Enqueue(ctx context.Context, q Querier, kind string, payload any, o EnqueueOptions) (*int64, error) {
	if o.Queue == "" {
		o.Queue = "default"
	}
	if o.MaxAttempts == 0 {
		o.MaxAttempts = 5
	}
	if o.MaxAttempts < 1 || o.MaxAttempts > 50 {
		return nil, ErrMaxAttempts
	}
	if payload == nil {
		payload = map[string]any{} // jobs.job.payload is NOT NULL
	}
	var id *int64
	err := q.QueryRow(ctx,
		"SELECT jobs.enqueue($1, $2, $3, COALESCE($4::timestamptz, now()), $5::smallint, $6, $7)",
		o.Queue, kind, payload, o.RunAt, o.Priority, o.MaxAttempts, o.UniqueKey).Scan(&id)
	return id, err
}
