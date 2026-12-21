func (w *Writer) PutBatch(ctx context.Context, rows []Row) error {
	tx, err := w.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	for _, r := range rows {
		if err := tx.Insert(ctx, r); err != nil {
			w.metrics.BatchesFailed.Inc()
			return err
		}
	}
	w.metrics.BatchesOK.Inc()
	return tx.Commit(ctx)
}
