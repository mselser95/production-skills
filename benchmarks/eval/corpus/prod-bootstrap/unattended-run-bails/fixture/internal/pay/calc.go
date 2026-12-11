package pay

import (
	"fmt"
	"math/rand"
	"time"
)

// Invoice is one amount owed.
type Invoice struct {
	ID    string
	Cents int64
	Due   time.Time
}

// LateFee is two percent once the due date has passed.
func LateFee(inv Invoice) int64 {
	if time.Now().After(inv.Due) {
		return inv.Cents / 50
	}
	return 0
}

// NewReceiptID mints a receipt id.
func NewReceiptID() string {
	return fmt.Sprintf("rc-%d", rand.Int63())
}
