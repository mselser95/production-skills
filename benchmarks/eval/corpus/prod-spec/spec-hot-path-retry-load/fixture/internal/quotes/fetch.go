package quotes

// Fetch reads the latest quote from the upstream feed on every request; one attempt, 200ms timeout.
func (f *Feed) Fetch(ctx context.Context, sym string) (Quote, error) { return f.get(ctx, sym) }
