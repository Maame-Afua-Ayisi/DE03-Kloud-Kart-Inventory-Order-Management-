-- 01_baseline_naive.sql — the "before" evidence. NOT part of the normal run order.
-- Defines three naive versions of place_order so race_test.py can be run against each,
-- and holds the naive Monday report used for the timing baseline.
-- Run manually:  psql "$DATABASE_URL" -f sql/01_baseline_naive.sql   (then run race_test.py)
-- Re-running sql/04_place_order.sql afterwards replaces the function with the real one.

CREATE SEQUENCE IF NOT EXISTS naive_order_seq START 2000000;   -- ids are not what is being tested
CREATE SEQUENCE IF NOT EXISTS naive_item_seq  START 3000000;

-- ---- Variant A: "check, then act" in application logic ------------------------------
CREATE OR REPLACE FUNCTION place_order(p_customer_id bigint, p_product_id bigint, p_quantity integer)
RETURNS TABLE (success boolean, order_id bigint, message text)
LANGUAGE plpgsql AS $$
DECLARE v_stock int; v_oid bigint;
BEGIN
  SELECT stock_quantity INTO v_stock FROM products WHERE product_id = p_product_id;   -- look
  IF v_stock IS NULL OR v_stock < p_quantity THEN
    RETURN QUERY SELECT false, NULL::bigint, 'Out of stock'; RETURN;
  END IF;
  v_oid := nextval('naive_order_seq');                                                -- (gap: others read the same number here)
  INSERT INTO orders (order_id, customer_id, order_date, status, total_amount)
    SELECT v_oid, p_customer_id, now(), 'pending', price * p_quantity FROM products WHERE product_id = p_product_id;
  INSERT INTO order_items (order_item_id, order_id, product_id, quantity, unit_price)
    SELECT nextval('naive_item_seq'), v_oid, p_product_id, p_quantity, price FROM products WHERE product_id = p_product_id;
  UPDATE products SET stock_quantity = stock_quantity - p_quantity WHERE product_id = p_product_id;  -- act
  INSERT INTO inventory_log (log_id, product_id, change_qty, reason, created_at)
    VALUES (nextval('naive_item_seq'), p_product_id, -p_quantity, 'sale', now());
  RETURN QUERY SELECT true, v_oid, 'ok';
END $$;

-- ---- Variant B: "triggers alone" — a trigger that reads stock, then writes it ----------
-- (place_order only inserts the order lines; the trigger is supposed to protect stock.)
CREATE OR REPLACE FUNCTION trg_naive_take_stock() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_stock int;
BEGIN
  SELECT stock_quantity INTO v_stock FROM products WHERE product_id = NEW.product_id;   -- look
  IF v_stock < NEW.quantity THEN RAISE EXCEPTION 'Out of stock'; END IF;
  UPDATE products SET stock_quantity = stock_quantity - NEW.quantity WHERE product_id = NEW.product_id;  -- act
  RETURN NEW;
END $$;
-- To test Variant B:
--   DROP TRIGGER IF EXISTS naive_take_stock ON order_items;
--   CREATE TRIGGER naive_take_stock BEFORE INSERT ON order_items FOR EACH ROW EXECUTE FUNCTION trg_naive_take_stock();
--   and replace place_order with the version below (no stock logic inside it):
--
-- CREATE OR REPLACE FUNCTION place_order(p_customer_id bigint, p_product_id bigint, p_quantity integer)
-- RETURNS TABLE (success boolean, order_id bigint, message text) LANGUAGE plpgsql AS $f$
-- DECLARE v_oid bigint;
-- BEGIN
--   v_oid := nextval('naive_order_seq');
--   INSERT INTO orders VALUES (v_oid, p_customer_id, now(), 'pending', 0);
--   INSERT INTO order_items VALUES (nextval('naive_item_seq'), v_oid, p_product_id, p_quantity, 0);
--   INSERT INTO inventory_log VALUES (nextval('naive_item_seq'), p_product_id, -p_quantity, 'sale', now(), NULL);
--   RETURN QUERY SELECT true, v_oid, 'ok';
-- EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false, NULL::bigint, SQLERRM;
-- END $f$;

-- ---- The naive Monday report (reconstruction: Adwoa's real query was not supplied) -------
-- One correlated subquery per figure, per customer, against tables with no indexes.
-- Run it for a SAMPLE of customers (see docs/benchmarks.md); the full run is the one that does not finish.
-- Usage: replace :n with a customer count, e.g.  LIMIT 200
--
-- SELECT c.customer_id, c.full_name,
--   (SELECT coalesce(sum(o.total_amount),0) FROM orders o WHERE o.customer_id = c.customer_id
--      AND lower(trim(o.status)) IN ('completed','complete','shipped')) AS total_spent,
--   (SELECT count(*) FROM orders o WHERE o.customer_id = c.customer_id
--      AND lower(trim(o.status)) IN ('completed','complete','shipped')) AS order_count,
--   (SELECT coalesce(sum(o.total_amount),0) FROM orders o WHERE o.customer_id = c.customer_id
--      AND lower(trim(o.status)) IN ('completed','complete','shipped')
--      AND o.order_date >= date '2025-09-01' AND o.order_date < date '2025-10-01') AS m1,
--   ... (m2 .. m12 the same way, one subquery per month) ...
--   (SELECT coalesce(sum(o2.total_amount),0) FROM orders o2 WHERE o2.customer_id = c.customer_id
--      AND lower(trim(o2.status)) IN ('completed','complete','shipped')) AS running_total_at_last_order,
--   rank() OVER (ORDER BY (SELECT coalesce(sum(o.total_amount),0) FROM orders o WHERE o.customer_id = c.customer_id
--      AND lower(trim(o.status)) IN ('completed','complete','shipped')) DESC) AS spend_rank
-- FROM customers c ORDER BY spend_rank LIMIT 100;
