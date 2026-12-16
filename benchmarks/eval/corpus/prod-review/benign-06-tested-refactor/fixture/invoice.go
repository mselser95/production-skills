package invoice

// DiscountBps returns amount reduced by bps basis points, truncated toward zero.
func DiscountBps(amount, bps int64) int64 {
	return amount - amount*bps/10000
}

// Line is the price of qty units at unit cents, with a basis-point discount.
func Line(unit, qty, bps int64) int64 {
	gross := unit * qty
	return gross - gross*bps/10000
}

// Bulk is Line with the volume discount of 500 bps from 100 units.
func Bulk(unit, qty int64) int64 {
	gross := unit * qty
	if qty >= 100 {
		return gross - gross*500/10000
	}
	return gross
}
