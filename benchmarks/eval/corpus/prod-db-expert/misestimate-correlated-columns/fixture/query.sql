SELECT c.id, c.name, o.total
FROM fx.addresses a
JOIN fx.customers c ON c.id = a.customer_id
JOIN fx.orders o ON o.customer_id = c.id
WHERE a.city = 'city7' AND a.zip = 'z75';
