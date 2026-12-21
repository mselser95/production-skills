-- Orders can be cancelled by the customer.
ALTER TABLE orders ADD COLUMN cancelled_at timestamptz;
