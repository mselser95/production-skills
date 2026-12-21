package fees

// Charge returns the fee in cents for one payment under the flat schedule.
func Charge(amountCents int64) int64 { return amountCents * 29 / 1000 }
