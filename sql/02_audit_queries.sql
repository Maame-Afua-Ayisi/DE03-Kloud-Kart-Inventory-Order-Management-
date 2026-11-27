-- 02_audit_queries.sql — Kloud Kart data audit (read-only; changes nothing).
-- Run against a fresh load:  psql "$DATABASE_URL" -f sql/02_audit_queries.sql
-- One block per finding (F1..F14). Each block returns the evidence quoted in docs/diagnosis.md.
-- "Void" = cancelled/canceled/refunded. Statuses are compared as lower(trim(status)).

\echo '== F1  Stock on hand vs. the movement log (every product should reconcile) =='
WITH l AS (SELECT product_id, sum(change_qty) AS net FROM inventory_log GROUP BY 1)
SELECT count(*)                                         AS products_with_log,
       count(*) FILTER (WHERE p.stock_quantity <> l.net) AS stock_differs_from_log,
       sum(p.stock_quantity - l.net) FILTER (WHERE p.stock_quantity <> l.net) AS net_unit_difference
FROM products p JOIN l USING (product_id);

\echo '== F2  Products already below zero (oversold) =='
SELECT count(*) AS negative_stock_products, min(stock_quantity) AS worst
FROM products WHERE stock_quantity < 0;

\echo '== F3  Units on completed/shipped orders vs. units in the log as sales =='
WITH sold AS (
  SELECT i.product_id, sum(i.quantity) AS u
  FROM order_items i JOIN orders o USING (order_id)
  WHERE lower(trim(o.status)) IN ('completed','complete','shipped') GROUP BY 1),
logged AS (
  SELECT product_id, -sum(change_qty) AS u FROM inventory_log WHERE reason = 'sale' GROUP BY 1)
SELECT sum(coalesce(s.u,0)) AS units_sold, sum(coalesce(g.u,0)) AS units_logged,
       count(*) FILTER (WHERE coalesce(s.u,0) <> coalesce(g.u,0)) AS products_differing
FROM sold s FULL JOIN logged g USING (product_id)
WHERE coalesce(s.product_id, g.product_id) < 90000;   -- 9xxxx ids are orphans (F9)

\echo '== F4  Pending orders: units promised, and whether any sale was logged for them =='
SELECT count(DISTINCT o.order_id) AS pending_orders, sum(i.quantity) AS units_on_pending_orders,
       round(sum(i.quantity * i.unit_price), 2) AS value
FROM orders o JOIN order_items i USING (order_id)
WHERE lower(trim(o.status)) = 'pending';
SELECT (SELECT count(*) FROM inventory_log WHERE reason = 'sale') AS sale_log_rows,
       (SELECT count(*) FROM order_items i JOIN orders o USING (order_id)
         WHERE lower(trim(o.status)) IN ('completed','complete','shipped')) AS items_on_completed_or_shipped,
       (SELECT count(*) FROM order_items i JOIN orders o USING (order_id)
         WHERE lower(trim(o.status)) = 'pending') AS items_on_pending;

\echo '== F5  Status spellings, and what "total spend" becomes depending on what you count =='
SELECT status, count(*) FROM orders GROUP BY 1 ORDER BY lower(trim(status)), 1;
SELECT CASE WHEN lower(trim(status)) IN ('cancelled','canceled','refunded') THEN 'void'
            WHEN lower(trim(status)) = 'pending' THEN 'pending' ELSE 'real (completed/shipped)' END AS kind,
       count(*) AS orders, round(sum(total_amount), 2) AS amount
FROM orders GROUP BY 1 ORDER BY 3 DESC;

\echo '== F6  Same customer, several ids (shared email, compared after trim + lower-case) — and spend split across them =='
SELECT count(*) FILTER (WHERE email <> trim(email))        AS emails_with_stray_spaces,
       count(*) FILTER (WHERE email <> lower(email))       AS emails_with_capitals,
       (SELECT count(*) FROM (SELECT email FROM customers GROUP BY 1 HAVING count(*) > 1) x) AS dup_groups_by_exact_email
FROM customers;
WITH g AS (SELECT lower(trim(email)) AS e, array_agg(customer_id) AS ids FROM customers GROUP BY 1 HAVING count(*) > 1)
SELECT count(*) AS duplicate_email_groups,
       sum(cardinality(ids) - 1) AS extra_customer_rows,
       count(*) FILTER (WHERE (SELECT count(DISTINCT customer_id) FROM orders WHERE customer_id = ANY (g.ids)) > 1) AS groups_with_orders_on_2plus_ids
FROM g;

\echo '== F7  Order total vs. sum of its items (ratio shows the pattern) =='
WITH s AS (SELECT o.order_id, o.total_amount t, sum(i.quantity * i.unit_price) c
           FROM orders o JOIN order_items i USING (order_id) GROUP BY 1, 2)
SELECT count(*) AS orders, count(*) FILTER (WHERE abs(t - c) > 0.01) AS mismatched,
       round(sum(t - c) FILTER (WHERE abs(t - c) > 0.01), 2) AS net_difference,
       round(sum(abs(t - c)) FILTER (WHERE abs(t - c) > 0.01), 2) AS gross_difference
FROM s;
WITH s AS (SELECT o.order_id, o.total_amount t, sum(i.quantity * i.unit_price) c
           FROM orders o JOIN order_items i USING (order_id) GROUP BY 1, 2 HAVING sum(i.quantity * i.unit_price) > 0)
SELECT round((t / c)::numeric, 2) AS ratio, count(*) FROM s WHERE abs(t - c) > 0.01 GROUP BY 1 ORDER BY 2 DESC LIMIT 6;

\echo '== F8  Duplicate order lines (identical order/product/qty/price) =='
SELECT count(*) AS groups, sum(c - 1) AS extra_rows, round(sum((c - 1) * quantity * unit_price), 2) AS extra_value
FROM (SELECT order_id, product_id, quantity, unit_price, count(*) c FROM order_items GROUP BY 1,2,3,4 HAVING count(*) > 1) x;
WITH d AS (SELECT order_id, sum((c - 1) * quantity * unit_price) AS extra
           FROM (SELECT order_id, product_id, quantity, unit_price, count(*) c FROM order_items GROUP BY 1,2,3,4 HAVING count(*) > 1) x GROUP BY 1),
     s AS (SELECT order_id, sum(quantity * unit_price) c FROM order_items GROUP BY 1)
SELECT count(*) AS orders_with_dups,
       count(*) FILTER (WHERE abs(o.total_amount - (s.c - d.extra)) <= 0.01) AS total_matches_without_the_extra_copy,
       count(*) FILTER (WHERE abs(o.total_amount - s.c) <= 0.01)             AS total_matches_with_it
FROM d JOIN s USING (order_id) JOIN orders o USING (order_id);

\echo '== F9  Orphans (no foreign keys exist) =='
SELECT 'orders -> missing customer' AS what, count(*) AS rows, round(sum(total_amount), 2) AS amount
FROM orders o WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id)
UNION ALL
SELECT 'order_items -> missing order', count(*), round(sum(quantity * unit_price), 2)
FROM order_items i WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = i.order_id)
UNION ALL
SELECT 'inventory_log -> missing product', count(*), NULL
FROM inventory_log l WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = l.product_id);

\echo '== F10 Category tree: unreachable categories, products with no category, depth =='
WITH RECURSIVE t AS (
  SELECT category_id, 1 AS depth, ARRAY[category_id] AS path FROM categories WHERE parent_id IS NULL
  UNION ALL
  SELECT c.category_id, t.depth + 1, t.path || c.category_id
  FROM categories c JOIN t ON c.parent_id = t.category_id WHERE NOT c.category_id = ANY (t.path))
SELECT c.category_id, c.category_name, c.parent_id, 'not reachable from any root' AS problem
FROM categories c WHERE c.category_id NOT IN (SELECT category_id FROM t);
SELECT count(*) AS products_without_category, round(sum(stock_quantity * price), 2) AS stock_value
FROM products WHERE category_id IS NULL;
SELECT p.category_id, count(*) AS products FROM products p
WHERE p.category_id IN (9001, 9002, 9003) GROUP BY 1;

\echo '== F11 Zero or missing prices on order lines =='
SELECT count(*) FILTER (WHERE unit_price IS NULL) AS null_price, count(*) FILTER (WHERE unit_price = 0) AS zero_price
FROM order_items;

\echo '== F12 Dates: orders after the data effectively ends (Aug 2026) =='
SELECT count(*) AS orders_after_2026_08_31, min(order_date), max(order_date), round(sum(total_amount), 2) AS amount
FROM orders WHERE order_date >= '2026-09-01';
SELECT max(order_date) FILTER (WHERE order_date < '2026-09-01') AS last_normal_order FROM orders;

\echo '== F13 Cosmetic: city spellings, correction notes =='
SELECT '[' || city || ']' AS city, count(*) FROM customers WHERE lower(trim(city)) = 'accra' GROUP BY 1 ORDER BY 1;
SELECT count(*) AS corrections, count(*) FILTER (WHERE note IS NULL OR note IN ('', '??')) AS no_usable_reason
FROM inventory_log WHERE reason = 'correction';

\echo '== N1  Looked wrong, is not: line prices differ from current product price (history) =='
SELECT count(*) AS lines, count(*) FILTER (WHERE i.unit_price <> p.price) AS differ
FROM order_items i JOIN products p USING (product_id);
\echo '== N2  Looked wrong, is not: customers registered after their first order =='
SELECT count(*) FILTER (WHERE c.registered_at > f.first_order) AS registered_after_first_order
FROM customers c JOIN (SELECT customer_id, min(order_date) first_order FROM orders GROUP BY 1) f USING (customer_id);
