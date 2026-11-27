-- 99_verify.sql — self-check for the whole build. Run after 03..07. Changes nothing (everything is rolled back).
-- Prints one line per check: PASS / FAIL.  Expected figures come from docs/diagnosis.md.
--   psql "$DATABASE_URL" -f sql/99_verify.sql
\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE chk (n serial, name text, ok boolean, detail text);

-- ---- data: nothing lost, nothing dangling --------------------------------------------------
INSERT INTO chk(name, ok, detail) SELECT 'orders: live + quarantined = 159,384 loaded', (SELECT count(*) FROM orders) + (SELECT count(*) FROM q_orders) = 159384, (SELECT count(*) FROM orders) || ' + ' || (SELECT count(*) FROM q_orders);
INSERT INTO chk(name, ok, detail) SELECT 'order_items: live + quarantined = 336,559 loaded', (SELECT count(*) FROM order_items) + (SELECT count(*) FROM q_order_items) = 336559, (SELECT count(*) FROM order_items) || ' + ' || (SELECT count(*) FROM q_order_items);
INSERT INTO chk(name, ok, detail) SELECT 'inventory_log: loaded rows (live minus the 144 reconciliation rows) + quarantined = 282,352',
  (SELECT count(*) FROM inventory_log WHERE reason <> 'reconciliation') + (SELECT count(*) FROM q_inventory_log) = 282352,
  (SELECT count(*) FROM inventory_log WHERE reason <> 'reconciliation') || ' + ' || (SELECT count(*) FROM q_inventory_log);
INSERT INTO chk(name, ok, detail) SELECT 'no orphan rows remain', (SELECT count(*) FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id))
  + (SELECT count(*) FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = i.order_id))
  + (SELECT count(*) FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = i.product_id))
  + (SELECT count(*) FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id)) = 0, NULL;
INSERT INTO chk(name, ok, detail) SELECT 'order status has exactly the 5 canonical values', (SELECT count(DISTINCT status) FROM orders) = 5, (SELECT string_agg(DISTINCT status, ',') FROM orders);
INSERT INTO chk(name, ok, detail) SELECT 'no duplicate order lines remain', NOT EXISTS (SELECT 1 FROM order_items GROUP BY order_id, product_id, quantity, unit_price HAVING count(*) > 1), NULL;
INSERT INTO chk(name, ok, detail) SELECT 'books balance: stock_quantity = sum(movements) for every product', NOT EXISTS (SELECT 1 FROM v_stock_drift), (SELECT count(*) FROM v_stock_drift) || ' drifting';
INSERT INTO chk(name, ok, detail) SELECT 'known: 14 products still below zero (listed for Nana, not hidden)', (SELECT count(*) FROM products WHERE stock_quantity < 0) = 14, (SELECT count(*) FROM products WHERE stock_quantity < 0)::text;
INSERT INTO chk(name, ok, detail) SELECT 'only the two intentional NOT VALID constraints exist', (SELECT count(*) FROM pg_constraint WHERE NOT convalidated) = 2, (SELECT string_agg(conname, ',') FROM pg_constraint WHERE NOT convalidated);
INSERT INTO chk(name, ok, detail) SELECT 'every category has a root path (no loops, no missing parents)', NOT EXISTS (SELECT 1 FROM categories c WHERE c.category_id NOT IN (SELECT category_id FROM v_category_paths)), NULL;

-- ---- category rollup ------------------------------------------------------------------------
INSERT INTO chk(name, ok, detail)
SELECT 'rollup: direct counts add up to every product, roots add up to every categorised product',
  (SELECT sum(products_direct) FROM low_stock_rollup()) = (SELECT count(*) FROM products)
  AND (SELECT sum(products_total) FROM low_stock_rollup() WHERE depth = 1) = (SELECT count(*) FROM products WHERE category_id IS NOT NULL), NULL;

-- ---- Monday report --------------------------------------------------------------------------
INSERT INTO chk(name, ok, detail)
SELECT 'report: total_spent across customers = completed+shipped order value to 2026-08-31',
  (SELECT sum(total_spent) FROM monday_report('2026-08-31')) = (SELECT sum(total_amount) FROM orders WHERE status IN ('completed','shipped') AND order_date < '2026-09-01'),
  (SELECT sum(total_spent) FROM monday_report('2026-08-31'))::text;
INSERT INTO chk(name, ok, detail)
SELECT 'report: one row per person, covering all 40,420 customer rows', (SELECT count(*) FROM monday_report('2026-08-31')) = (SELECT count(DISTINCT person_id) FROM v_customer_identity)
  AND (SELECT sum(ids_merged) FROM monday_report('2026-08-31')) = 40420, (SELECT count(*) FROM monday_report('2026-08-31'))::text;
INSERT INTO chk(name, ok, detail)
SELECT 'report: last 12 months + earlier months never exceed the lifetime total', NOT EXISTS (
  SELECT 1 FROM monday_report('2026-08-31') WHERE m01+m02+m03+m04+m05+m06+m07+m08+m09+m10+m11+m12 > total_spent), NULL;
INSERT INTO chk(name, ok, detail)
SELECT 'running total ends at the report total (spot check: top 100)', NOT EXISTS (
  SELECT 1 FROM monday_top100('2099-01-01') t JOIN LATERAL (SELECT max(running_total) rt FROM v_customer_running_total r WHERE r.person_id = t.customer_id) x ON true
  WHERE abs(x.rt - t.total_spent) > 0.005), NULL;

-- ---- ordering, stock and the trail ------------------------------------------------------------
DO $$
DECLARE r record; cust bigint; pid integer := 9990001; s integer; oid bigint; n integer; msg text; ok1 boolean; ok2 boolean; ok3 boolean;
BEGIN
  SELECT min(customer_id) INTO cust FROM customers;
  INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES (pid, 'VERIFY FIXTURE', NULL, 10, 3, now());

  SELECT * INTO r FROM place_order(cust, pid, 2);
  INSERT INTO chk(name, ok, detail) VALUES ('place_order: buys 2 of 3', r.success AND r.order_id IS NOT NULL, r.message);
  oid := r.order_id;
  SELECT stock_quantity INTO s FROM products WHERE product_id = pid;
  INSERT INTO chk(name, ok, detail) VALUES ('place_order: stock fell to 1', s = 1, s::text);
  SELECT count(*) INTO n FROM inventory_log WHERE product_id = pid AND order_id = oid AND reason = 'sale' AND change_qty = -2;
  INSERT INTO chk(name, ok, detail) VALUES ('place_order: sale movement written and tied to the order', n = 1, n::text);

  SELECT * INTO r FROM place_order(cust, pid, 2);
  INSERT INTO chk(name, ok, detail) VALUES ('place_order: asking for 2 when 1 is left -> refused, says out of stock', NOT r.success AND r.order_id IS NULL AND r.message ILIKE '%out of stock%', r.message);
  SELECT * INTO r FROM place_order(cust, pid, 0);   INSERT INTO chk(name, ok, detail) VALUES ('place_order: quantity 0 refused', NOT r.success, r.message);
  SELECT * INTO r FROM place_order(cust, 9999999, 1); INSERT INTO chk(name, ok, detail) VALUES ('place_order: unknown product refused', NOT r.success, r.message);
  SELECT * INTO r FROM place_order(-1, pid, 1);     INSERT INTO chk(name, ok, detail) VALUES ('place_order: unknown customer refused', NOT r.success, r.message);

  SELECT * INTO r FROM cancel_order(oid);
  SELECT stock_quantity INTO s FROM products WHERE product_id = pid;
  INSERT INTO chk(name, ok, detail) VALUES ('cancel_order: pending order cancelled, 2 units back (stock = 3)', r.success AND s = 3, r.message);
  SELECT * INTO r FROM cancel_order(oid);
  INSERT INTO chk(name, ok, detail) VALUES ('cancel_order: cannot be cancelled twice (stock not inflated)', NOT r.success AND (SELECT stock_quantity FROM products WHERE product_id = pid) = 3, r.message);

  -- a back-door edit of stock still leaves a trail
  UPDATE products SET stock_quantity = stock_quantity - 1 WHERE product_id = pid;
  SELECT count(*) INTO n FROM inventory_log WHERE product_id = pid AND reason = 'correction' AND change_qty = -1 AND note LIKE 'direct update%';
  INSERT INTO chk(name, ok, detail) VALUES ('direct UPDATE of stock is logged as a correction, not silent', n = 1, n::text);

  BEGIN PERFORM record_stock_movement(pid, -1, 'correction', 'x');
        INSERT INTO chk(name, ok, detail) VALUES ('record_stock_movement: correction without a real note is refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN INSERT INTO chk(name, ok, detail) VALUES ('record_stock_movement: correction without a real note is refused', true, SQLERRM); END;
  PERFORM record_stock_movement(pid, 5, 'restock', 'supplier delivery');
  INSERT INTO chk(name, ok, detail) VALUES ('record_stock_movement: restock works', (SELECT stock_quantity FROM products WHERE product_id = pid) = 7, NULL);

  BEGIN UPDATE inventory_log SET change_qty = 0 WHERE product_id = pid;
        INSERT INTO chk(name, ok, detail) VALUES ('inventory_log rows cannot be edited', false, 'update allowed');
  EXCEPTION WHEN raise_exception THEN INSERT INTO chk(name, ok, detail) VALUES ('inventory_log rows cannot be edited', true, 'blocked'); END;

  BEGIN UPDATE products SET stock_quantity = -5 WHERE product_id = pid;
        INSERT INTO chk(name, ok, detail) VALUES ('stock below zero is refused by the database itself', false, 'allowed');
  EXCEPTION WHEN check_violation THEN INSERT INTO chk(name, ok, detail) VALUES ('stock below zero is refused by the database itself', true, 'blocked'); END;

  -- the application role can sell, but cannot touch stock or the log directly
  -- (results are held in variables and written to chk after RESET ROLE: the temp table belongs to the superuser)
  SET LOCAL ROLE kloudkart_app;
  BEGIN UPDATE products SET stock_quantity = 999 WHERE product_id = pid; ok1 := false;
  EXCEPTION WHEN insufficient_privilege THEN ok1 := true; END;
  BEGIN DELETE FROM inventory_log WHERE product_id = pid; ok2 := false;
  EXCEPTION WHEN insufficient_privilege THEN ok2 := true; END;
  SELECT * INTO r FROM place_order(cust, pid, 1);
  ok3 := r.success; msg := r.message;
  RESET ROLE;
  INSERT INTO chk(name, ok, detail) VALUES ('app role cannot UPDATE products directly', ok1, NULL);
  INSERT INTO chk(name, ok, detail) VALUES ('app role cannot DELETE from inventory_log', ok2, NULL);
  INSERT INTO chk(name, ok, detail) VALUES ('app role can still sell through place_order', ok3, msg);

  INSERT INTO chk(name, ok, detail) VALUES ('books still balance after all of the above', NOT EXISTS (SELECT 1 FROM v_stock_drift), NULL);
END $$;

SELECT n, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM chk WHERE detail IS DISTINCT FROM 'informational' ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM chk WHERE detail IS DISTINCT FROM 'informational';
ROLLBACK;
