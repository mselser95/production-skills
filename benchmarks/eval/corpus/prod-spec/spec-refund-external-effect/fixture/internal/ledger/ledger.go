package ledger

// Post writes a balanced entry set in one transaction.
func (s *Store) Post(ctx context.Context, entries []Entry) error { return s.tx(ctx, entries) }
