package lookup

import (
	"context"
	"errors"
	"testing"
	"time"
)

type slow struct{ d time.Duration }

func (s slow) Fetch(_ context.Context, id string) (string, error) {
	time.Sleep(s.d)
	return "late:" + id, nil
}

func TestGetWithinTimesOutOnABackendThatIgnoresItsContext(t *testing.T) {
	c := &Client{B: slow{300 * time.Millisecond}}
	start := time.Now()
	_, err := c.GetWithin(context.Background(), 20*time.Millisecond, "k")
	if !errors.Is(err, ErrTimeout) || !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("err = %v", err)
	}
	if time.Since(start) > 200*time.Millisecond {
		t.Fatalf("held the caller for %v", time.Since(start))
	}
}

func TestGetWithinCancelAndBadTimeout(t *testing.T) {
	c := &Client{B: slow{200 * time.Millisecond}}
	ctx, cancel := context.WithCancel(context.Background())
	go func() { time.Sleep(10 * time.Millisecond); cancel() }()
	_, err := c.GetWithin(ctx, time.Second, "k")
	if !errors.Is(err, context.Canceled) || errors.Is(err, ErrTimeout) {
		t.Fatalf("err = %v", err)
	}
	if _, err := c.GetWithin(context.Background(), 0, "k"); !errors.Is(err, ErrBadTimeout) {
		t.Fatalf("err = %v", err)
	}
}

func TestGetWithinReturnsValue(t *testing.T) {
	c := &Client{B: echo{}}
	if v, err := c.GetWithin(context.Background(), time.Second, "k"); err != nil || v != "v:k" {
		t.Fatalf("%q %v", v, err)
	}
}
