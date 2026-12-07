-- 0003: order lines; the primary key (order_id, line_no) serves "the lines of one order, in order".
CREATE TABLE IF NOT EXISTS order_items (
  order_id   BIGINT UNSIGNED NOT NULL,
  line_no    SMALLINT UNSIGNED NOT NULL,
  sku        VARCHAR(64)     NOT NULL,
  qty        INT UNSIGNED    NOT NULL,
  unit_price DECIMAL(14,2)   NOT NULL,
  PRIMARY KEY (order_id, line_no),
  CONSTRAINT fk_items_order FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE,
  CONSTRAINT ck_items_qty CHECK (qty > 0),
  CONSTRAINT ck_items_price CHECK (unit_price >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
