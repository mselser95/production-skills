-- total is NUMBER(12,2): exact decimal, never BINARY_FLOAT/BINARY_DOUBLE for money. status is a closed set by CHECK.
CREATE TABLE IF NOT EXISTS orders (
  id           NUMBER(19)     GENERATED ALWAYS AS IDENTITY NOT NULL,
  customer_id  NUMBER(19)     NOT NULL,
  status       VARCHAR2(16 CHAR) DEFAULT 'open' NOT NULL,
  total        NUMBER(12,2)   NOT NULL,
  created_at   TIMESTAMP(6) WITH TIME ZONE DEFAULT SYSTIMESTAMP NOT NULL,
  CONSTRAINT orders_pk PRIMARY KEY (id),
  CONSTRAINT orders_customer_fk FOREIGN KEY (customer_id) REFERENCES customers (id),
  CONSTRAINT orders_status_chk CHECK (status IN ('open','paid','shipped','cancelled')),
  CONSTRAINT orders_total_chk CHECK (total >= 0)
);
