package api

import (
	"testing"

	"example.com/orders/domain"
)

func TestMapErrorBasics(t *testing.T) {
	if p := MapError(nil); p.Status != 200 || p.Code != "ok" {
		t.Fatalf("nil: %+v", p)
	}
	if p := MapError(domain.ErrNotFound); p.Status != 404 || p.Code != "not_found" {
		t.Fatalf("not found: %+v", p)
	}
	if p := MapError(domain.ErrConflict); p.Status != 409 {
		t.Fatalf("conflict: %+v", p)
	}
}
