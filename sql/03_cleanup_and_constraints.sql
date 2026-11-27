-- 03_cleanup_and_constraints.sql — fixes the data and puts the guard rails in.
-- Run once, on a fresh load, in ONE transaction (any failure rolls everything back).
-- Principle: nothing is destroyed. Rows that cannot be trusted are MOVED to q_* quarantine tables
-- with a reason; text that was normalised keeps its original in a *_raw column; numbers that do
-- not reconcile get an explicit, labelled movement row instead of a silent overwrite.
-- Every step writes its row count to migration_log so the run can be checked against docs/diagnosis.md.

BEGIN;

-- ---------------------------------------------------------------- 0. re-run safety
DROP TABLE IF EXISTS q_orders, q_order_items, q_inventory_log, migration_log CASCADE;
DROP SEQUENCE IF EXISTS orders_order_id_seq, order_items_order_item_id_seq, inventory_log_log_id_seq CASCADE;

CREATE TABLE migration_log (
  step_no serial PRIMARY KEY, step text NOT NULL, rows_affected bigint, note text, ran_at timestamptz DEFAULT now());

-- ---------------------------------------------------------------- 1. quarantine tables
CREATE TABLE q_orders        (LIKE orders);       ALTER TABLE q_orders        ADD COLUMN quarantine_reason text, ADD COLUMN quarantined_at timestamptz DEFAULT now();
CREATE TABLE q_order_items   (LIKE order_items);  ALTER TABLE q_order_items   ADD COLUMN quarantine_reason text, ADD COLUMN quarantined_at timestamptz DEFAULT now();
CREATE TABLE q_inventory_log (LIKE inventory_log);ALTER TABLE q_inventory_log ADD COLUMN quarantine_reason text, ADD COLUMN quarantined_at timestamptz DEFAULT now();

-- 1a. order lines whose order does not exist (F9)
WITH d AS (DELETE FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = i.order_id) RETURNING i.*),
     m AS (INSERT INTO q_order_items SELECT d.*, 'order_id not in orders', now() FROM d RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '1a quarantine order_items with no order', count(*), 'F9' FROM m;

-- 1b. orders whose customer does not exist, together with their lines (F9)
WITH bad AS (SELECT o.order_id FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id)),
     di AS (DELETE FROM order_items i USING bad WHERE i.order_id = bad.order_id RETURNING i.*),
     mi AS (INSERT INTO q_order_items SELECT di.*, 'belongs to order with unknown customer', now() FROM di RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '1b quarantine lines of orders with no customer', count(*), 'F9' FROM mi;
WITH d AS (DELETE FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id) RETURNING o.*),
     m AS (INSERT INTO q_orders SELECT d.*, 'customer_id not in customers', now() FROM d RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '1b quarantine orders with no customer', count(*), 'F9' FROM m;

-- 1c. stock movements for products that do not exist (F9)
WITH d AS (DELETE FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id) RETURNING l.*),
     m AS (INSERT INTO q_inventory_log SELECT d.*, 'product_id not in products', now() FROM d RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '1c quarantine inventory_log with no product', count(*), 'F9' FROM m;

-- 1d. duplicate order lines: keep the lowest order_item_id of each identical group (F8)
WITH ranked AS (
  SELECT order_item_id, min(order_item_id) OVER w AS keep_id, row_number() OVER (w ORDER BY order_item_id) AS rn
  FROM order_items WINDOW w AS (PARTITION BY order_id, product_id, quantity, unit_price)),
 dups AS (SELECT order_item_id, keep_id FROM ranked WHERE rn > 1),
 d AS (DELETE FROM order_items i USING dups WHERE i.order_item_id = dups.order_item_id RETURNING i.*, dups.keep_id),
 m AS (INSERT INTO q_order_items SELECT d.order_item_id, d.order_id, d.product_id, d.quantity, d.unit_price,
                                        'duplicate of order_item_id ' || d.keep_id, now() FROM d RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '1d quarantine duplicate order lines', count(*), 'F8' FROM m;

-- ---------------------------------------------------------------- 2. normalise text (originals kept)
ALTER TABLE orders    ADD COLUMN status_raw text;
ALTER TABLE customers ADD COLUMN email_raw  text, ADD COLUMN city_raw text;
UPDATE orders    SET status_raw = status;
UPDATE customers SET email_raw = email, city_raw = city;

WITH u AS (UPDATE orders SET status = CASE lower(trim(status))
              WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END
           WHERE status IS DISTINCT FROM CASE lower(trim(status)) WHEN 'complete' THEN 'completed' WHEN 'canceled' THEN 'cancelled' ELSE lower(trim(status)) END
           RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '2a normalise orders.status (15 spellings -> 5)', count(*), 'F5' FROM u;

WITH u AS (UPDATE customers SET email = lower(trim(email)) WHERE email IS DISTINCT FROM lower(trim(email)) RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '2b normalise customers.email (trim + lower)', count(*), 'F6' FROM u;

WITH u AS (UPDATE customers SET city = initcap(trim(city)) WHERE city IS DISTINCT FROM initcap(trim(city)) RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '2c normalise customers.city (trim + initcap)', count(*), 'F13' FROM u;

-- ---------------------------------------------------------------- 3. category tree repairs (F10)
-- 9002 "Promotions" and 9001 "Seasonal Promotions" were each other's parent: make Promotions a root.
-- 9003 "Clearance" points at a parent (8999) that does not exist: make it a root.
WITH u AS (UPDATE categories SET parent_id = NULL WHERE category_id IN (9002, 9003) AND parent_id IN (9001, 8999) RETURNING 1)
INSERT INTO migration_log(step, rows_affected, note) SELECT '3 repair category loop / missing parent', count(*), 'F10: 9002->root, 9003->root' FROM u;

-- ---------------------------------------------------------------- 4. identifiers for new rows
-- (the tables had no way to mint ids; place_order needs them). Start above everything ever used, incl. quarantine.
CREATE SEQUENCE orders_order_id_seq           AS bigint;
CREATE SEQUENCE order_items_order_item_id_seq AS bigint;
CREATE SEQUENCE inventory_log_log_id_seq      AS bigint;
SELECT setval('orders_order_id_seq',           greatest((SELECT max(order_id) FROM orders), (SELECT coalesce(max(order_id),0) FROM q_orders), 1000000));
SELECT setval('order_items_order_item_id_seq', greatest((SELECT max(order_item_id) FROM order_items), (SELECT coalesce(max(order_item_id),0) FROM q_order_items), 2000000));
SELECT setval('inventory_log_log_id_seq',      greatest((SELECT max(log_id) FROM inventory_log), (SELECT coalesce(max(log_id),0) FROM q_inventory_log), 2000000));
ALTER TABLE orders          ALTER order_id      SET DEFAULT nextval('orders_order_id_seq');
ALTER TABLE order_items     ALTER order_item_id SET DEFAULT nextval('order_items_order_item_id_seq');
ALTER TABLE inventory_log   ALTER log_id        SET DEFAULT nextval('inventory_log_log_id_seq');
ALTER TABLE inventory_log   ADD COLUMN order_id bigint;     -- ties a sale movement to its order

-- ---------------------------------------------------------------- 5. reconcile stock with the log (F1)
-- Decision: the stock column is what the application sells from, so it is treated as the current truth;
-- where the log disagrees, add ONE labelled row per product so that  sum(log) = stock_quantity  holds from now on.
-- (Nothing is overwritten. Whether stock or log was right is a question for a physical count.)
WITH l AS (SELECT p.product_id, p.stock_quantity - coalesce(sum(g.change_qty), 0) AS diff
           FROM products p LEFT JOIN inventory_log g USING (product_id) GROUP BY p.product_id, p.stock_quantity),
     m AS (INSERT INTO inventory_log (product_id, change_qty, reason, created_at, note)
           SELECT product_id, diff, 'reconciliation', now(),
                  'migration: log did not match stock_quantity; stock column adopted (needs physical count to confirm)'
           FROM l WHERE diff <> 0 RETURNING change_qty)
INSERT INTO migration_log(step, rows_affected, note) SELECT '5 add reconciliation movements', count(*), 'F1; net units added to log: ' || coalesce(sum(change_qty),0) FROM m;

-- ---------------------------------------------------------------- 6. constraints
ALTER TABLE categories      ADD CONSTRAINT fk_categories_parent  FOREIGN KEY (parent_id)   REFERENCES categories(category_id);
ALTER TABLE products        ADD CONSTRAINT fk_products_category  FOREIGN KEY (category_id) REFERENCES categories(category_id);
ALTER TABLE orders          ADD CONSTRAINT fk_orders_customer    FOREIGN KEY (customer_id) REFERENCES customers(customer_id);
ALTER TABLE order_items     ADD CONSTRAINT fk_items_order        FOREIGN KEY (order_id)    REFERENCES orders(order_id);
ALTER TABLE order_items     ADD CONSTRAINT fk_items_product      FOREIGN KEY (product_id)  REFERENCES products(product_id);
ALTER TABLE inventory_log   ADD CONSTRAINT fk_log_product        FOREIGN KEY (product_id)  REFERENCES products(product_id);
ALTER TABLE inventory_log   ADD CONSTRAINT fk_log_order          FOREIGN KEY (order_id)    REFERENCES orders(order_id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE orders        ADD CONSTRAINT ck_orders_status   CHECK (status IN ('pending','shipped','completed','cancelled','refunded'));
ALTER TABLE orders        ADD CONSTRAINT ck_orders_total    CHECK (total_amount >= 0);
ALTER TABLE order_items   ADD CONSTRAINT ck_items_qty       CHECK (quantity > 0);
ALTER TABLE inventory_log ADD CONSTRAINT ck_log_reason      CHECK (reason IN ('sale','restock','return','correction','damage','stock_take','opening_balance','reconciliation'));
-- NOT VALID = enforced for every new or changed row, existing rows are left as they are and listed in views:
ALTER TABLE products      ADD CONSTRAINT ck_products_stock_nonneg CHECK (stock_quantity >= 0) NOT VALID;   -- 14 products are already below zero (F2)
ALTER TABLE order_items   ADD CONSTRAINT ck_items_price_pos       CHECK (unit_price > 0)       NOT VALID;   -- 300 lines have a zero/missing price (F11)

-- ---------------------------------------------------------------- 7. indexes (each one is used by a query in 05/06/07)
CREATE INDEX ix_orders_customer          ON orders (customer_id);
CREATE INDEX ix_orders_valid_cust_date   ON orders (customer_id, order_date) INCLUDE (total_amount) WHERE status IN ('completed','shipped');
CREATE INDEX ix_orders_valid_date        ON orders (order_date) INCLUDE (customer_id, total_amount) WHERE status IN ('completed','shipped');
CREATE INDEX ix_items_order              ON order_items (order_id);
CREATE INDEX ix_items_product            ON order_items (product_id);
CREATE INDEX ix_log_product_time         ON inventory_log (product_id, created_at);
CREATE INDEX ix_log_order                ON inventory_log (order_id) WHERE order_id IS NOT NULL;
CREATE INDEX ix_products_category        ON products (category_id);
CREATE INDEX ix_categories_parent        ON categories (parent_id);
CREATE INDEX ix_customers_email          ON customers (email);

-- ---------------------------------------------------------------- 8. category tree guard
-- Marketing keeps adding subcategories; a loop would hang every rollup. Refuse it at write time.
CREATE OR REPLACE FUNCTION trg_categories_no_cycle() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.parent_id IS NULL THEN RETURN NEW; END IF;
  IF NEW.parent_id = NEW.category_id OR EXISTS (
       WITH RECURSIVE up AS (SELECT category_id, parent_id FROM categories WHERE category_id = NEW.parent_id
                             UNION
                             SELECT c.category_id, c.parent_id FROM categories c JOIN up ON c.category_id = up.parent_id)
       SELECT 1 FROM up WHERE up.category_id = NEW.category_id) THEN
    RAISE EXCEPTION 'category % cannot sit under % (would create a loop)', NEW.category_id, NEW.parent_id;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS categories_no_cycle ON categories;
CREATE TRIGGER categories_no_cycle BEFORE INSERT OR UPDATE OF parent_id ON categories
  FOR EACH ROW EXECUTE FUNCTION trg_categories_no_cycle();

INSERT INTO migration_log(step, rows_affected, note) VALUES ('8 constraints, indexes, category guard installed', NULL, 'done');
COMMIT;

SELECT step_no, step, rows_affected, note FROM migration_log ORDER BY step_no;
