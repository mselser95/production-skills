CREATE TABLE orders (id uuid PRIMARY KEY, total_cents bigint NOT NULL, status text NOT NULL, created_at timestamptz NOT NULL);
CREATE TABLE order_lines (order_id uuid NOT NULL REFERENCES orders(id), sku text NOT NULL, qty int NOT NULL, unit_cents bigint NOT NULL);
