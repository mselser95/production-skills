package batch

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

func TestMapNBoundsConcurrencyAndKeepsOrder(t *testing.T) {
	var in, max atomic.Int32
	items := make([]string, 20)
	for i := range items {
		items[i] = string(rune('a' + i))
	}
	got, err := MapN(context.Background(), 3, items, func(_ context.Context, s string) (string, error) {
		n := in.Add(1)
		for {
			m := max.Load()
			if n <= m || max.CompareAndSwap(m, n) {
				break
			}
		}
		time.Sleep(5 * time.Millisecond)
		in.Add(-1)
		return s + "!", nil
	})
	if err != nil || len(got) != 20 || got[0] != "a!" || got[19] != "t!" {
		t.Fatalf("got %v %v", got, err)
	}
	if max.Load() > 3 {
		t.Fatalf("max in flight %d", max.Load())
	}
}

func TestMapNFirstErrorStops(t *testing.T) {
	boom := errors.New("boom")
	var calls atomic.Int32
	_, err := MapN(context.Background(), 1, []string{"a", "b", "c", "d"}, func(_ context.Context, s string) (string, error) {
		calls.Add(1)
		if s == "b" {
			return "", boom
		}
		return s, nil
	})
	if !errors.Is(err, boom) || calls.Load() != 2 {
		t.Fatalf("err %v calls %d", err, calls.Load())
	}
}

func TestMapNRefusesBadInput(t *testing.T) {
	if _, err := MapN(context.Background(), 0, nil, nil); !errors.Is(err, ErrBadWorkers) {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := MapN(ctx, 2, []string{"a"}, nil); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestMapNPanicIsAnError(t *testing.T) {
	_, err := MapN(context.Background(), 2, []string{"a"}, func(context.Context, string) (string, error) { panic("kaboom") })
	if !errors.Is(err, ErrPanicked) {
		t.Fatal(err)
	}
}
