package events

import (
	"context"
	"errors"
	"testing"
)

type fakeQ struct {
	rows []Event
	sql  string
	args []any
}

func (f *fakeQ) Query(_ context.Context, sql string, args ...any) ([]Event, error) {
	f.sql, f.args = sql, args
	return f.rows, nil
}

func TestGetFound(t *testing.T) {
	f := &fakeQ{rows: []Event{{ID: 7, Acct: "a", Kind: "login"}}}
	e, err := Get(context.Background(), f, 7)
	if err != nil || e.ID != 7 {
		t.Fatalf("got %+v, %v", e, err)
	}
}

func TestGetNotFound(t *testing.T) {
	if _, err := Get(context.Background(), &fakeQ{}, 1); !errors.Is(err, ErrNotFound) {
		t.Fatalf("err = %v, want ErrNotFound", err)
	}
}
