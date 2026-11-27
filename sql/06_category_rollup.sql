-- 06_category_rollup.sql — low-stock visibility rolled up the nested category tree.
-- Objects: v_category_closure, v_category_paths, low_stock_rollup(threshold).
-- No depth is hard-coded: the tree is walked with recursive queries, so a fifth or sixth level that marketing adds
-- tomorrow shows up with no code change. A cycle guard (and the trigger from 03) stops a bad edit from hanging it.
--
-- Definitions (assumptions, see docs/decisions.md):
--   out of stock = stock_quantity <= 0        low stock = 1 .. p_threshold units (default 5)
--   a product counts once for its own category and once for each ancestor above it (never twice for the same ancestor)

-- every (descendant, ancestor) pair, including each category as its own ancestor (hops = 0)
CREATE OR REPLACE VIEW v_category_closure AS
WITH RECURSIVE up AS (
  SELECT category_id AS descendant_id, category_id AS ancestor_id, 0 AS hops, ARRAY[category_id] AS seen FROM categories
  UNION ALL
  SELECT up.descendant_id, c.parent_id, up.hops + 1, up.seen || c.parent_id
  FROM up JOIN categories c ON c.category_id = up.ancestor_id
  WHERE c.parent_id IS NOT NULL AND NOT (c.parent_id = ANY (up.seen))        -- cycle guard
)
SELECT descendant_id, ancestor_id, hops FROM up;

-- readable breadcrumb for each category:  Electronics > Phones > Phone Accessories > Cases
CREATE OR REPLACE VIEW v_category_paths AS
WITH RECURSIVE down AS (
  SELECT category_id, 1 AS depth, ARRAY[category_name] AS names, ARRAY[category_id] AS ids FROM categories WHERE parent_id IS NULL
  UNION ALL
  SELECT c.category_id, d.depth + 1, d.names || c.category_name, d.ids || c.category_id
  FROM categories c JOIN down d ON c.parent_id = d.category_id
  WHERE NOT (c.category_id = ANY (d.ids))                                     -- cycle guard
)
SELECT category_id, depth, array_to_string(names, ' > ') AS path, names AS path_names FROM down;

CREATE OR REPLACE FUNCTION low_stock_rollup(p_threshold integer DEFAULT 5)
RETURNS TABLE (category_id integer, path text, depth integer,
               products_direct bigint, out_direct bigint, low_direct bigint,
               products_total bigint, out_total bigint, low_total bigint)
LANGUAGE sql STABLE AS $$
  WITH direct AS (
    SELECT p.category_id,
           count(*)                                                        AS n,
           count(*) FILTER (WHERE p.stock_quantity <= 0)                   AS out_n,
           count(*) FILTER (WHERE p.stock_quantity BETWEEN 1 AND p_threshold) AS low_n
    FROM products p GROUP BY p.category_id
  ), rolled AS (                                  -- add each category's products to itself and every ancestor
    SELECT cl.ancestor_id AS category_id, sum(d.n) AS n, sum(d.out_n) AS out_n, sum(d.low_n) AS low_n
    FROM v_category_closure cl JOIN direct d ON d.category_id = cl.descendant_id
    GROUP BY cl.ancestor_id
  )
  SELECT cp.category_id, cp.path, cp.depth,
         coalesce(d.n, 0), coalesce(d.out_n, 0), coalesce(d.low_n, 0),
         coalesce(r.n, 0)::bigint, coalesce(r.out_n, 0)::bigint, coalesce(r.low_n, 0)::bigint
  FROM v_category_paths cp
  LEFT JOIN direct d ON d.category_id = cp.category_id
  LEFT JOIN rolled r ON r.category_id = cp.category_id
  UNION ALL                                        -- products with no category must not vanish from the totals
  SELECT NULL, '(uncategorised)', 0, d.n, d.out_n, d.low_n, d.n, d.out_n, d.low_n FROM direct d WHERE d.category_id IS NULL
  ORDER BY 2;
$$;
