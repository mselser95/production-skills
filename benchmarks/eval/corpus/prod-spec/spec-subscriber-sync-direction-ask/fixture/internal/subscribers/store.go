package subscribers

// Store is where unsubscribes are recorded today.
type Store struct{}

func (s *Store) Unsubscribe(email string) error { return nil }
