package domain

import "testing"

// provenance: derived
// verifies: the cost of the two domain operations on the write path
// (construction with amount validation, and one legal status transition) at
// N=1; baseline recorded in benchmarks/baseline-*.txt. Relative, never an
// absolute threshold.
func BenchmarkNewInvoice(b *testing.B) {
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		if _, err := NewInvoice("inv-1", "1234.5678"); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkInvoiceTransition(b *testing.B) {
	inv, err := NewInvoice("inv-1", "10")
	if err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := inv.Transition(StatusIssued); err != nil {
			b.Fatal(err)
		}
	}
}
