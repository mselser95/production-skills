package clamp

import "testing"

func TestIntInside(t *testing.T) {
	if got := Int(5, 0, 10); got != 5 {
		t.Fatalf("Int = %d, want 5", got)
	}
}
