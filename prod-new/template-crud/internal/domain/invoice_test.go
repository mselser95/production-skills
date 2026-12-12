package domain

import (
	"errors"
	"testing"
)

// provenance: derived
// verifies: state-machine (tier-policy: CRUD example's domain rules)
func TestInvoiceTransitions(t *testing.T) {
	t.Parallel()
	cases := []struct {
		from, to Status
		ok       bool
	}{
		{StatusDraft, StatusIssued, true}, {StatusDraft, StatusVoid, true},
		{StatusIssued, StatusPaid, true}, {StatusIssued, StatusVoid, true},
		{StatusDraft, StatusPaid, false}, {StatusPaid, StatusVoid, false},
		{StatusVoid, StatusIssued, false}, {StatusIssued, StatusDraft, false},
	}
	for _, c := range cases {
		inv := Invoice{ID: "i", Amount: "1", Status: c.from}
		got, err := inv.Transition(c.to)
		if c.ok && (err != nil || got.Status != c.to) {
			t.Errorf("%s->%s: got %v, %v", c.from, c.to, got.Status, err)
		}
		if !c.ok && !errors.Is(err, ErrIllegalTransition) {
			t.Errorf("%s->%s: want ErrIllegalTransition, got %v", c.from, c.to, err)
		}
		if inv.Status != c.from {
			t.Errorf("receiver mutated: %s", inv.Status)
		}
	}
}

// provenance: derived
// verifies: input-validation (tier-policy: CRUD example's domain rules)
func TestNewInvoiceValidates(t *testing.T) {
	t.Parallel()
	if _, err := NewInvoice(" ", "1"); !errors.Is(err, ErrEmptyID) {
		t.Errorf("empty id: %v", err)
	}
	if _, err := NewInvoice("a", "-1"); err == nil {
		t.Error("negative amount accepted")
	}
	inv, err := NewInvoice("a", "12.5")
	if err != nil || inv.Status != StatusDraft || inv.Version != 0 {
		t.Errorf("got %+v, %v", inv, err)
	}
}
