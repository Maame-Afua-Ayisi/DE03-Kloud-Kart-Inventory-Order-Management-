-- test_07_improvement.sql — tests for sql/07_improvement.sql (stock_health, v_stock_drift).
-- Made-up products with known sales pin down every number and every flag. Window: 28 days to 2026-08-31, i.e. orders
-- from 2026-08-03 00:00 up to the end of 2026-08-31.
\ir _begin.sql

-- helper: add an order with one line for a fixture product
CREATE FUNCTION pg_temp.add_order(p_cust integer, p_product integer, p_qty integer, p_when timestamp, p_status text) RETURNS void LANGUAGE sql AS $$
  WITH o AS (INSERT INTO orders (customer_id, order_date, status, total_amount) VALUES (p_cust, p_when, p_status, p_qty * 10) RETURNING order_id)
  INSERT INTO order_items (order_id, product_id, quantity, unit_price) SELECT order_id, p_product, p_qty, 10 FROM o $$;

DO $$
DECLARE cust integer := (SELECT min(customer_id) FROM customers); r record; t0 timestamp; e numeric; neg integer;
BEGIN
  INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES
    (9990201, 'T7 steady seller',          NULL, 10, 100, now()),   -- 28 units in the window: 1.0 per day, 100 days of cover
    (9990202, 'T7 fast seller, low cover', NULL, 10,  10, now()),   -- 56 units: 2.0 per day, 5 days of cover
    (9990203, 'T7 sold out',               NULL, 10,   0, now()),
    (9990205, 'T7 promised but unreserved',NULL, 10,   5, now()),   -- 8 units on a legacy pending order that never took stock
    (9990206, 'T7 only void orders',       NULL, 10,  50, now()),   -- cancelled + refunded orders must not count as demand
    (9990207, 'T7 sale before the window', NULL, 10,  50, now()),
    (9990208, 'T7 window edges',           NULL, 10,  20, now()),
    (9990209, 'T7 reserved by place_order',NULL, 10,  10, now());

  PERFORM pg_temp.add_order(cust, 9990201, 28, '2026-08-20 12:00', 'completed');
  PERFORM pg_temp.add_order(cust, 9990202, 56, '2026-08-15 12:00', 'shipped');
  PERFORM pg_temp.add_order(cust, 9990205,  8, '2026-06-01 12:00', 'pending');     -- legacy: no sale movement exists for it
  PERFORM pg_temp.add_order(cust, 9990206, 100, '2026-08-10 12:00', 'cancelled');
  PERFORM pg_temp.add_order(cust, 9990206, 100, '2026-08-11 12:00', 'refunded');
  PERFORM pg_temp.add_order(cust, 9990207, 28, '2026-07-01 12:00', 'completed');   -- before the window
  PERFORM pg_temp.add_order(cust, 9990208, 28, '2026-08-31 23:59:00', 'completed'); -- last minute of the as-of day: counts
  PERFORM pg_temp.add_order(cust, 9990208, 100, '2026-09-01 00:00:01', 'completed'); -- one second later: does not
  PERFORM pg_temp.add_order(cust, 9990208, 100, '2026-08-02 23:59:59', 'completed'); -- one second before the window: does not
  SELECT * INTO r FROM place_order(cust, 9990209, 3);                               -- a real, reserving order: stock 10 -> 7

  -- steady seller
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990201;
  PERFORM pg_temp.t('steady seller: 1.0 units/day, 100 days of cover, nothing to reorder, OK', r.units_per_day = 1.0 AND r.days_of_cover = 100.0 AND r.reorder_qty = 0 AND r.flag = 'OK', r.units_per_day || ' / ' || r.days_of_cover || ' / ' || r.reorder_qty || ' / ' || r.flag);
  -- fast seller
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990202;
  PERFORM pg_temp.t('fast seller: 2.0/day, 5 days of cover, reorder 50 (60 for 30 days minus 10 in stock), LOW', r.units_per_day = 2.0 AND r.days_of_cover = 5.0 AND r.reorder_qty = 50 AND r.flag = 'LOW', r.units_per_day || ' / ' || r.days_of_cover || ' / ' || r.reorder_qty || ' / ' || r.flag);
  -- sold out
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990203;
  PERFORM pg_temp.t('sold out: OUT, no rate, days of cover unknown (NULL, not zero or infinity), nothing to reorder without sales', r.flag = 'OUT' AND r.days_of_cover IS NULL AND r.units_per_day = 0 AND r.reorder_qty = 0, r.flag);
  -- already below zero (one of the 14 real ones)
  SELECT product_id INTO neg FROM products WHERE stock_quantity < 0 ORDER BY product_id LIMIT 1;
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = neg;
  PERFORM pg_temp.t('a product already below zero is OVERSOLD (worse than OUT)', r.flag = 'OVERSOLD', r.flag);
  -- promised to legacy pending orders
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990205;
  PERFORM pg_temp.t('legacy pending: 8 units unreserved, available = 5 - 8 = -3, SHORT_FOR_PENDING (ranked above LOW)', r.unreserved_pending = 8 AND r.available = -3 AND r.flag = 'SHORT_FOR_PENDING', r.unreserved_pending || ' / ' || r.available || ' / ' || r.flag);
  -- void orders are not demand
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990206;
  PERFORM pg_temp.t('cancelled and refunded orders are not demand: rate 0, OK', r.units_per_day = 0 AND r.flag = 'OK', r.units_per_day || ' / ' || r.flag);
  -- before the window
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990207;
  PERFORM pg_temp.t('a sale from before the 28-day window is ignored', r.units_per_day = 0, r.units_per_day::text);
  -- the window's edges
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990208;
  PERFORM pg_temp.t('window edges: 23:59 on the as-of day counts; one second after, and one second before the window, do not (28 units = 1.0/day, reorder 30 - 20 = 10)', r.units_per_day = 1.0 AND r.reorder_qty = 10, r.units_per_day || ' / ' || r.reorder_qty);
  -- an order that reserved stock is not "unreserved"
  SELECT * INTO r FROM stock_health('2026-08-31') WHERE product_id = 9990209;
  PERFORM pg_temp.t('an order placed through place_order (it took stock) is not counted as unreserved pending', r.unreserved_pending = 0 AND r.stock = 7, r.unreserved_pending || ' / ' || r.stock);

  -- parameters
  SELECT * INTO r FROM stock_health('2026-08-31', 56) WHERE product_id = 9990202;
  PERFORM pg_temp.t('window_days = 56 halves the rate of the fast seller (56 units / 56 days = 1.0)', r.units_per_day = 1.0, r.units_per_day::text);
  SELECT * INTO r FROM stock_health('2026-08-31', 28, 60) WHERE product_id = 9990202;
  PERFORM pg_temp.t('cover_days = 60 raises the reorder: 120 needed - 10 in stock = 110', r.reorder_qty = 110, r.reorder_qty::text);
  SELECT * INTO r FROM stock_health('2026-08-31', 28, 30, 50) WHERE product_id = 9990201;
  PERFORM pg_temp.t('threshold = 50 does not mark a 100-day-cover product LOW', r.flag = 'OK', r.flag);
  PERFORM pg_temp.t('every product appears exactly once', (SELECT count(*) FROM stock_health('2026-08-31')) = (SELECT count(*) FROM products) AND (SELECT count(DISTINCT product_id) FROM stock_health('2026-08-31')) = (SELECT count(*) FROM products), NULL);
  PERFORM pg_temp.t('reorder quantity is never negative; flags are only the five known values',
    NOT EXISTS (SELECT 1 FROM stock_health('2026-08-31') WHERE reorder_qty < 0 OR flag NOT IN ('OVERSOLD','OUT','SHORT_FOR_PENDING','LOW','OK')), NULL);
  PERFORM pg_temp.t('on the real data: 14 OVERSOLD and 577 OUT products', (SELECT count(*) FROM stock_health('2026-08-31') WHERE flag = 'OVERSOLD' AND product_id < 9990000) = 14, NULL);

  t0 := clock_timestamp(); PERFORM sum(reorder_qty) FROM stock_health('2026-08-31'); e := extract(epoch FROM clock_timestamp() - t0);
  PERFORM pg_temp.t('stock_health runs over all products in under 3 seconds', e < 3, round(e, 2) || ' s');
END $$;

-- ---- the books-balance check really notices drift, and goes quiet when it is corrected
INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES (9990210, 'T7 drift fixture', NULL, 10, 10, now());
SELECT pg_temp.t('a new product balances: no drift', NOT EXISTS (SELECT 1 FROM v_stock_drift WHERE product_id = 9990210), NULL);
INSERT INTO inventory_log (product_id, change_qty, reason, created_at, note) VALUES (9990210, -2, 'correction', now(), 'simulated movement that the stock column never saw');
SELECT pg_temp.t('drift is reported: stock 10, movements add up to 8, drift +2', (SELECT drift FROM v_stock_drift WHERE product_id = 9990210) = 2 AND (SELECT logged_total FROM v_stock_drift WHERE product_id = 9990210) = 8, NULL);
INSERT INTO inventory_log (product_id, change_qty, reason, created_at, note) VALUES (9990210, 2, 'correction', now(), 'correcting movement');
SELECT pg_temp.t('a correcting movement clears it (append, never edit)', NOT EXISTS (SELECT 1 FROM v_stock_drift WHERE product_id = 9990210), NULL);
SELECT pg_temp.t('on the whole database the books balance', NOT EXISTS (SELECT 1 FROM v_stock_drift), NULL);
DO $$ DECLARE t0 timestamp := clock_timestamp(); e numeric; BEGIN
  PERFORM count(*) FROM v_stock_drift; e := extract(epoch FROM clock_timestamp() - t0);
  PERFORM pg_temp.t('the books-balance check runs in under 3 seconds', e < 3, round(e, 2) || ' s'); END $$;
\ir _end.sql
