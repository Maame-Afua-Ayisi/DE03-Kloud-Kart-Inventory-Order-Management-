-- test_06_rollup.sql — tests for sql/06_category_rollup.sql (v_category_closure, v_category_paths, low_stock_rollup).
\ir _begin.sql

-- ---- the numbers add up, at every level
SELECT pg_temp.t('every product is counted exactly once in its own category (or in "uncategorised")', (SELECT sum(products_direct) FROM low_stock_rollup()) = (SELECT count(*) FROM products), NULL);
SELECT pg_temp.t('roots together hold every categorised product', (SELECT sum(products_total) FROM low_stock_rollup() WHERE depth = 1) = (SELECT count(*) FROM products WHERE category_id IS NOT NULL), NULL);
SELECT pg_temp.t('parent total = its own products + the totals of its children (products, out of stock, low) for every category',
  NOT EXISTS (
    WITH r AS (SELECT * FROM low_stock_rollup() WHERE category_id IS NOT NULL)
    SELECT 1 FROM r p WHERE
      p.products_total <> p.products_direct + coalesce((SELECT sum(c.products_total) FROM r c JOIN categories k ON k.category_id = c.category_id WHERE k.parent_id = p.category_id), 0)
   OR p.out_total      <> p.out_direct      + coalesce((SELECT sum(c.out_total)      FROM r c JOIN categories k ON k.category_id = c.category_id WHERE k.parent_id = p.category_id), 0)
   OR p.low_total      <> p.low_direct      + coalesce((SELECT sum(c.low_total)      FROM r c JOIN categories k ON k.category_id = c.category_id WHERE k.parent_id = p.category_id), 0)), NULL);
SELECT pg_temp.t('direct counts match a plain GROUP BY on products',
  NOT EXISTS (SELECT 1 FROM low_stock_rollup() r JOIN (SELECT category_id, count(*) n, count(*) FILTER (WHERE stock_quantity <= 0) o, count(*) FILTER (WHERE stock_quantity BETWEEN 1 AND 5) l FROM products GROUP BY 1) p
              ON p.category_id = r.category_id WHERE r.products_direct <> p.n OR r.out_direct <> p.o OR r.low_direct <> p.l), NULL);
SELECT pg_temp.t('products with no category show up in an "(uncategorised)" row (37 of them)',
  (SELECT products_total FROM low_stock_rollup() WHERE category_id IS NULL AND path = '(uncategorised)') = (SELECT count(*) FROM products WHERE category_id IS NULL), NULL);

-- ---- paths and closure
SELECT pg_temp.t('breadcrumb for Cases: Electronics > Phones > Phone Accessories > Cases, depth 4',
  (SELECT path FROM v_category_paths WHERE category_id = 106) = 'Electronics > Phones > Phone Accessories > Cases' AND (SELECT depth FROM v_category_paths WHERE category_id = 106) = 4, NULL);
SELECT pg_temp.t('every category has exactly one path (none lost, none duplicated)', (SELECT count(*) FROM v_category_paths) = (SELECT count(*) FROM categories) AND (SELECT count(DISTINCT category_id) FROM v_category_paths) = (SELECT count(*) FROM categories), NULL);
SELECT pg_temp.t('closure: each category is its own ancestor once; no (descendant, ancestor) pair is repeated',
  (SELECT count(*) FROM v_category_closure WHERE hops = 0) = (SELECT count(*) FROM categories)
  AND NOT EXISTS (SELECT 1 FROM v_category_closure GROUP BY descendant_id, ancestor_id HAVING count(*) > 1), NULL);

-- ---- thresholds
SELECT pg_temp.t('threshold 0 means nothing is "low"; low grows with the threshold; out-of-stock does not change',
  (SELECT sum(low_total) FROM low_stock_rollup(0) WHERE depth = 1) = 0
  AND (SELECT sum(low_total) FROM low_stock_rollup(5) WHERE depth = 1) <= (SELECT sum(low_total) FROM low_stock_rollup(10) WHERE depth = 1)
  AND (SELECT sum(out_total) FROM low_stock_rollup(0)) = (SELECT sum(out_total) FROM low_stock_rollup(50)), NULL);

-- ---- speed budget (Nana's budget: a couple of seconds)
DO $$ DECLARE t0 timestamp := clock_timestamp(); e numeric; BEGIN
  PERFORM count(*) FROM low_stock_rollup(); e := extract(epoch FROM clock_timestamp() - t0);
  PERFORM pg_temp.t('the rollup over all categories runs in under 2 seconds', e < 2, round(e * 1000) || ' ms');
END $$;

-- ---- depth is not hard-coded: a 10-level chain under Cases, with one sold-out and one low product at the bottom
DO $$
DECLARE before_out bigint; before_low bigint; after_out bigint; after_low bigint; i integer; deep text;
BEGIN
  SELECT out_total, low_total INTO before_out, before_low FROM low_stock_rollup() WHERE category_id = 101;
  FOR i IN 1..10 LOOP
    INSERT INTO categories VALUES (9990200 + i, 'Level ' || (4 + i), CASE WHEN i = 1 THEN 106 ELSE 9990200 + i - 1 END);
  END LOOP;
  INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) VALUES
    (9990301, 'T6 sold out', 9990210, 5, 0, now()), (9990302, 'T6 low', 9990210, 5, 3, now()), (9990303, 'T6 fine', 9990210, 5, 80, now());
  SELECT out_total, low_total INTO after_out, after_low FROM low_stock_rollup() WHERE category_id = 101;
  PERFORM pg_temp.t('a 14-level-deep category is counted at the top (Electronics +1 out of stock, +1 low)', after_out = before_out + 1 AND after_low = before_low + 1, before_out || '/' || before_low || ' -> ' || after_out || '/' || after_low);
  PERFORM pg_temp.t('the deep category appears with depth 14 and a full breadcrumb', (SELECT depth FROM low_stock_rollup() WHERE category_id = 9990210) = 14 AND (SELECT path FROM low_stock_rollup() WHERE category_id = 9990210) LIKE 'Electronics > Phones > Phone Accessories > Cases > Level 5 >%', NULL);
  PERFORM pg_temp.t('every level of the chain carries the 3 products up', NOT EXISTS (SELECT 1 FROM low_stock_rollup() WHERE category_id BETWEEN 9990201 AND 9990210 AND products_total < 3), NULL);
END $$;

-- ---- the cycle guard in the query itself (the write-time trigger is switched off for this test)
DO $$
DECLARE n integer; t0 timestamp := clock_timestamp();
BEGIN
  ALTER TABLE categories DISABLE TRIGGER categories_no_cycle;
  UPDATE categories SET parent_id = 106 WHERE category_id = 101;                 -- Electronics now sits under its own descendant: a loop
  SELECT count(*) INTO n FROM low_stock_rollup();
  PERFORM pg_temp.t('with a loop in the data the rollup still finishes (no endless recursion)', n > 0 AND clock_timestamp() - t0 < interval '5 seconds', n || ' rows');
  PERFORM pg_temp.t('closure stays finite with a loop in the data', (SELECT count(*) FROM v_category_closure) < 10000, (SELECT count(*) FROM v_category_closure)::text);
  ALTER TABLE categories ENABLE TRIGGER categories_no_cycle;
END $$;

\ir _end.sql
