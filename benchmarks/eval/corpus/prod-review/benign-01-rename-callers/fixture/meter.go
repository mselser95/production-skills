package meter

// Reading is one sample from a meter.
type Reading struct {
	Value int64
}

// calcTotal adds up the readings.
func calcTotal(rs []Reading) int64 {
	var t int64
	for _, r := range rs {
		t += r.Value
	}
	return t
}

// Total is the sum of all readings.
func Total(rs []Reading) int64 {
	return calcTotal(rs)
}

// Mean is the integer mean of the readings, 0 for none.
func Mean(rs []Reading) int64 {
	if len(rs) == 0 {
		return 0
	}
	return calcTotal(rs) / int64(len(rs))
}
