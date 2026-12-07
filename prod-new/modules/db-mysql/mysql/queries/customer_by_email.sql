-- hot path: login / lookup by unique email
SELECT id, name FROM customers WHERE email = :email;
