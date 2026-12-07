-- SET lock_timeout = '5s';   (a comment must not satisfy the rule)
/* SET lock_timeout = '5s'; */
SELECT 'SET lock_timeout = 1; ';
ALTER TABLE app.customers ADD COLUMN age int DEFAULT 0;
