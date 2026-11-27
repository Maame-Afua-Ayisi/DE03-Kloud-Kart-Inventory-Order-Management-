-- test_03_cleanup.sql — tests for sql/03_cleanup_and_constraints.sql
-- Expects the M03 bundle loaded and 03 applied (the expected counts are the bundle's).
\ir _begin.sql

-- nothing lost
SELECT pg_temp.t('orders: live + quarantined = 159,384 loaded', (SELECT count(*) FROM orders) + (SELECT count(*) FROM q_orders) = 159384, (SELECT count(*) FROM orders) || ' + ' || (SELECT count(*) FROM q_orders));
SELECT pg_temp.t('order_items: live + quarantined = 336,559 loaded', (SELECT count(*) FROM order_items) + (SELECT count(*) FROM q_order_items) = 336559, (SELECT count(*) FROM order_items) || ' + ' || (SELECT count(*) FROM q_order_items));
SELECT pg_temp.t('inventory_log: loaded rows + quarantined = 282,352', (SELECT count(*) FROM inventory_log WHERE reason <> 'reconciliation') + (SELECT count(*) FROM q_inventory_log) = 282352, NULL);
SELECT pg_temp.t('quarantine sizes: 210 orders, 1,738 lines, 120 movements', (SELECT count(*) FROM q_orders) = 210 AND (SELECT count(*) FROM q_order_items) = 1738 AND (SELECT count(*) FROM q_inventory_log) = 120, NULL);
SELECT pg_temp.t('every quarantined row has a reason', NOT EXISTS (SELECT 1 FROM q_orders WHERE quarantine_reason IS NULL) AND NOT EXISTS (SELECT 1 FROM q_order_items WHERE quarantine_reason IS NULL) AND NOT EXISTS (SELECT 1 FROM q_inventory_log WHERE quarantine_reason IS NULL), NULL);
SELECT pg_temp.t('quarantined duplicate lines name the line they duplicate', (SELECT count(*) FROM q_order_items WHERE quarantine_reason LIKE 'duplicate of order_item_id %') = 575, NULL);

-- no dangling rows, no duplicates
SELECT pg_temp.t('no order without a customer', NOT EXISTS (SELECT 1 FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id)), NULL);
SELECT pg_temp.t('no line without an order', NOT EXISTS (SELECT 1 FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = i.order_id)), NULL);
SELECT pg_temp.t('no line without a product', NOT EXISTS (SELECT 1 FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = i.product_id)), NULL);
SELECT pg_temp.t('no movement without a product', NOT EXISTS (SELECT 1 FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id)), NULL);
SELECT pg_temp.t('no duplicate order lines remain', NOT EXISTS (SELECT 1 FROM order_items GROUP BY order_id, product_id, quantity, unit_price HAVING count(*) > 1), NULL);

-- normalisation, with originals kept
SELECT pg_temp.t('status has exactly the 5 canonical values', (SELECT array_agg(DISTINCT status ORDER BY status) FROM orders) = ARRAY['cancelled','completed','pending','refunded','shipped'], (SELECT string_agg(DISTINCT status, ',') FROM orders));
SELECT pg_temp.t('status_raw kept for every order', NOT EXISTS (SELECT 1 FROM orders WHERE status_raw IS NULL), NULL);
SELECT pg_temp.t('"complete" became "completed" and "canceled" became "cancelled"',
  NOT EXISTS (SELECT 1 FROM orders WHERE lower(trim(status_raw)) IN ('complete','completed') AND status <> 'completed')
  AND NOT EXISTS (SELECT 1 FROM orders WHERE lower(trim(status_raw)) IN ('canceled','cancelled') AND status <> 'cancelled'), NULL);
SELECT pg_temp.t('other statuses only lost spaces/capitals, meaning unchanged', NOT EXISTS (
  SELECT 1 FROM orders WHERE lower(trim(status_raw)) NOT IN ('complete','completed','canceled','cancelled') AND status <> lower(trim(status_raw))), NULL);
SELECT pg_temp.t('emails are trimmed and lower-case, original kept', NOT EXISTS (SELECT 1 FROM customers WHERE email <> lower(trim(email)) OR email_raw IS NULL), NULL);
SELECT pg_temp.t('3,437 emails were changed (and are recoverable from email_raw)', (SELECT count(*) FROM customers WHERE email_raw <> email) = 3437, (SELECT count(*) FROM customers WHERE email_raw <> email)::text);
SELECT pg_temp.t('city: no case/space variants of the same city', (SELECT count(DISTINCT city) FROM customers) = (SELECT count(DISTINCT lower(trim(city))) FROM customers), NULL);

-- stock reconciliation and trail
SELECT pg_temp.t('144 reconciliation movements, net -2,375 units', (SELECT count(*) FROM inventory_log WHERE reason = 'reconciliation') = 144 AND (SELECT sum(change_qty) FROM inventory_log WHERE reason = 'reconciliation') = -2375, NULL);
SELECT pg_temp.t('books balance: stock = sum(movements) for every product', NOT EXISTS (SELECT 1 FROM v_stock_drift), NULL);
SELECT pg_temp.t('the 14 negative-stock products are still visible, not hidden', (SELECT count(*) FROM products WHERE stock_quantity < 0) = 14, NULL);

-- constraints, indexes, sequences
SELECT pg_temp.t('7 foreign keys exist and are validated', (SELECT count(*) FROM pg_constraint WHERE contype = 'f' AND convalidated AND conname IN
  ('fk_categories_parent','fk_products_category','fk_orders_customer','fk_items_order','fk_items_product','fk_log_product','fk_log_order')) = 7, NULL);
SELECT pg_temp.t('exactly 2 NOT VALID constraints (stock >= 0, price > 0), enforced on new rows', (SELECT array_agg(conname::text ORDER BY conname) FROM pg_constraint WHERE NOT convalidated) = ARRAY['ck_items_price_pos','ck_products_stock_nonneg'], NULL);
SELECT pg_temp.t('CHECK constraints exist: status, total, quantity, reason', (SELECT count(*) FROM pg_constraint WHERE conname IN ('ck_orders_status','ck_orders_total','ck_items_qty','ck_log_reason') AND convalidated) = 4, NULL);
SELECT pg_temp.t('all 10 indexes exist', (SELECT count(*) FROM pg_indexes WHERE indexname IN ('ix_orders_customer','ix_orders_valid_cust_date','ix_orders_valid_date','ix_items_order','ix_items_product','ix_log_product_time','ix_log_order','ix_products_category','ix_categories_parent','ix_customers_email')) = 10, NULL);
SELECT pg_temp.t('id sequences start above every id ever used (live + quarantine)',
  (SELECT last_value FROM orders_order_id_seq) >= greatest((SELECT max(order_id) FROM orders), (SELECT max(order_id) FROM q_orders))
  AND (SELECT last_value FROM order_items_order_item_id_seq) >= greatest((SELECT max(order_item_id) FROM order_items), (SELECT max(order_item_id) FROM q_order_items))
  AND (SELECT last_value FROM inventory_log_log_id_seq) >= greatest((SELECT max(log_id) FROM inventory_log), (SELECT max(log_id) FROM q_inventory_log)), NULL);
DO $$
DECLARE c integer := (SELECT min(customer_id) FROM customers);
BEGIN
  BEGIN INSERT INTO orders (customer_id, order_date, status, total_amount) VALUES (c, now(), 'weird', 1); PERFORM pg_temp.t('refused: unknown order status', false, 'accepted');
  EXCEPTION WHEN check_violation THEN PERFORM pg_temp.t('refused: unknown order status', true, NULL); END;
  BEGIN INSERT INTO orders (customer_id, order_date, status, total_amount) VALUES (-5, now(), 'pending', 1); PERFORM pg_temp.t('refused: order for a customer that does not exist', false, 'accepted');
  EXCEPTION WHEN foreign_key_violation THEN PERFORM pg_temp.t('refused: order for a customer that does not exist', true, NULL); END;
  BEGIN INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES (-5, -5, 1, 1); PERFORM pg_temp.t('refused: line for an order/product that does not exist', false, 'accepted');
  EXCEPTION WHEN foreign_key_violation THEN PERFORM pg_temp.t('refused: line for an order/product that does not exist', true, NULL); END;
  BEGIN INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES (9990001, 'T', NULL, 1, -1, now()); PERFORM pg_temp.t('refused: new product with negative stock', false, 'accepted');
  EXCEPTION WHEN check_violation THEN PERFORM pg_temp.t('refused: new product with negative stock', true, NULL); END;
  BEGIN INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES (9990002, 'T', 99999999, 1, 1, now()); PERFORM pg_temp.t('refused: product in a category that does not exist', false, 'accepted');
  EXCEPTION WHEN foreign_key_violation THEN PERFORM pg_temp.t('refused: product in a category that does not exist', true, NULL); END;
  BEGIN INSERT INTO inventory_log (product_id, change_qty, reason, created_at) VALUES ((SELECT min(product_id) FROM products), 1, 'because', now()); PERFORM pg_temp.t('refused: movement with a made-up reason', false, 'accepted');
  EXCEPTION WHEN check_violation THEN PERFORM pg_temp.t('refused: movement with a made-up reason', true, NULL); END;
END $$;

-- category repairs and guard
SELECT pg_temp.t('categories 9002 and 9003 repaired to roots; every category reaches a root',
  (SELECT parent_id FROM categories WHERE category_id = 9002) IS NULL AND (SELECT parent_id FROM categories WHERE category_id = 9003) IS NULL
  AND NOT EXISTS (SELECT 1 FROM categories c WHERE c.category_id NOT IN (SELECT category_id FROM v_category_paths)), NULL);
DO $$ BEGIN
  BEGIN INSERT INTO categories VALUES (9990101, 'Self', 9990101); PERFORM pg_temp.t('category cannot be its own parent', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('category cannot be its own parent', true, NULL); END;
  BEGIN UPDATE categories SET parent_id = 106 WHERE category_id = 101; PERFORM pg_temp.t('moving Electronics under its own descendant is refused (loop)', false, 'accepted');
  EXCEPTION WHEN raise_exception THEN PERFORM pg_temp.t('moving Electronics under its own descendant is refused (loop)', true, NULL); END;
  INSERT INTO categories VALUES (9990102, 'New leaf', 106);
  PERFORM pg_temp.t('adding a new subcategory under Cases is allowed', EXISTS (SELECT 1 FROM categories WHERE category_id = 9990102), NULL);
END $$;

-- the migration recorded its work
SELECT pg_temp.t('migration_log has a row for every step', (SELECT count(*) FROM migration_log) >= 11, (SELECT count(*) FROM migration_log)::text);
\ir _end.sql
