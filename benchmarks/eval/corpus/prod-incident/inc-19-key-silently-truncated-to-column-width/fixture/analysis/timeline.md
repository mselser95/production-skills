# Timeline

2026-12-15 00:00 invoice references move to a 17 character format; the column is 16 wide.
2026-12-15 00:00-09:10 two invoices whose references differ only in the last character are stored under one key; the second overwrites the first and returns success.
2026-12-15 09:10 finance reports an invoice marked void that was paid; writes are paused.
Status: FINAL
