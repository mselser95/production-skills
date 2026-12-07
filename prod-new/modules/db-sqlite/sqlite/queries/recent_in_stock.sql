-- hot path: newest sellable items (partial index items_instock_created, predicate repeated verbatim)
SELECT id, sku, qty, created_at FROM items WHERE qty > 0 ORDER BY created_at DESC LIMIT 50;
