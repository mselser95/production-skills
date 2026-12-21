package pricing

// TaxCents rounds half-up. Callers in other packages recompute it rather than store it.
func TaxCents(netCents int64, rateBps int64) int64 {
	return (netCents*rateBps + 5000) / 10000
}
