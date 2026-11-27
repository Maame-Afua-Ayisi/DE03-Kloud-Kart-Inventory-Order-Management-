-- 04_place_order.sql — no overselling, and a trail for every stock movement.
-- Objects: trg_products_log_stock (every stock change is logged, from ANY path),
--          trg_log_append_only, place_order(), cancel_order(), record_stock_movement(),
--          role kloudkart_app (the application's restricted login role).
-- Depends on 03_cleanup_and_constraints.sql.

-- ------------------------------------------------------------------ the trail
-- Whatever changes products.stock_quantity — place_order, a script, someone in psql — leaves a movement row.
-- The caller can label the movement by setting kloudkart.reason / .note / .order_id for its own transaction;
-- an unlabelled change is logged as 'correction' with a note saying so, so it cannot be silent.
CREATE OR REPLACE FUNCTION trg_products_log_stock() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_reason text := nullif(current_setting('kloudkart.reason', true), '');
        v_note   text := nullif(current_setting('kloudkart.note', true), '');
        v_order  bigint := nullif(current_setting('kloudkart.order_id', true), '')::bigint;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF coalesce(NEW.stock_quantity, 0) <> 0 THEN
      INSERT INTO inventory_log (product_id, change_qty, reason, created_at, note)
      VALUES (NEW.product_id, NEW.stock_quantity, 'opening_balance', now(), 'product created with opening stock');
    END IF;
    RETURN NEW;
  END IF;
  INSERT INTO inventory_log (product_id, change_qty, reason, created_at, note, order_id)
  VALUES (NEW.product_id, NEW.stock_quantity - OLD.stock_quantity, coalesce(v_reason, 'correction'), now(),
          coalesce(v_note, CASE WHEN v_reason IS NULL THEN 'direct update of stock_quantity, no reason supplied' END), v_order);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS products_log_ins ON products;
DROP TRIGGER IF EXISTS products_log_upd ON products;
CREATE TRIGGER products_log_ins AFTER INSERT ON products FOR EACH ROW EXECUTE FUNCTION trg_products_log_stock();
CREATE TRIGGER products_log_upd AFTER UPDATE OF stock_quantity ON products FOR EACH ROW
  WHEN (OLD.stock_quantity IS DISTINCT FROM NEW.stock_quantity) EXECUTE FUNCTION trg_products_log_stock();

-- A log row is never edited: a mistake is fixed by adding a correcting movement.
CREATE OR REPLACE FUNCTION trg_log_append_only() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'inventory_log is append-only: add a correcting movement instead of editing row %', OLD.log_id; END $$;
DROP TRIGGER IF EXISTS log_append_only ON inventory_log;
CREATE TRIGGER log_append_only BEFORE UPDATE ON inventory_log FOR EACH ROW EXECUTE FUNCTION trg_log_append_only();
-- (DELETE is closed to the application role by privileges, below. It is deliberately NOT a trigger,
--  because race_test.py removes its own fixture rows from inventory_log with a plain DELETE.)

-- ------------------------------------------------------------------ place_order
-- The whole defence is ONE statement:   UPDATE ... SET stock = stock - q WHERE stock >= q
-- Postgres locks the row for that statement, so buyers for the same product queue up for microseconds;
-- when the lock is released the waiting buyer's WHERE is re-checked against the new stock, and fails cleanly.
-- No retry loop, no serialization failure, never below zero. Refused buyers never create an order.
CREATE OR REPLACE FUNCTION place_order(p_customer_id bigint, p_product_id bigint, p_quantity integer)
RETURNS TABLE (success boolean, order_id bigint, message text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
DECLARE v_order_id bigint; v_price numeric(12,2); v_left integer; v_rows integer;
BEGIN
  IF p_quantity IS NULL OR p_quantity < 1 THEN
    RETURN QUERY SELECT false, NULL::bigint, 'Invalid quantity: must be at least 1'; RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM customers WHERE customer_id = p_customer_id) THEN
    RETURN QUERY SELECT false, NULL::bigint, 'Unknown customer'; RETURN;
  END IF;

  v_order_id := nextval('orders_order_id_seq');
  PERFORM set_config('kloudkart.reason', 'sale', true);
  PERFORM set_config('kloudkart.order_id', v_order_id::text, true);
  PERFORM set_config('kloudkart.note', 'place_order', true);

  UPDATE products SET stock_quantity = stock_quantity - p_quantity
   WHERE product_id = p_product_id AND stock_quantity >= p_quantity
  RETURNING price INTO v_price;
  GET DIAGNOSTICS v_rows = ROW_COUNT;   -- read it NOW: PERFORM set_config() below would reset FOUND

  PERFORM set_config('kloudkart.reason', '', true);
  PERFORM set_config('kloudkart.order_id', '', true);
  PERFORM set_config('kloudkart.note', '', true);

  IF v_rows = 0 THEN
    SELECT stock_quantity INTO v_left FROM products WHERE product_id = p_product_id;
    IF NOT FOUND THEN RETURN QUERY SELECT false, NULL::bigint, 'Unknown product'; RETURN; END IF;
    RETURN QUERY SELECT false, NULL::bigint, format('Out of stock: only %s available', greatest(v_left, 0)); RETURN;
  END IF;

  INSERT INTO orders (order_id, customer_id, order_date, status, total_amount)
  VALUES (v_order_id, p_customer_id, now(), 'pending', v_price * p_quantity);
  INSERT INTO order_items (order_id, product_id, quantity, unit_price)
  VALUES (v_order_id, p_product_id, p_quantity, v_price);
  RETURN QUERY SELECT true, v_order_id, 'Order placed';
END $$;

-- ------------------------------------------------------------------ cancel_order
-- Needed because stock is now taken when the order is PLACED: a cancelled pending order must give it back.
-- It returns exactly what the log says was taken for that order. Legacy pending orders (placed before this
-- build) never took stock, so cancelling them gives nothing back.
CREATE OR REPLACE FUNCTION cancel_order(p_order_id bigint)
RETURNS TABLE (success boolean, message text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE r record; v_units integer := 0;
BEGIN
  UPDATE orders SET status = 'cancelled' WHERE order_id = p_order_id AND status = 'pending';
  IF NOT FOUND THEN RETURN QUERY SELECT false, 'Order not found or not pending: only pending orders can be cancelled'; RETURN; END IF;
  PERFORM set_config('kloudkart.reason', 'return', true);
  PERFORM set_config('kloudkart.order_id', p_order_id::text, true);
  PERFORM set_config('kloudkart.note', 'order cancelled before shipping', true);
  FOR r IN SELECT product_id, -sum(change_qty) AS taken FROM inventory_log
           WHERE order_id = p_order_id AND reason = 'sale' GROUP BY product_id ORDER BY product_id LOOP
    UPDATE products SET stock_quantity = stock_quantity + r.taken WHERE product_id = r.product_id;
    v_units := v_units + r.taken;
  END LOOP;
  PERFORM set_config('kloudkart.reason', '', true);
  PERFORM set_config('kloudkart.order_id', '', true);
  PERFORM set_config('kloudkart.note', '', true);
  RETURN QUERY SELECT true, CASE WHEN v_units > 0 THEN format('Cancelled; %s unit(s) returned to stock', v_units)
                                 ELSE 'Cancelled; no stock had been reserved for this legacy order' END;
END $$;

-- ------------------------------------------------------------------ record_stock_movement
-- The sanctioned way to restock, write off damage, or correct a count. A reason is mandatory, and for
-- corrections/damage so is a real note (136 of the 485 historical corrections had none).
CREATE OR REPLACE FUNCTION record_stock_movement(p_product_id bigint, p_change integer, p_reason text, p_note text DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_new integer; v_rows integer;
BEGIN
  IF p_reason NOT IN ('restock','return','correction','damage') THEN
    RAISE EXCEPTION 'reason must be one of restock, return, correction, damage (sales go through place_order)'; END IF;
  IF p_change = 0 THEN RAISE EXCEPTION 'change must not be zero'; END IF;
  IF p_reason IN ('correction','damage') AND length(trim(coalesce(p_note, ''))) < 5 THEN
    RAISE EXCEPTION 'a % needs a note explaining why (at least 5 characters)', p_reason; END IF;
  IF p_reason IN ('restock','return') AND p_change < 0 OR p_reason = 'damage' AND p_change > 0 THEN
    RAISE EXCEPTION 'sign of change does not fit reason %', p_reason; END IF;
  PERFORM set_config('kloudkart.reason', p_reason, true);
  PERFORM set_config('kloudkart.note', coalesce(p_note, ''), true);
  UPDATE products SET stock_quantity = stock_quantity + p_change WHERE product_id = p_product_id RETURNING stock_quantity INTO v_new;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM set_config('kloudkart.reason', '', true);
  PERFORM set_config('kloudkart.note', '', true);
  IF v_rows = 0 THEN RAISE EXCEPTION 'unknown product %', p_product_id; END IF;
  RETURN v_new;
END $$;

-- ------------------------------------------------------------------ the application's role
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'kloudkart_app') THEN CREATE ROLE kloudkart_app NOLOGIN; END IF; END $$;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM kloudkart_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO kloudkart_app;     -- read everything; write only through the functions
REVOKE ALL ON FUNCTION place_order(bigint, bigint, integer), cancel_order(bigint),
                       record_stock_movement(bigint, integer, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION place_order(bigint, bigint, integer), cancel_order(bigint),
                          record_stock_movement(bigint, integer, text, text) TO kloudkart_app;
