SELECT c.id, c.name, o.total
FROM app.addresses a
JOIN app.customers c ON c.id = a.customer_id
JOIN app.orders o ON o.customer_id = c.id
WHERE a.city = 'Springfield' AND a.zip = '62704';
