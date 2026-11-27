-- 05_report.sql — Adwoa's Monday customer-spending report, built to run in seconds.
-- Objects: v_customer_identity, v_customer_running_total, monday_report(as_of), monday_top100(as_of),
--          monday_report_months(as_of).
-- Depends on 03 (indexes ix_orders_valid_*).
--
-- Decisions (full reasoning in docs/decisions.md):
--   * "Spend" = orders whose status is completed or shipped. Pending, cancelled and refunded are NOT spend.
--   * Amount = orders.total_amount (what the customer was charged), not the sum of the lines
--     (lines carry duplicates and 300 missing/zero prices).
--   * One person = all customer rows sharing the same trimmed, lower-cased email (533 groups). Their spend is added up
--     under the lowest customer_id of the group. ids_merged shows how many rows were combined.
--   * The 12 monthly columns are calendar months ending with the month of as_of: m12 = month of as_of, m01 = 11 months earlier.
--   * total_spent / order_count are lifetime up to the end of as_of; the rank is by total_spent (ties share a rank).
--   * as_of defaults to today. The extract ends on 2026-08-31, so on this data run it as monday_report('2026-08-31').

-- ------------------------------------------------------------------ who is the same person
CREATE OR REPLACE VIEW v_customer_identity AS
SELECT customer_id, min(customer_id) OVER (PARTITION BY lower(trim(email))) AS person_id
FROM customers;

-- ------------------------------------------------------------------ the running total
-- Per person, order by order: running_total is the cumulative spend after that order.
CREATE OR REPLACE VIEW v_customer_running_total AS
SELECT i.person_id, o.customer_id, o.order_id, o.order_date, o.total_amount AS amount,
       row_number() OVER w AS order_seq,
       sum(o.total_amount) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total
FROM orders o JOIN v_customer_identity i ON i.customer_id = o.customer_id
WHERE o.status IN ('completed', 'shipped')
WINDOW w AS (PARTITION BY i.person_id ORDER BY o.order_date, o.order_id);

-- ------------------------------------------------------------------ the report
CREATE OR REPLACE FUNCTION monday_report(p_as_of date DEFAULT current_date)
RETURNS TABLE (spend_rank bigint, customer_id integer, customer_name text, ids_merged integer,
               total_spent numeric, order_count bigint,
               m01 numeric, m02 numeric, m03 numeric, m04 numeric, m05 numeric, m06 numeric,
               m07 numeric, m08 numeric, m09 numeric, m10 numeric, m11 numeric, m12 numeric,
               last_order_date date)
LANGUAGE sql STABLE AS $$
  WITH base AS (                          -- one pass over the valid orders, with the month position pre-computed
    SELECT i.person_id, o.order_date, o.total_amount,
           (extract(year FROM o.order_date)::int * 12 + extract(month FROM o.order_date)::int)
         - (extract(year FROM p_as_of)::int * 12 + extract(month FROM p_as_of)::int) + 11 AS mi
    FROM orders o JOIN v_customer_identity i ON i.customer_id = o.customer_id
    WHERE o.status IN ('completed', 'shipped') AND o.order_date < p_as_of + 1
  ), agg AS (
    SELECT person_id, sum(total_amount) AS total_spent, count(*) AS order_count, max(order_date)::date AS last_order,
           sum(total_amount) FILTER (WHERE mi = 0)  AS m01, sum(total_amount) FILTER (WHERE mi = 1)  AS m02,
           sum(total_amount) FILTER (WHERE mi = 2)  AS m03, sum(total_amount) FILTER (WHERE mi = 3)  AS m04,
           sum(total_amount) FILTER (WHERE mi = 4)  AS m05, sum(total_amount) FILTER (WHERE mi = 5)  AS m06,
           sum(total_amount) FILTER (WHERE mi = 6)  AS m07, sum(total_amount) FILTER (WHERE mi = 7)  AS m08,
           sum(total_amount) FILTER (WHERE mi = 8)  AS m09, sum(total_amount) FILTER (WHERE mi = 9)  AS m10,
           sum(total_amount) FILTER (WHERE mi = 10) AS m11, sum(total_amount) FILTER (WHERE mi = 11) AS m12
    FROM base GROUP BY person_id
  ), people AS (
    SELECT person_id, count(*)::int AS ids FROM v_customer_identity GROUP BY person_id
  )
  SELECT rank() OVER (ORDER BY coalesce(a.total_spent, 0) DESC)::bigint,
         c.customer_id, c.full_name, p.ids,
         coalesce(a.total_spent, 0), coalesce(a.order_count, 0),
         coalesce(a.m01, 0), coalesce(a.m02, 0), coalesce(a.m03, 0), coalesce(a.m04, 0), coalesce(a.m05, 0), coalesce(a.m06, 0),
         coalesce(a.m07, 0), coalesce(a.m08, 0), coalesce(a.m09, 0), coalesce(a.m10, 0), coalesce(a.m11, 0), coalesce(a.m12, 0),
         a.last_order
  FROM people p JOIN customers c ON c.customer_id = p.person_id LEFT JOIN agg a ON a.person_id = p.person_id
  ORDER BY 1, c.customer_id;
$$;

-- the top-100 page of the same report
CREATE OR REPLACE FUNCTION monday_top100(p_as_of date DEFAULT current_date)
RETURNS TABLE (spend_rank bigint, customer_id integer, customer_name text, ids_merged integer,
               total_spent numeric, order_count bigint,
               m01 numeric, m02 numeric, m03 numeric, m04 numeric, m05 numeric, m06 numeric,
               m07 numeric, m08 numeric, m09 numeric, m10 numeric, m11 numeric, m12 numeric,
               last_order_date date)
LANGUAGE sql STABLE AS $$ SELECT * FROM monday_report(p_as_of) WHERE spend_rank <= 100; $$;

-- the column headings for m01..m12
CREATE OR REPLACE FUNCTION monday_report_months(p_as_of date DEFAULT current_date)
RETURNS TABLE (col text, month_start date) LANGUAGE sql STABLE AS $$
  SELECT 'm' || lpad(n::text, 2, '0'), (date_trunc('month', p_as_of) - ((12 - n) * interval '1 month'))::date
  FROM generate_series(1, 12) n ORDER BY n;
$$;
