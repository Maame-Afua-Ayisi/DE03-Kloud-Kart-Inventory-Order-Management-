-- =============================================================================
-- Kloud Kart: 01_place_order.sql   (Stages 3 and 7: overselling + audit trail)
--
-- Run AFTER schema.sql and load.sql, as the database owner:
--     psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f 01_place_order.sql
-- Safe to re-run (objects are created IF NOT EXISTS / OR REPLACE / dropped first).
--
-- STATUS: written without access to a PostgreSQL server. NOT YET RUN.
--         Run race_test.py (unmodified) against it before trusting any of this.
--
-- BEFORE THE FLASH-SALE TEST (needs superuser + restart, not done by this file):
--     ALTER SYSTEM SET max_connections = 500;   -- race_test opens 400 at once;
--                                                -- the default of 100 will refuse most
--     (then restart PostgreSQL). Log this in the decisions file.
--
-- DECISIONS MADE HERE (copy into your decisions log, with rejected alternatives)
--  D1 Serialisation: one atomic UPDATE ... WHERE stock >= qty. The row lock makes
--     the second buyer wait, then re-check the WHERE against the new value and
--     get 0 rows. A trigger alone would still be check-then-act.
--  D2 Isolation: default READ COMMITTED. No serialization failures, so no retries.
--  D3 IDs: sequences starting above every existing id (orphan order_items already
--     use order ids up to 999,862; a lower start would silently adopt them).
--  D4 CHECK (stock >= 0) added NOT VALID: 14 existing rows are negative, so it
--     guards new writes only. Fix those rows separately, then VALIDATE.
--  D5 Refusals are logged (change_qty = 0, reason 'sale_rejected') and returned
--     as a status, not raised, so the log row survives. A raised error would roll
--     it back.
--  D6 inventory_log: UPDATE blocked, TRUNCATE blocked. DELETE is allowed but every
--     deleted row is copied to inventory_log_deleted first. Reason: race_test's
--     own cleanup DELETEs log rows, so a hard delete-block would stop the test.
--     Cost if wrong: a privileged user can still remove rows, but not without a trace.
--  D7 No foreign keys and no new indexes in this file. FKs would make the test's
--     cleanup scan order_items per deleted row; indexes belong to Stage 6 so the
--     before/after timings stay honest.
--  D8 Timestamps stored as UTC (Accra is UTC+0, columns have no time zone).
-- =============================================================================

-- ---------------------------------------------------------------- sequences (D3)
DO $$
BEGIN
  IF to_regclass('order_id_seq') IS NULL THEN
    IF greatest((SELECT max(order_id) FROM orders),
                (SELECT max(order_id) FROM order_items)) >= 1000000 THEN
      RAISE EXCEPTION 'existing order ids reach 1,000,000: choose a higher START for order_id_seq';
    END IF;
    CREATE SEQUENCE order_id_seq START 1000000;
  END IF;

  IF to_regclass('order_item_id_seq') IS NULL THEN
    IF (SELECT max(order_item_id) FROM order_items) >= 2000000 THEN
      RAISE EXCEPTION 'existing order_item ids reach 2,000,000: choose a higher START';
    END IF;
    CREATE SEQUENCE order_item_id_seq START 2000000;
  END IF;

  IF to_regclass('inventory_log_id_seq') IS NULL THEN
    IF (SELECT max(log_id) FROM inventory_log) >= 1000000 THEN
      RAISE EXCEPTION 'existing log ids reach 1,000,000: choose a higher START';
    END IF;
    CREATE SEQUENCE inventory_log_id_seq START 1000000;
  END IF;
END $$;

ALTER TABLE orders        ALTER COLUMN order_id      SET DEFAULT nextval('order_id_seq');
ALTER TABLE order_items   ALTER COLUMN order_item_id SET DEFAULT nextval('order_item_id_seq');
ALTER TABLE inventory_log ALTER COLUMN log_id        SET DEFAULT nextval('inventory_log_id_seq');
ALTER TABLE inventory_log ALTER COLUMN created_at    SET DEFAULT (now() AT TIME ZONE 'UTC');

-- ---------------------------------------------------------------- ledger columns
-- Nullable: historical rows have no before/after or order link.
ALTER TABLE inventory_log ADD COLUMN IF NOT EXISTS stock_before integer;
ALTER TABLE inventory_log ADD COLUMN IF NOT EXISTS stock_after  integer;
ALTER TABLE inventory_log ADD COLUMN IF NOT EXISTS order_id     integer;  -- no FK on purpose (D7)

-- ---------------------------------------------------------------- backstops (D4)
ALTER TABLE products DROP CONSTRAINT IF EXISTS products_stock_nonneg;
ALTER TABLE products ADD  CONSTRAINT products_stock_nonneg
    CHECK (stock_quantity >= 0) NOT VALID;

ALTER TABLE order_items DROP CONSTRAINT IF EXISTS order_items_qty_positive;
ALTER TABLE order_items ADD  CONSTRAINT order_items_qty_positive
    CHECK (quantity > 0) NOT VALID;

-- ---------------------------------------------------------------- audit guard (D6)
CREATE TABLE IF NOT EXISTS inventory_log_deleted (
    log_id        integer,
    product_id    integer,
    change_qty    integer,
    reason        text,
    created_at    timestamp,
    note          text,
    stock_before  integer,
    stock_after   integer,
    order_id      integer,
    deleted_at    timestamptz NOT NULL DEFAULT now(),
    deleted_by    text        NOT NULL DEFAULT current_user
);

CREATE OR REPLACE FUNCTION inventory_log_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'inventory_log is append-only: record a correction row instead of editing log_id %', OLD.log_id;
  ELSIF TG_OP = 'DELETE' THEN
    INSERT INTO inventory_log_deleted
           (log_id, product_id, change_qty, reason, created_at, note,
            stock_before, stock_after, order_id)
    VALUES (OLD.log_id, OLD.product_id, OLD.change_qty, OLD.reason, OLD.created_at, OLD.note,
            OLD.stock_before, OLD.stock_after, OLD.order_id);
    RETURN OLD;
  ELSE  -- TRUNCATE
    RAISE EXCEPTION 'inventory_log may not be truncated';
  END IF;
END $$;

DROP TRIGGER IF EXISTS inventory_log_no_update_delete ON inventory_log;
CREATE TRIGGER inventory_log_no_update_delete
    BEFORE UPDATE OR DELETE ON inventory_log
    FOR EACH ROW EXECUTE FUNCTION inventory_log_guard();

DROP TRIGGER IF EXISTS inventory_log_no_truncate ON inventory_log;
CREATE TRIGGER inventory_log_no_truncate
    BEFORE TRUNCATE ON inventory_log
    FOR EACH STATEMENT EXECUTE FUNCTION inventory_log_guard();

-- ---------------------------------------------------------------- place_order (D1, D2, D5)
CREATE OR REPLACE FUNCTION place_order(
    p_customer_id bigint,
    p_product_id  bigint,
    p_quantity    integer
) RETURNS TABLE (success boolean, order_id bigint, message text)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE
  v_price    numeric(12,2);
  v_after    integer;
  v_stock    integer;
  v_order_id bigint;
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RETURN QUERY SELECT false, NULL::bigint, 'Invalid quantity: must be at least 1'::text;
    RETURN;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM customers WHERE customer_id = p_customer_id) THEN
    RETURN QUERY SELECT false, NULL::bigint, 'Unknown customer'::text;
    RETURN;
  END IF;

  -- The only step that touches the contended row. Check and decrement are one
  -- statement. A second buyer blocks here until the first commits, then
  -- re-evaluates stock_quantity >= p_quantity against the NEW value.
  UPDATE products p
     SET stock_quantity = p.stock_quantity - p_quantity
   WHERE p.product_id = p_product_id
     AND p.stock_quantity >= p_quantity
  RETURNING p.price, p.stock_quantity INTO v_price, v_after;

  IF NOT FOUND THEN
    SELECT p.stock_quantity INTO v_stock FROM products p WHERE p.product_id = p_product_id;
    IF NOT FOUND THEN
      RETURN QUERY SELECT false, NULL::bigint, 'Unknown product'::text;
      RETURN;
    END IF;

    -- Log the refusal (D5). change_qty = 0 so it never disturbs stock = SUM(log).
    INSERT INTO inventory_log (product_id, change_qty, reason, note, stock_before, stock_after)
    VALUES (p_product_id, 0, 'sale_rejected',
            format('customer %s asked for %s, %s available', p_customer_id, p_quantity, v_stock),
            v_stock, v_stock);

    RETURN QUERY SELECT false, NULL::bigint,
      format('Out of stock: %s requested, %s available', p_quantity, v_stock)::text;
    RETURN;
  END IF;

  -- Short work after the lock is taken; everything below commits with the decrement.
  v_order_id := nextval('order_id_seq');

  INSERT INTO orders (order_id, customer_id, order_date, status, total_amount)
  VALUES (v_order_id, p_customer_id, now() AT TIME ZONE 'UTC', 'pending', v_price * p_quantity);

  INSERT INTO order_items (order_item_id, order_id, product_id, quantity, unit_price)
  VALUES (nextval('order_item_id_seq'), v_order_id, p_product_id, p_quantity, v_price);

  INSERT INTO inventory_log (product_id, change_qty, reason, stock_before, stock_after, order_id)
  VALUES (p_product_id, -p_quantity, 'sale', v_after + p_quantity, v_after, v_order_id);

  RETURN QUERY SELECT true, v_order_id, 'Order placed'::text;

EXCEPTION WHEN OTHERS THEN
  -- Anything unexpected rolls back this call's work and is reported as a failure
  -- that does NOT say "out of stock", so the caller can tell it from a sell-out.
  RETURN QUERY SELECT false, NULL::bigint,
    ('Order could not be placed (' || SQLSTATE || '): ' || SQLERRM)::text;
END $$;

-- ---------------------------------------------------------------- reconciliation
-- stock_quantity versus the sum of the ledger. Empty = books agree.
-- NOTE: the historical ledger includes corrections annotated "recount, not applied";
-- 39 of the 144 known mismatches are exactly those. Decide which side is true
-- (a physical count) before writing any correcting row.
CREATE OR REPLACE VIEW v_stock_reconciliation AS
SELECT p.product_id,
       p.product_name,
       p.stock_quantity,
       COALESCE(l.net, 0)                         AS ledger_net,
       p.stock_quantity - COALESCE(l.net, 0)      AS drift,
       (p.stock_quantity - COALESCE(l.net, 0)) * p.price AS drift_value_at_list_price
FROM products p
LEFT JOIN (SELECT product_id, sum(change_qty) AS net
           FROM inventory_log GROUP BY product_id) l USING (product_id)
WHERE p.stock_quantity <> COALESCE(l.net, 0);

-- Log rows pointing at products that do not exist (known: 120 'sale' rows).
CREATE OR REPLACE VIEW v_log_orphans AS
SELECT l.* FROM inventory_log l
LEFT JOIN products p USING (product_id)
WHERE p.product_id IS NULL;

-- ---------------------------------------------------------------- quick smoke test
-- Not part of the deliverable; run by hand, then DELETE the test rows via the
-- test's own cleanup or ignore (do not leave them in the report data):
--   SELECT * FROM place_order(100001, 5001, 1);      -- success
--   SELECT * FROM place_order(100001, 5001, 99999);  -- 'Out of stock: ...'
--   SELECT * FROM inventory_log ORDER BY log_id DESC LIMIT 3;
--   SELECT count(*) FROM v_stock_reconciliation;     -- expect 144 before any fix