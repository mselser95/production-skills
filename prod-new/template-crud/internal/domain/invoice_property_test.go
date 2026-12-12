package domain

import (
	"math/rand"
	"testing"
)

// provenance: derived
// verifies: invoice_transitions_legal (property form of the ratified
// invariant -- verification/ratified/invariants_test.go carries the
// exhaustive, non-vacuity-evidenced instance; this is the generator-driven
// sweep over long random walks, checked against an independent model)
//
// For ANY random sequence of requested statuses applied to an invoice via
// Transition: a request the model says is legal succeeds and yields exactly
// the requested status with every other field unchanged; one the model says
// is illegal is refused with ErrIllegalTransition and the value the caller
// holds is unchanged. The model is written out here, not read from
// domain's own table.
//
// Generator adequacy is asserted at the end, not hoped for: a walk that
// never leaves draft, or never reaches a terminal status, or only ever
// asks for legal moves, would pass this vacuously.
func TestPropertyInvoiceTransitions_RandomWalksMatchModel(t *testing.T) {
	const runs = 200
	const stepsPerRun = 30
	all := []Status{StatusDraft, StatusIssued, StatusPaid, StatusVoid}
	model := func(from, to Status) bool {
		switch from {
		case StatusDraft:
			return to == StatusIssued || to == StatusVoid
		case StatusIssued:
			return to == StatusPaid || to == StatusVoid
		}
		return false
	}

	var accepted, refused int
	reached := map[Status]bool{}
	for run := 0; run < runs; run++ {
		rng := rand.New(rand.NewSource(int64(run) * 104729))
		inv, err := NewInvoice("p", "5")
		if err != nil {
			t.Fatalf("NewInvoice: %v", err)
		}
		for step := 0; step < stepsPerRun; step++ {
			next := all[rng.Intn(len(all))]
			before := inv
			got, err := inv.Transition(next)
			if model(before.Status, next) {
				if err != nil {
					t.Fatalf("run %d: %s -> %s is legal, got %v", run, before.Status, next, err)
				}
				want := before
				want.Status = next
				if got != want {
					t.Fatalf("run %d: %s -> %s changed more than the status: %+v", run, before.Status, next, got)
				}
				inv = got
				accepted++
				reached[next] = true
			} else {
				if err == nil {
					t.Fatalf("run %d: %s -> %s is illegal but accepted", run, before.Status, next)
				}
				if inv != before {
					t.Fatalf("run %d: refused move mutated the held invoice", run)
				}
				refused++
			}
		}
	}

	// Generator adequacy: the walk must exercise accepted AND refused moves
	// and reach every non-initial status, or the properties above are vacuous.
	if accepted < runs {
		t.Fatalf("generator adequacy: only %d accepted moves over %d runs", accepted, runs)
	}
	if refused < runs {
		t.Fatalf("generator adequacy: only %d refused moves over %d runs", refused, runs)
	}
	for _, s := range []Status{StatusIssued, StatusPaid, StatusVoid} {
		if !reached[s] {
			t.Fatalf("generator adequacy: status %q never reached", s)
		}
	}
}
