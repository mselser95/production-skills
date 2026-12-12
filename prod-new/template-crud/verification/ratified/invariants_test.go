// NON-VACUITY EVIDENCE (each mutation applied to production code, test
// observed RED, mutation reverted; re-executed on every probe run by the
// non_vacuity_check blocks in .prod/ratify-queue/):
//
//	invoice_transitions_legal      <- internal/domain/invoice.go, the
//	                                   transitions table: StatusIssued's
//	                                   allowed set widened from
//	                                   {StatusPaid, StatusVoid} to
//	                                   {StatusPaid, StatusVoid, StatusDraft}
//	                                   => RED: issued -> draft accepted
//	duplicate_create_single_invoice <- internal/adapter/out/invoicerepo/
//	                                   memory.go, Create's duplicate guard
//	                                   `if _, ok := m.rows[inv.ID]; ok {`
//	                                   changed to `if false {`
//	                                   => RED: second create overwrote the first
//	stale_update_never_overwrites  <- same file, Update's version check
//	                                   `if cur.Version != inv.Version {`
//	                                   changed to `if false && cur.Version != inv.Version {`
//	                                   => RED: stale write replaced the row
//
// A ratified invariant that has never been observed red is a decoration.
// Rerun these mutations when either cited line moves.
//
// Package ratified holds this service's human-ratified invariants as
// executable tests. This directory is part of the trusted set: changes land
// only through the human ratification flow (see .prod/ratify-queue/ for the
// provenance packages behind each invariant). These tests carry the T0
// rule: a nondeterministic failure here is an INCIDENT, never a quarantine
// (tier-policy.yaml: invariant_flake_rule).
package ratified

import (
	"context"
	"errors"
	"testing"

	"github.com/<OWNER>/<SERVICE>/internal/adapter/out/invoicerepo"
	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

func newService(t *testing.T) (*app.Service, *invoicerepo.Memory) {
	t.Helper()
	repo := invoicerepo.NewMemory()
	svc, err := app.NewService(repo)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	return svc, repo
}

// provenance: ratified
// verifies: invoice_transitions_legal
//
// An invoice's status only ever moves along the legal edges
// draft -> {issued, void} and issued -> {paid, void}; paid and void are
// terminal. Checked over EVERY ordered pair of statuses, driven through the
// real write path (Service -> repository port), with the legal set written
// out independently here rather than read from domain's own table. A refused
// move leaves the stored row exactly as it was.
func TestInvariant_InvoiceStatusMovesOnlyAlongLegalTransitions(t *testing.T) {
	ctx := context.Background()
	all := []domain.Status{domain.StatusDraft, domain.StatusIssued, domain.StatusPaid, domain.StatusVoid}
	legal := map[[2]domain.Status]bool{
		{domain.StatusDraft, domain.StatusIssued}: true,
		{domain.StatusDraft, domain.StatusVoid}:   true,
		{domain.StatusIssued, domain.StatusPaid}:  true,
		{domain.StatusIssued, domain.StatusVoid}:  true,
	}
	// the shortest legal path from draft to each status
	path := map[domain.Status][]domain.Status{
		domain.StatusDraft:  nil,
		domain.StatusIssued: {domain.StatusIssued},
		domain.StatusPaid:   {domain.StatusIssued, domain.StatusPaid},
		domain.StatusVoid:   {domain.StatusVoid},
	}
	for _, from := range all {
		for _, to := range all {
			svc, _ := newService(t)
			id := string(from) + "-to-" + string(to)
			if _, err := svc.CreateInvoice(ctx, id, "10"); err != nil {
				t.Fatalf("create: %v", err)
			}
			for _, step := range path[from] {
				if _, err := svc.MoveInvoice(ctx, id, step); err != nil {
					t.Fatalf("setup %s via %s: %v", from, step, err)
				}
			}
			before, err := svc.GetInvoice(ctx, id)
			if err != nil || before.Status != from {
				t.Fatalf("setup: at %q (err %v), want %q", before.Status, err, from)
			}
			moved, err := svc.MoveInvoice(ctx, id, to)
			after, gerr := svc.GetInvoice(ctx, id)
			if gerr != nil {
				t.Fatalf("get after move: %v", gerr)
			}
			if legal[[2]domain.Status{from, to}] {
				if err != nil || moved.Status != to || after.Status != to {
					t.Fatalf("%s -> %s is legal but got status %q, err %v", from, to, after.Status, err)
				}
				continue
			}
			if !errors.Is(err, domain.ErrIllegalTransition) {
				t.Fatalf("%s -> %s is illegal but was not refused as ErrIllegalTransition: %v", from, to, err)
			}
			if after != before {
				t.Fatalf("%s -> %s refused but the row changed: %+v -> %+v", from, to, before, after)
			}
		}
	}
}

// provenance: ratified
// verifies: duplicate_create_single_invoice
//
// Creating an invoice whose id already exists never yields a second invoice
// and never touches the first: the repeat is refused as ErrAlreadyExists and
// the stored row keeps its amount, status and version, including after the
// first invoice has moved on.
func TestInvariant_DuplicateCreateYieldsOneInvoice(t *testing.T) {
	ctx := context.Background()
	svc, _ := newService(t)
	if _, err := svc.CreateInvoice(ctx, "inv-1", "10"); err != nil {
		t.Fatalf("first create: %v", err)
	}
	if _, err := svc.MoveInvoice(ctx, "inv-1", domain.StatusIssued); err != nil {
		t.Fatalf("move: %v", err)
	}
	want, err := svc.GetInvoice(ctx, "inv-1")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	for _, amount := range []string{"10", "99"} {
		if _, err := svc.CreateInvoice(ctx, "inv-1", amount); !errors.Is(err, domain.ErrAlreadyExists) {
			t.Fatalf("duplicate create (amount %s) = %v, want ErrAlreadyExists", amount, err)
		}
		got, err := svc.GetInvoice(ctx, "inv-1")
		if err != nil || got != want {
			t.Fatalf("duplicate create changed the stored invoice: %+v (err %v), want %+v", got, err, want)
		}
	}
}

// provenance: ratified
// verifies: stale_update_never_overwrites
//
// An update carrying a version older than the stored row's is refused as
// ErrConflict and leaves the row untouched: two writers that read the same
// version cannot both win, so neither silently overwrites the other.
func TestInvariant_StaleUpdateNeverOverwrites(t *testing.T) {
	ctx := context.Background()
	_, repo := newService(t)
	inv, err := domain.NewInvoice("inv-1", "10")
	if err != nil {
		t.Fatalf("NewInvoice: %v", err)
	}
	if err := repo.Create(ctx, inv); err != nil {
		t.Fatalf("create: %v", err)
	}
	read, err := repo.Get(ctx, "inv-1")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	toIssued, _ := read.Transition(domain.StatusIssued)
	toVoid, _ := read.Transition(domain.StatusVoid)
	winner, err := repo.Update(ctx, toIssued)
	if err != nil {
		t.Fatalf("first update: %v", err)
	}
	if _, err := repo.Update(ctx, toVoid); !errors.Is(err, domain.ErrConflict) {
		t.Fatalf("stale update = %v, want ErrConflict", err)
	}
	got, err := repo.Get(ctx, "inv-1")
	if err != nil || got != winner {
		t.Fatalf("stale update overwrote the row: %+v (err %v), want %+v", got, err, winner)
	}
}
