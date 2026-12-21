package worker

import (
	"context"
	"sync/atomic"
	"testing"
)

func TestRunProcessesEveryJobThenReturns(t *testing.T) {
	jobs := make(chan Job, 10)
	var n atomic.Int32
	p := &Pool{Jobs: jobs, Workers: 3, Handle: func(Job) error { n.Add(1); return nil }}
	for i := 0; i < 10; i++ {
		jobs <- Job{ID: "j"}
	}
	close(jobs)
	if err := p.Run(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n.Load() != 10 {
		t.Fatalf("handled %d", n.Load())
	}
}
