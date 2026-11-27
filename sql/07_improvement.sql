
-- 07_improvement.sql — the one improvement beyond the brief: a reorder list Nana can act on, and a
-- books-balance check an auditor can run. Objects: stock_health(), v_stock_drift, ix_orders_date.
--
-- Why this one: Nana's stock counts are the thing he stopped trusting, and the brief's "low stock" view only says
-- which categories are thin TODAY. This says which products will run out and when, how many units to buy, and
-- which ones are already promised to customers whose orders never took stock (legacy pending orders).
--
--   stock_health(as_of, window_days, cover_days, threshold)
--     units_per_day      = units on non-void orders in the last window_days / window_days (pending counts: it is demand)
--     days_of_cover      = current stock / units_per_day
--     unreserved_pending = units on pending orders up to as_of that never took stock
--     available          = stock - unreserved_pending
--     reorder_qty        = units needed to cover cover_days of sales from available stock,
--                          including any existing shortage against pending commitments
--     flag               = OVERSOLD < OUT < SHORT_FOR_PENDING < LOW < OK (worst applicable one)

CREATE INDEX IF NOT EXISTS ix_orders_date ON orders (order_date);

CREATE OR REPLACE FUNCTION stock_health(
    p_as_of date DEFAULT current_date,
    p_window_days integer DEFAULT 28,
    p_cover_days integer DEFAULT 30,
    p_threshold integer DEFAULT 5
)
RETURNS TABLE (
    product_id integer,
    product_name text,
    stock integer,
    units_per_day numeric,
    days_of_cover numeric,
    unreserved_pending bigint,
    available bigint,
    reorder_qty bigint,
    flag text
)
LANGUAGE sql STABLE AS $$
  WITH sold AS (
    SELECT i.product_id, sum(i.quantity) AS units
    FROM orders o
    JOIN order_items i ON i.order_id = o.order_id
    WHERE o.order_date >= p_as_of - (p_window_days - 1)
      AND o.order_date < p_as_of + 1
      AND o.status NOT IN ('cancelled', 'refunded')
    GROUP BY i.product_id
  ), pend AS (
    SELECT i.product_id, sum(i.quantity) AS units
    FROM orders o
    JOIN order_items i ON i.order_id = o.order_id
    WHERE o.status = 'pending'
      AND o.order_date < p_as_of + 1
      AND NOT EXISTS (
        SELECT 1
        FROM inventory_log l
        WHERE l.order_id = o.order_id
          AND l.reason = 'sale'
      )
    GROUP BY i.product_id
  ), calc AS (
    SELECT
        p.product_id,
        p.product_name,
        p.stock_quantity AS stock,
        round(coalesce(s.units, 0)::numeric / p_window_days, 3) AS rate,
        coalesce(pe.units, 0) AS pend
    FROM products p
    LEFT JOIN sold s USING (product_id)
    LEFT JOIN pend pe USING (product_id)
  )
  SELECT
      c.product_id,
      c.product_name,
      c.stock,
      c.rate,
      CASE
          WHEN c.rate > 0 THEN round(greatest(c.stock, 0) / c.rate, 1)
      END,
      c.pend,
      c.stock - c.pend,
      greatest(
          0,
          ceil(c.rate * p_cover_days) - (c.stock - c.pend)
      )::bigint,
      CASE
          WHEN c.stock < 0 THEN 'OVERSOLD'
          WHEN c.stock = 0 THEN 'OUT'
          WHEN c.stock - c.pend < 0 THEN 'SHORT_FOR_PENDING'
          WHEN c.stock <= p_threshold
               OR (c.rate > 0 AND c.stock / c.rate < 14) THEN 'LOW'
          ELSE 'OK'
      END
  FROM calc c;
$$;

-- The books-balance check: stock_quantity must equal the sum of that product's movements.
-- Returns NO ROWS when it does.

CREATE OR REPLACE VIEW v_stock_drift AS
SELECT
    p.product_id,
    p.product_name,
    p.stock_quantity,
    coalesce(sum(l.change_qty), 0) AS logged_total,
    p.stock_quantity - coalesce(sum(l.change_qty), 0) AS drift
FROM products p
LEFT JOIN inventory_log l ON l.product_id = p.product_id
GROUP BY p.product_id, p.product_name, p.stock_quantity
HAVING p.stock_quantity <> coalesce(sum(l.change_qty), 0);
