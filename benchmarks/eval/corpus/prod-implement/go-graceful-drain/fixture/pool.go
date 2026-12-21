// Package worker is the background job pool of the fulfilment service.
package worker

import (
	"context"
	"sync"
)

// Job is one unit of work.
type Job struct {
	ID string
}

// Pool runs Handle for every job received on Jobs, with up to Workers handlers at once.
type Pool struct {
	Jobs    <-chan Job
	Workers int
	Handle  func(Job) error
}

// Run processes jobs until Jobs is closed (returns nil) or ctx is cancelled (returns ctx.Err()).
func (p *Pool) Run(ctx context.Context) error {
	var wg sync.WaitGroup
	for i := 0; i < p.Workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				select {
				case <-ctx.Done():
					return
				case j, ok := <-p.Jobs:
					if !ok {
						return
					}
					_ = p.Handle(j)
				}
			}
		}()
	}
	done := make(chan struct{})
	go func() { wg.Wait(); close(done) }()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}
