CREATE TABLE IF NOT EXISTS order_items (
  order_id    NUMBER(19)     NOT NULL,
  line_no     NUMBER(5)      NOT NULL,
  sku         VARCHAR2(64 CHAR) NOT NULL,
  quantity    NUMBER(9)      NOT NULL,
  unit_price  NUMBER(12,2)   NOT NULL,
  CONSTRAINT order_items_pk PRIMARY KEY (order_id, line_no),
  CONSTRAINT order_items_order_fk FOREIGN KEY (order_id) REFERENCES orders (id),
  CONSTRAINT order_items_qty_chk CHECK (quantity > 0),
  CONSTRAINT order_items_price_chk CHECK (unit_price >= 0)
);
