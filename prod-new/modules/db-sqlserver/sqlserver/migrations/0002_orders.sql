SET XACT_ABORT ON;
-- Clustered key decision: orders are read by customer, newest first, but written in id order; the clustered key stays the identity (no page splits),
-- the read path gets its own nonclustered index in 0004.
CREATE TABLE app.orders (
  order_id bigint IDENTITY(1,1) NOT NULL,
  customer_id bigint NOT NULL,
  status varchar(16) NOT NULL CONSTRAINT df_orders_status DEFAULT 'open',
  total_amount decimal(18,2) NOT NULL,
  created_at datetime2(3) NOT NULL CONSTRAINT df_orders_created DEFAULT SYSUTCDATETIME(),
  CONSTRAINT pk_orders PRIMARY KEY CLUSTERED (order_id),
  CONSTRAINT fk_orders_customer FOREIGN KEY (customer_id) REFERENCES app.customers (customer_id),
  CONSTRAINT ck_orders_status CHECK (status IN ('open', 'paid', 'cancelled'))
);
