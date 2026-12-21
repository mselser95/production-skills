package worker

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

func TestCancelDrainsRunningHandlers(t *testing.T) {
	jobs := make(chan Job, 8)
	gate := make(chan struct{})
	var started, finished atomic.Int32
	p := &Pool{Jobs: jobs, Workers: 2, DrainTimeout: 2 * time.Second, Handle: func(Job) error {
		started.Add(1)
		<-gate
		finished.Add(1)
		return nil
	}}
	for i := 0; i < 4; i++ {
		jobs <- Job{ID: "j"}
	}
	ctx, cancel := context.WithCancel(context.Background())
	res := make(chan error, 1)
	go func() { res <- p.Run(ctx) }()
	for started.Load() < 2 {
		time.Sleep(time.Millisecond)
	}
	cancel()
	time.Sleep(30 * time.Millisecond)
	close(gate)
	if err := <-res; err != nil {
		t.Fatal(err)
	}
	if started.Load() != 2 || finished.Load() != 2 || len(jobs) != 2 {
		t.Fatalf("started %d finished %d queued %d", started.Load(), finished.Load(), len(jobs))
	}
}

func TestDrainTimeout(t *testing.T) {
	jobs := make(chan Job, 1)
	block := make(chan struct{})
	defer close(block)
	var started atomic.Int32
	p := &Pool{Jobs: jobs, Workers: 1, DrainTimeout: 50 * time.Millisecond, Handle: func(Job) error { started.Add(1); <-block; return nil }}
	jobs <- Job{}
	ctx, cancel := context.WithCancel(context.Background())
	res := make(chan error, 1)
	go func() { res <- p.Run(ctx) }()
	for started.Load() < 1 {
		time.Sleep(time.Millisecond)
	}
	cancel()
	if err := <-res; !errors.Is(err, ErrDrainTimeout) {
		t.Fatalf("got %v", err)
	}
}

func TestBadConfig(t *testing.T) {
	p := &Pool{Jobs: make(chan Job), Workers: 0, Handle: func(Job) error { return nil }}
	if err := p.Run(context.Background()); !errors.Is(err, ErrBadConfig) {
		t.Fatalf("got %v", err)
	}
}
