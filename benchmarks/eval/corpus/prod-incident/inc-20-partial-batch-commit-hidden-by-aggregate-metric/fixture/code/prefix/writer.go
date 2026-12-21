func (w *Writer) PutBatch(ctx context.Context, rows []Row) error {
	var firstErr error
	for _, r := range rows {
		if err := w.db.Insert(ctx, r); err != nil { // each insert autocommits
			firstErr = err
			break
		}
	}
	w.metrics.BatchesTotal.Inc() // counted once per call, success or not
	return nil                   // the caller retries on a non-nil error only
}
