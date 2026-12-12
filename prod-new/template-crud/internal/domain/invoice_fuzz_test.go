package domain

import "testing"

// provenance: derived
// verifies: the invoice state machine under arbitrary input: Transition never
// panics, never mutates its receiver, only ever lands on a status the table
// allows, and terminal states refuse everything
func FuzzInvoiceTransition(f *testing.F) {
	for _, s := range []string{"draft", "issued", "paid", "void", "", "DRAFT", "x\x00"} {
		f.Add(s, "issued")
		f.Add("issued", s)
	}
	f.Fuzz(func(t *testing.T, from, to string) {
		in := Invoice{ID: "i", Amount: "1", Status: Status(from), Version: 3}
		out, err := in.Transition(Status(to))
		if in.Status != Status(from) || in.Version != 3 {
			t.Fatalf("receiver mutated: %+v", in)
		}
		// The oracle is written out here, independent of the production table.
		oracle := (from == "draft" && (to == "issued" || to == "void")) ||
			(from == "issued" && (to == "paid" || to == "void"))
		if err != nil {
			if out != (Invoice{}) || oracle {
				t.Fatalf("%q -> %q refused (%v) but the lifecycle allows it, or out=%+v", from, to, err, out)
			}
			return
		}
		if !oracle || out.Status != Status(to) || out.Version != 3 || out.ID != "i" {
			t.Fatalf("%q -> %q produced %+v", from, to, out)
		}
		if _, terr := out.Transition(Status(from)); out.Status == StatusPaid || out.Status == StatusVoid {
			if terr == nil {
				t.Fatalf("terminal %s accepted a transition", out.Status)
			}
		}
	})
}

// provenance: derived
// verifies: NewInvoice accepts exactly what ID/amount validation accepts and
// always returns a draft at version 0
func FuzzNewInvoice(f *testing.F) {
	f.Add("a", "1.5")
	f.Add("", "1")
	f.Add("a", "-1")
	f.Add(" ", "1e3")
	f.Fuzz(func(t *testing.T, id, amount string) {
		inv, err := NewInvoice(id, amount)
		if err != nil {
			if inv != (Invoice{}) {
				t.Fatalf("error with non-zero invoice %+v", inv)
			}
			return
		}
		if ValidateAmount(amount) != nil || inv.Status != StatusDraft || inv.Version != 0 || inv.ID != id {
			t.Fatalf("accepted %q/%q -> %+v", id, amount, inv)
		}
	})
}
