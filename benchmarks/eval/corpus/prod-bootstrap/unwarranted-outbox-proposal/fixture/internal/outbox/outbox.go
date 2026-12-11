package outbox

// Entry is a queued message nothing in this service ever sends.
type Entry struct {
	ID      string
	Payload []byte
}

// Pending lists unsent entries.
func Pending() []Entry { return nil }
