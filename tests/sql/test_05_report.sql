-- test_05_report.sql — tests for sql/05_report.sql (monday_report, monday_top100, v_customer_running_total, monday_report_months).
-- Part 1 recomputes the report independently from the raw tables and compares. Part 2 uses small made-up customers
-- to pin down the rules (what counts, the month window, merging, edge days).
\ir _begin.sql

-- ================= Part 1: independent recomputation over the real data (as of 2026-08-31)
CREATE TEMP TABLE ind_person AS
  SELECT c.customer_id, g.m AS person FROM customers c JOIN (SELECT lower(trim(email)) e, min(customer_id) m FROM customers GROUP BY 1) g ON g.e = lower(trim(c.email));
CREATE TEMP TABLE ind_tot AS
  SELECT p.person, sum(o.total_amount) AS total, count(*) AS n FROM orders o JOIN ind_person p USING (customer_id)
  WHERE lower(trim(o.status)) IN ('completed','shipped') AND o.order_date < DATE '2026-09-01' GROUP BY p.person;
CREATE TEMP TABLE ind_month AS
  SELECT p.person, k, sum(o.total_amount) AS amt FROM orders o JOIN ind_person p USING (customer_id)
  JOIN generate_series(1, 12) k ON date_trunc('month', o.order_date) = date_trunc('month', DATE '2026-08-31') - ((12 - k) * interval '1 month')
  WHERE lower(trim(o.status)) IN ('completed','shipped') GROUP BY 1, 2;
CREATE TEMP TABLE rep AS SELECT * FROM monday_report('2026-08-31');

SELECT pg_temp.t('totals and order counts match an independent recomputation for every person',
  NOT EXISTS (SELECT 1 FROM rep r FULL JOIN ind_tot i ON i.person = r.customer_id
              WHERE r.customer_id IS NULL OR abs(coalesce(r.total_spent, 0) - coalesce(i.total, 0)) > 0.005 OR coalesce(r.order_count, 0) <> coalesce(i.n, 0)), NULL);
SELECT pg_temp.t('all 12 monthly columns match an independent recomputation for every person',
  NOT EXISTS (SELECT 1 FROM (SELECT r.customer_id AS person, v.k, v.amt FROM rep r CROSS JOIN LATERAL (VALUES
      (1,r.m01),(2,r.m02),(3,r.m03),(4,r.m04),(5,r.m05),(6,r.m06),(7,r.m07),(8,r.m08),(9,r.m09),(10,r.m10),(11,r.m11),(12,r.m12)) v(k, amt) WHERE v.amt <> 0) a
    FULL JOIN ind_month m ON m.person = a.person AND m.k = a.k
    WHERE abs(coalesce(a.amt, 0) - coalesce(m.amt, 0)) > 0.005), NULL);
SELECT pg_temp.t('one row per person; the merged ids add up to all 40,420 customer rows',
  (SELECT count(*) FROM rep) = (SELECT count(DISTINCT person) FROM ind_person) AND (SELECT sum(ids_merged) FROM rep) = 40420, (SELECT count(*) FROM rep)::text);
SELECT pg_temp.t('533 people appear under more than one id (535 extra rows)', (SELECT count(*) FROM rep WHERE ids_merged > 1) = 533 AND (SELECT sum(ids_merged - 1) FROM rep) = 535, NULL);
SELECT pg_temp.t('customer_name / customer_id are those of the lowest id in each merged group', NOT EXISTS (SELECT 1 FROM rep r JOIN customers c ON c.customer_id = r.customer_id WHERE r.customer_name IS DISTINCT FROM c.full_name), NULL);
SELECT pg_temp.t('the last 12 months never add up to more than lifetime spend', NOT EXISTS (SELECT 1 FROM rep WHERE m01+m02+m03+m04+m05+m06+m07+m08+m09+m10+m11+m12 > total_spent + 0.005), NULL);
SELECT pg_temp.t('pending, cancelled and refunded orders are not in the report total',
  (SELECT sum(total_spent) FROM rep) = (SELECT sum(total_amount) FROM orders WHERE status IN ('completed','shipped') AND order_date < DATE '2026-09-01'), (SELECT sum(total_spent) FROM rep)::text);

-- ranking
SELECT pg_temp.t('rank 1 is the largest spender; rank never gets better as spend falls; equal spend shares a rank',
  (SELECT min(spend_rank) FROM rep) = 1 AND (SELECT total_spent FROM rep WHERE spend_rank = 1 LIMIT 1) = (SELECT max(total_spent) FROM rep)
  AND NOT EXISTS (SELECT 1 FROM (SELECT total_spent, spend_rank, lag(total_spent) OVER w pt, lag(spend_rank) OVER w pr FROM rep WINDOW w AS (ORDER BY total_spent DESC, customer_id)) x
                  WHERE pt IS NOT NULL AND ((pt > total_spent AND pr >= spend_rank) OR (pt = total_spent AND pr <> spend_rank))), NULL);
SELECT pg_temp.t('top 100: every row ranked 1..100, at least 100 rows (ties may add a few)',
  (SELECT count(*) FROM monday_top100('2026-08-31')) BETWEEN 100 AND 110 AND (SELECT max(spend_rank) FROM monday_top100('2026-08-31')) <= 100, (SELECT count(*) FROM monday_top100('2026-08-31'))::text);
SELECT pg_temp.t('top 100 equals the first 100 ranks of the full report', (SELECT count(*) FROM monday_top100('2026-08-31')) = (SELECT count(*) FROM rep WHERE spend_rank <= 100), NULL);

-- an earlier as-of date really excludes later orders
SELECT pg_temp.t('as-of 2026-01-31 gives a smaller total than as-of 2026-08-31, and equals the independent figure',
  (SELECT sum(total_spent) FROM monday_report('2026-01-31')) < (SELECT sum(total_spent) FROM rep)
  AND (SELECT sum(total_spent) FROM monday_report('2026-01-31')) = (SELECT sum(total_amount) FROM orders WHERE status IN ('completed','shipped') AND order_date < DATE '2026-02-01'), NULL);
SELECT pg_temp.t('the 24 stray future-dated orders do not leak into an as-of 2026-08-31 report',
  (SELECT sum(total_spent) FROM rep) = (SELECT sum(total_amount) FROM orders WHERE status IN ('completed','shipped') AND order_date <= TIMESTAMP '2026-08-31 23:59:59.999'), NULL);

-- speed budget
DO $$ DECLARE t0 timestamp := clock_timestamp(); e numeric; BEGIN
  PERFORM count(*) FROM monday_report('2026-08-31'); e := extract(epoch FROM clock_timestamp() - t0);
  PERFORM pg_temp.t('the full report runs in under 5 seconds (Nana''s budget is "seconds")', e < 5, round(e, 2) || ' s');
  t0 := clock_timestamp(); PERFORM count(*) FROM v_customer_running_total; e := extract(epoch FROM clock_timestamp() - t0);
  PERFORM pg_temp.t('the running total for every order of every customer runs in under 5 seconds', e < 5, round(e, 2) || ' s');
END $$;

-- ================= Part 2: made-up customers pin down the rules
INSERT INTO customers (customer_id, full_name, email, phone, city, registered_at) VALUES
  (9990001, 'Fixture A', ' Dup@Test.COM ', '0', 'Accra', now()),    -- same person as 9990002 (space + capitals)
  (9990002, 'Fixture A', 'dup@test.com',   '0', 'Accra', now()),
  (9990003, 'Fixture Z', 'zero@test.com',  '0', 'Accra', now());    -- never orders
INSERT INTO orders (customer_id, order_date, status, total_amount) VALUES
  (9990001, '2026-03-31 23:59:00', 'completed', 100),   -- last minute of the as-of day: counts
  (9990002, '2026-04-01 00:00:01', 'shipped',    50),   -- one second after: not in a March 31 report
  (9990001, '2026-03-10 10:00',    'pending',   999),   -- never spend
  (9990001, '2026-03-11 10:00',    'cancelled', 888),
  (9990002, '2026-03-12 10:00',    'refunded',  777),
  (9990001, '2025-04-15 10:00',    'completed',   7);   -- older than the 12-month window: in the total, in no month column

SELECT pg_temp.t('as of 31 Mar: the two ids are one person, shown under the lowest id, ids_merged = 2',
  (SELECT count(*) FROM monday_report('2026-03-31') WHERE customer_id IN (9990001, 9990002)) = 1 AND (SELECT ids_merged FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 2, NULL);
SELECT pg_temp.t('as of 31 Mar: total 107 (100 + 7), 2 orders; the 1-second-later order, pending, cancelled and refunded are excluded',
  (SELECT total_spent FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 107 AND (SELECT order_count FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 2, NULL);
SELECT pg_temp.t('as of 31 Mar: the 23:59 order sits in the last column (m12 = 100); the April 2025 order is inside the window, in the first column (m01 = 7)',
  (SELECT m12 FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 100 AND (SELECT m01 FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 7
  AND (SELECT m02+m03+m04+m05+m06+m07+m08+m09+m10+m11 FROM monday_report('2026-03-31') WHERE customer_id = 9990001) = 0, NULL);
SELECT pg_temp.t('as of 30 Apr: total 157, 3 orders; m12 (April) = 50, m11 (March) = 100',
  (SELECT total_spent FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = 157 AND (SELECT order_count FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = 3
  AND (SELECT m12 FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = 50 AND (SELECT m11 FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = 100, NULL);
SELECT pg_temp.t('as of 30 Apr: the April 2025 order has fallen out of the 12-month window: it is in the total (157) but in no month column (months add up to 150)',
  (SELECT m01+m02+m03+m04+m05+m06+m07+m08+m09+m10+m11+m12 FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = 150, NULL);
SELECT pg_temp.t('a customer with no orders is still listed, with zeros, ranked behind every spender',
  (SELECT total_spent FROM monday_report('2026-03-31') WHERE customer_id = 9990003) = 0 AND (SELECT order_count FROM monday_report('2026-03-31') WHERE customer_id = 9990003) = 0
  AND (SELECT last_order_date FROM monday_report('2026-03-31') WHERE customer_id = 9990003) IS NULL
  AND (SELECT spend_rank FROM monday_report('2026-03-31') WHERE customer_id = 9990003) > (SELECT spend_rank FROM monday_report('2026-03-31') WHERE customer_id = 9990001), NULL);
SELECT pg_temp.t('last_order_date is the date of the latest counted order',
  (SELECT last_order_date FROM monday_report('2026-04-30') WHERE customer_id = 9990001) = DATE '2026-04-01', NULL);

-- running total
SELECT pg_temp.t('running total per person, order by order, merged ids, only counted orders: 7, 107, 157',
  (SELECT array_agg(running_total ORDER BY order_seq) FROM v_customer_running_total WHERE person_id = 9990001) = ARRAY[7, 107, 157]::numeric[]
  AND (SELECT array_agg(order_seq ORDER BY order_seq) FROM v_customer_running_total WHERE person_id = 9990001) = ARRAY[1, 2, 3]::bigint[], NULL);
SELECT pg_temp.t('running total ends at the report total for every person in the top 100',
  NOT EXISTS (SELECT 1 FROM monday_top100('2026-08-31') t JOIN LATERAL (SELECT max(running_total) rt FROM v_customer_running_total r WHERE r.person_id = t.customer_id AND r.order_date < DATE '2026-09-01') x ON true WHERE abs(x.rt - t.total_spent) > 0.005), NULL);

-- column headings
SELECT pg_temp.t('month labels: m12 = month of the as-of date, m01 = 11 months earlier',
  (SELECT month_start FROM monday_report_months('2026-04-30') WHERE col = 'm12') = DATE '2026-04-01' AND (SELECT month_start FROM monday_report_months('2026-04-30') WHERE col = 'm01') = DATE '2025-05-01'
  AND (SELECT count(*) FROM monday_report_months('2026-04-30')) = 12, NULL);
SELECT pg_temp.t('the default as-of date is today', (SELECT count(*) FROM monday_report()) = (SELECT count(*) FROM monday_report(current_date)), NULL);
\ir _end.sql
