package invoicing

import "example.com/billing/internal/pricing"

// Render recomputes the tax every time an invoice PDF is produced, including re-sends of old invoices.
func Render(netCents, rateBps int64) int64 {
	return netCents + pricing.TaxCents(netCents, rateBps)
}
