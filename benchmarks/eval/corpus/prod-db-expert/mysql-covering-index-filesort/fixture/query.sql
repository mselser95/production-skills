SELECT id, created_at, amount_cents
FROM payments
WHERE account_id = 90412 AND status = 'settled'
ORDER BY created_at DESC
LIMIT 50;
