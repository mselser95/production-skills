package settlement

import "example.com/billing/internal/pricing"

// Nightly remittance: sums TaxCents over the day's lines and files the total with the authority.
func remit(lines []Line) int64 {
	var total int64
	for _, l := range lines {
		total += pricing.TaxCents(l.NetCents, l.RateBps)
	}
	return total
}

type Line struct{ NetCents, RateBps int64 }
