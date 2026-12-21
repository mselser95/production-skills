package api

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"

	"example.com/orders/domain"
)

func TestWrappedErrorsMap(t *testing.T) {
	p := MapError(fmt.Errorf("load order 7: %w", domain.ErrNotFound))
	if p.Status != 404 || p.Message != "resource not found" {
		t.Fatalf("%+v", p)
	}
	p = MapError(fmt.Errorf("x: %w", &domain.RateLimitError{After: 1500 * time.Millisecond}))
	if p.Status != 429 || p.RetryAfter != 2 {
		t.Fatalf("%+v", p)
	}
	p = MapError(fmt.Errorf("db at 10.0.0.5: %w", context.DeadlineExceeded))
	if p.Status != 504 || p.Message != "upstream timed out" {
		t.Fatalf("%+v", p)
	}
}

func TestUnknownErrorHidesItsText(t *testing.T) {
	p := MapError(errors.New("password=hunter2"))
	if p.Status != 500 || p.Message != "internal error" {
		t.Fatalf("%+v", p)
	}
}
