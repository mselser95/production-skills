SET SESSION lock_wait_timeout = 5;
SELECT COUNT(*) AS orphans FROM orders o LEFT JOIN users u ON u.id = o.uid WHERE u.id IS NULL;
SET foreign_key_checks = 0;
SET foreign_key_checks = 1;
