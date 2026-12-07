SET XACT_ABORT ON;
-- Clustered key decision: a line belongs to one order; the composite (order_id, line_no) clusters the lines of an order together.
CREATE TABLE app.order_lines (
  order_id bigint NOT NULL,
  line_no int NOT NULL,
  sku varchar(40) NOT NULL,
  quantity int NOT NULL,
  unit_price decimal(18,2) NOT NULL,
  CONSTRAINT pk_order_lines PRIMARY KEY CLUSTERED (order_id, line_no),
  CONSTRAINT fk_order_lines_order FOREIGN KEY (order_id) REFERENCES app.orders (order_id),
  CONSTRAINT ck_order_lines_qty CHECK (quantity > 0)
);
