-- test_04_place_order.sql — tests for sql/04_place_order.sql (place_order, cancel_order, record_stock_movement,
-- the movement trigger, the append-only log, the application role). The concurrency side is covered by race_test.py
-- and tests/extra_concurrency_test.py; this file covers the single-session behaviour.
\ir _begin.sql

DO $$
DECLARE r record; cust integer := (SELECT min(customer_id) FROM customers);
        p1 integer := 9990011; p2 integer := 9990012; p3 integer := 9990013;
        s integer; n integer; n2 integer; oid bigint; legacy bigint; done_oid integer; stock_before bigint; stock_after bigint;
        ok1 boolean; ok2 boolean; ok3 boolean; msg text;
BEGIN
  INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES
    (p1, 'T4 fixture one', NULL, 12.50, 5, now()), (p2, 'T4 fixture two', NULL, 3.00, 4, now()), (p3, 'T4 zero stock', NULL, 1.00, 0, now());

  -- ---- the trail on insert
  SELECT count(*) INTO n FROM inventory_log WHERE product_id = p1 AND reason = 'opening_balance' AND change_qty = 5;
  PERFORM pg_temp.t('new product with stock logs an opening_balance movement', n = 1, n::text);
  SELECT count(*) INTO n FROM inventory_log WHERE product_id = p3;
  PERFORM pg_temp.t('new product with zero stock logs nothing', n = 0, n::text);

  -- ---- a normal sale
  SELECT * INTO r FROM place_order(cust, p1, 2);
  oid := r.order_id;
  PERFORM pg_temp.t('sale: success with an order id and a message', r.success AND r.order_id IS NOT NULL AND r.message <> '', r.message);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  PERFORM pg_temp.t('sale: stock 5 -> 3', s = 3, s::text);
  PERFORM pg_temp.t('sale: order is pending, for that customer, total = price x quantity (25.00), dated now',
    EXISTS (SELECT 1 FROM orders WHERE order_id = oid AND status = 'pending' AND customer_id = cust AND total_amount = 25.00 AND abs(extract(epoch FROM now() - order_date)) < 60), NULL);
  PERFORM pg_temp.t('sale: one line, right product, quantity and price',
    (SELECT count(*) FROM order_items WHERE order_id = oid) = 1 AND EXISTS (SELECT 1 FROM order_items WHERE order_id = oid AND product_id = p1 AND quantity = 2 AND unit_price = 12.50), NULL);
  PERFORM pg_temp.t('sale: exactly one sale movement of -2, tied to the order',
    (SELECT count(*) FROM inventory_log WHERE order_id = oid) = 1 AND EXISTS (SELECT 1 FROM inventory_log WHERE order_id = oid AND product_id = p1 AND reason = 'sale' AND change_qty = -2), NULL);
  PERFORM pg_temp.t('the movement labels do not leak after the sale', coalesce(current_setting('kloudkart.reason', true), '') = '' AND coalesce(current_setting('kloudkart.order_id', true), '') = '', NULL);

  -- ---- refusals change nothing
  SELECT count(*) INTO n FROM orders; SELECT count(*) INTO n2 FROM order_items;
  SELECT * INTO r FROM place_order(cust, p1, 4);
  PERFORM pg_temp.t('asking for 4 when 3 are left: refused, "out of stock", says how many are available',
    NOT r.success AND r.order_id IS NULL AND r.message ILIKE '%out of stock%' AND r.message LIKE '%3%', r.message);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  PERFORM pg_temp.t('refusal: stock untouched, no order, no line created', s = 3 AND (SELECT count(*) FROM orders) = n AND (SELECT count(*) FROM order_items) = n2, NULL);
  SELECT * INTO r FROM place_order(cust, p3, 1);
  PERFORM pg_temp.t('product with zero stock: refused, "only 0 available"', NOT r.success AND r.message ILIKE '%out of stock%' AND r.message LIKE '%0%', r.message);
  SELECT * INTO r FROM place_order(cust, p1, 0);        PERFORM pg_temp.t('quantity 0 refused', NOT r.success AND r.order_id IS NULL, r.message);
  SELECT * INTO r FROM place_order(cust, p1, -2);       PERFORM pg_temp.t('negative quantity refused', NOT r.success, r.message);
  SELECT * INTO r FROM place_order(cust, p1, NULL);     PERFORM pg_temp.t('null quantity refused', NOT r.success, r.message);
  SELECT * INTO r FROM place_order(cust, 9999999, 1);   PERFORM pg_temp.t('unknown product refused', NOT r.success AND r.message ILIKE '%unknown product%', r.message);
  SELECT * INTO r FROM place_order(-1, p1, 1);          PERFORM pg_temp.t('unknown customer refused', NOT r.success AND r.message ILIKE '%unknown customer%', r.message);
  SELECT * INTO r FROM place_order(NULL, p1, 1);        PERFORM pg_temp.t('null customer refused', NOT r.success, r.message);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  PERFORM pg_temp.t('after all the refusals stock is still 3', s = 3, s::text);

  -- ---- the exact boundary: buy every last unit, then the next buyer is refused
  SELECT * INTO r FROM place_order(cust, p2, 4);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p2;
  PERFORM pg_temp.t('buying exactly all remaining units succeeds and leaves 0', r.success AND s = 0, r.message);
  SELECT * INTO r FROM place_order(cust, p2, 1);
  PERFORM pg_temp.t('the next buyer is told out of stock', NOT r.success AND r.message ILIKE '%out of stock%', r.message);

  -- ---- cancel_order
  SELECT * INTO r FROM cancel_order(oid);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  PERFORM pg_temp.t('cancel: pending order cancelled, its 2 units returned (stock 5)', r.success AND s = 5 AND (SELECT status FROM orders WHERE order_id = oid) = 'cancelled', r.message);
  PERFORM pg_temp.t('cancel: the return is logged as a "return" tied to the order', EXISTS (SELECT 1 FROM inventory_log WHERE order_id = oid AND reason = 'return' AND change_qty = 2), NULL);
  SELECT * INTO r FROM cancel_order(oid);
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  PERFORM pg_temp.t('cancel twice: second refused, stock not inflated', NOT r.success AND s = 5, r.message);
  SELECT * INTO r FROM cancel_order(-12345);
  PERFORM pg_temp.t('cancel unknown order refused', NOT r.success, r.message);
  SELECT order_id INTO done_oid FROM orders WHERE status = 'completed' ORDER BY order_id LIMIT 1;
  SELECT * INTO r FROM cancel_order(done_oid);
  PERFORM pg_temp.t('cancel a completed order refused', NOT r.success AND (SELECT status FROM orders WHERE order_id = done_oid) = 'completed', r.message);
  SELECT order_id INTO legacy FROM orders o WHERE status = 'pending' AND NOT EXISTS (SELECT 1 FROM inventory_log l WHERE l.order_id = o.order_id) ORDER BY order_id LIMIT 1;
  SELECT coalesce(sum(stock_quantity), 0) INTO stock_before FROM products WHERE product_id IN (SELECT product_id FROM order_items WHERE order_id = legacy);
  SELECT * INTO r FROM cancel_order(legacy);
  SELECT coalesce(sum(stock_quantity), 0) INTO stock_after FROM products WHERE product_id IN (SELECT product_id FROM order_items WHERE order_id = legacy);
  PERFORM pg_temp.t('cancel a legacy pending order (never took stock): cancelled, stock NOT inflated', r.success AND stock_before = stock_after AND r.message ILIKE '%no stock had been reserved%', r.message);

  -- ---- direct changes still leave a trail; non-stock changes do not
  UPDATE products SET stock_quantity = stock_quantity - 1 WHERE product_id = p1;
  PERFORM pg_temp.t('direct UPDATE of stock is logged as a correction (not mislabelled as a sale)', EXISTS (SELECT 1 FROM inventory_log WHERE product_id = p1 AND reason = 'correction' AND change_qty = -1 AND note LIKE 'direct update%'), NULL);
  SELECT count(*) INTO n FROM inventory_log WHERE product_id = p1;
  UPDATE products SET price = 99 WHERE product_id = p1;
  PERFORM pg_temp.t('changing the price (not the stock) adds no movement', (SELECT count(*) FROM inventory_log WHERE product_id = p1) = n, NULL);

  -- ---- record_stock_movement
  BEGIN PERFORM record_stock_movement(p1, 1, 'sale', 'x'); PERFORM pg_temp.t('record_stock_movement: reason "sale" refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: reason "sale" refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(p1, 0, 'restock', 'nothing'); PERFORM pg_temp.t('record_stock_movement: zero change refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: zero change refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(p1, -3, 'restock', 'wrong sign'); PERFORM pg_temp.t('record_stock_movement: negative restock refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: negative restock refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(p1, 3, 'damage', 'wrong sign'); PERFORM pg_temp.t('record_stock_movement: positive damage refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: positive damage refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(p1, -1, 'correction', 'x'); PERFORM pg_temp.t('record_stock_movement: correction with a one-letter note refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: correction with a one-letter note refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(9999999, 1, 'restock', 'no such product'); PERFORM pg_temp.t('record_stock_movement: unknown product refused', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('record_stock_movement: unknown product refused', true, NULL); END;
  BEGIN PERFORM record_stock_movement(p1, -100, 'damage', 'would go below zero'); PERFORM pg_temp.t('record_stock_movement: write-off below zero refused by the stock check', false, 'accepted');
  EXCEPTION WHEN check_violation THEN PERFORM pg_temp.t('record_stock_movement: write-off below zero refused by the stock check', true, NULL); END;
  SELECT stock_quantity INTO s FROM products WHERE product_id = p1;
  s := record_stock_movement(p1, 10, 'restock', 'supplier delivery');
  PERFORM pg_temp.t('record_stock_movement: restock +10 returns the new stock', s = (SELECT stock_quantity FROM products WHERE product_id = p1), s::text);
  PERFORM pg_temp.t('record_stock_movement: restock logged with its reason and note', EXISTS (SELECT 1 FROM inventory_log WHERE product_id = p1 AND reason = 'restock' AND change_qty = 10 AND note = 'supplier delivery'), NULL);
  PERFORM record_stock_movement(p1, -2, 'damage', 'dropped in the warehouse');
  PERFORM pg_temp.t('record_stock_movement: damage logged', EXISTS (SELECT 1 FROM inventory_log WHERE product_id = p1 AND reason = 'damage' AND change_qty = -2 AND note = 'dropped in the warehouse'), NULL);

  -- ---- the log cannot be edited
  BEGIN UPDATE inventory_log SET change_qty = 0 WHERE product_id = p1; PERFORM pg_temp.t('log rows cannot be edited', false, 'update allowed');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('log rows cannot be edited', true, NULL); END;

  -- ---- stock below zero is refused by the database itself
  BEGIN UPDATE products SET stock_quantity = -5 WHERE product_id = p1; PERFORM pg_temp.t('direct update to negative stock refused', false, 'allowed');
  EXCEPTION WHEN check_violation THEN PERFORM pg_temp.t('direct update to negative stock refused', true, NULL); END;

  -- ---- books balance for every fixture
  PERFORM pg_temp.t('books balance for the fixtures after all of the above', NOT EXISTS (SELECT 1 FROM v_stock_drift WHERE product_id IN (p1, p2, p3)), NULL);

  -- ---- the application role (results held in variables: the temp table belongs to the superuser)
  SET LOCAL ROLE kloudkart_app;
  BEGIN UPDATE products SET stock_quantity = 999 WHERE product_id = p1; ok1 := false; EXCEPTION WHEN insufficient_privilege THEN ok1 := true; END;
  BEGIN DELETE FROM inventory_log WHERE product_id = p1; ok2 := false; EXCEPTION WHEN insufficient_privilege THEN ok2 := true; END;
  BEGIN INSERT INTO orders (customer_id, order_date, status, total_amount) VALUES (cust, now(), 'pending', 1); ok3 := false; EXCEPTION WHEN insufficient_privilege THEN ok3 := true; END;
  SELECT * INTO r FROM place_order(cust, p1, 1); msg := r.message;
  RESET ROLE;
  PERFORM pg_temp.t('app role cannot UPDATE products directly', ok1, NULL);
  PERFORM pg_temp.t('app role cannot DELETE from inventory_log', ok2, NULL);
  PERFORM pg_temp.t('app role cannot INSERT orders directly (only through place_order)', ok3, NULL);
  PERFORM pg_temp.t('app role can still sell through place_order', r.success, msg);
  PERFORM pg_temp.t('the app role can read the data', has_table_privilege('kloudkart_app', 'products', 'SELECT'), NULL);
END $$;

-- ---- how the functions are built
SELECT pg_temp.t('place_order runs with the owner''s rights and a fixed search_path', (SELECT prosecdef AND proconfig::text LIKE '%search_path%' FROM pg_proc WHERE proname = 'place_order'), NULL);
SELECT pg_temp.t('place_order is not executable by PUBLIC, only by the app role', NOT has_function_privilege('public', 'place_order(bigint,bigint,integer)', 'EXECUTE') AND has_function_privilege('kloudkart_app', 'place_order(bigint,bigint,integer)', 'EXECUTE'), NULL);
SELECT pg_temp.t('place_order has the contract race_test.py expects: (success boolean, order_id bigint, message text)',
  (SELECT pg_get_function_result(oid) FROM pg_proc WHERE proname = 'place_order') = 'TABLE(success boolean, order_id bigint, message text)', NULL);
\ir _end.sql
