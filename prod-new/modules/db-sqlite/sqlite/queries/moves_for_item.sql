-- hot path: the ledger of one item, newest first
SELECT id, delta, reason, moved_at FROM stock_moves WHERE item_id = :item_id ORDER BY moved_at DESC LIMIT 100;
