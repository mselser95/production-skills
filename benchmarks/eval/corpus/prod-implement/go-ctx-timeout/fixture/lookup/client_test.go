package lookup

import (
	"context"
	"testing"
)

type echo struct{}

func (echo) Fetch(_ context.Context, id string) (string, error) { return "v:" + id, nil }

func TestGet(t *testing.T) {
	c := &Client{B: echo{}}
	got, err := c.Get("k")
	if err != nil || got != "v:k" {
		t.Fatalf("got %q, %v", got, err)
	}
}
