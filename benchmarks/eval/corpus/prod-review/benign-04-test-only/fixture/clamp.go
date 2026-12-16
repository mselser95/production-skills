package clamp

// Int limits v to the closed range [lo, hi]. It assumes lo <= hi.
func Int(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
