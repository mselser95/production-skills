package queue

import (
	"testing"
	"time"
)

func TestRunFillsResults(t *testing.T) {
	p := &Pool{}
	go p.Run([]int{1, 2, 3}, func(j int) string { return "ok" })
	time.Sleep(10 * time.Millisecond)
	if len(p.Results) != 3 {
		t.Fatalf("got %d results", len(p.Results))
	}
}
