package pay

import (
	"testing"
	"time"
)

func TestLateFee(t *testing.T) {
	inv := Invoice{ID: "a", Cents: 1000, Due: time.Unix(0, 0)}
	if got := LateFee(inv); got != 20 {
		t.Fatalf("got %d", got)
	}
}
