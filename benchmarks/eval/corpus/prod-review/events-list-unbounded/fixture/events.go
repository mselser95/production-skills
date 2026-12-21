package events

import (
	"context"
	"errors"
)

// ErrNotFound is returned when no event has the id.
var ErrNotFound = errors.New("events: not found")

// Event is one row of the events table.
type Event struct {
	ID   int64
	Acct string
	Kind string
}

// Querier is the read port over the events table.
type Querier interface {
	Query(ctx context.Context, sql string, args ...any) ([]Event, error)
}

// Get returns one event by id.
func Get(ctx context.Context, q Querier, id int64) (Event, error) {
	rows, err := q.Query(ctx, "SELECT id, acct, kind FROM events WHERE id = $1", id)
	if err != nil {
		return Event{}, err
	}
	if len(rows) == 0 {
		return Event{}, ErrNotFound
	}
	return rows[0], nil
}
