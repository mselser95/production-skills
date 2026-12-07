-- hot path: the lines of one order
SELECT line_no, sku, qty, unit_price FROM order_items WHERE order_id = :order_id ORDER BY line_no;
