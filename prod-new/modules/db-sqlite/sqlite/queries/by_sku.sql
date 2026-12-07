-- hot path: point lookup by natural key
SELECT id, sku, qty, price_minor, currency, created_at FROM items WHERE sku = :sku;
