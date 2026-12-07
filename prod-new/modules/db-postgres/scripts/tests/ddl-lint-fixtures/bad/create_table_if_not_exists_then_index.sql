SET lock_timeout = '5s';
CREATE TABLE IF NOT EXISTS app.orders (id bigint PRIMARY KEY);
CREATE INDEX orders_id ON app.orders (id);
