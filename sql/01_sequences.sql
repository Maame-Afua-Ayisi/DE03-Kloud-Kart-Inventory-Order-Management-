
-- 01_sequences.sql
-- Create safe automatic ID generation for new orders,
-- order items, and inventory movements.

CREATE SEQUENCE IF NOT EXISTS orders_order_id_seq;
CREATE SEQUENCE IF NOT EXISTS order_items_order_item_id_seq;
CREATE SEQUENCE IF NOT EXISTS inventory_log_log_id_seq;

-- Start each sequence after the existing maximum ID.
SELECT setval('orders_order_id_seq', (SELECT MAX(order_id) FROM orders));
SELECT setval('order_items_order_item_id_seq', (SELECT MAX(order_item_id) FROM order_items));
SELECT setval('inventory_log_log_id_seq', (SELECT MAX(log_id) FROM inventory_log));

-- Set automatic ID defaults.
ALTER TABLE orders
    ALTER COLUMN order_id SET DEFAULT nextval('orders_order_id_seq');

ALTER TABLE order_items
    ALTER COLUMN order_item_id SET DEFAULT nextval('order_items_order_item_id_seq');

ALTER TABLE inventory_log
    ALTER COLUMN log_id SET DEFAULT nextval('inventory_log_log_id_seq');

-- Associate each sequence with its table column.
ALTER SEQUENCE orders_order_id_seq OWNED BY orders.order_id;
ALTER SEQUENCE order_items_order_item_id_seq OWNED BY order_items.order_item_id;
ALTER SEQUENCE inventory_log_log_id_seq OWNED BY inventory_log.log_id;
