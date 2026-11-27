#!/usr/bin/env python3
"""
extra_concurrency_test.py — additional tests beyond race_test.py (which is left untouched).
    export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
    python tests/extra_concurrency_test.py

Test 5  Mixed products: 150 buyers, 5 products, random quantities. Per product: stock never negative,
        stock = start - units sold, orders = successes, sale movements = units sold.
Test 6  Buy/cancel churn: 60 buyers on one product, every second buyer cancels. Books must balance.
Test 7  Cancel race: 20 simultaneous cancel_order calls on one pending order: exactly one wins, stock restored once.
Test 8  Books balance: after everything above, stock = sum(movements) for every fixture product.
Fixtures are named 'EXTRA TEST FIXTURE ...' and removed afterwards.
"""
import os, random, sys, threading
import psycopg2

DSN = os.environ.get("DATABASE_URL")
PREFIX = "EXTRA TEST FIXTURE"
FAILS = []

def conn(): 
    c = psycopg2.connect(DSN); c.autocommit = True; return c

def q(sql, args=None, one=False):
    with conn() as c, c.cursor() as cur:
        cur.execute(sql, args)
        if cur.description is None: return None
        return cur.fetchone() if one else cur.fetchall()

def fire(fn, n):
    barrier = threading.Barrier(n); out = [None] * n
    def run(i):
        try:
            c = conn(); cur = c.cursor(); barrier.wait(timeout=60)
            out[i] = fn(i, cur); c.close()
        except Exception as e:
            out[i] = ("ERROR", f"{type(e).__name__}: {e}")
    ts = [threading.Thread(target=run, args=(i,), daemon=True) for i in range(n)]
    [t.start() for t in ts]; [t.join(timeout=120) for t in ts]
    return out

def check(cond, msg):
    print(("  ok    " if cond else "  FAIL  ") + msg)
    if not cond: FAILS.append(msg)

def fixture(pid, stock, label):
    q("DELETE FROM products WHERE product_id=%s", (pid,))
    q("INSERT INTO products (product_id, product_name, category_id, price, stock_quantity, created_at) "
      "VALUES (%s,%s,NULL,10.00,%s,now())", (pid, f"{PREFIX} {label}", stock))

def cleanup():
    pids = [r[0] for r in q(f"SELECT product_id FROM products WHERE product_name LIKE '{PREFIX}%%'")]
    if not pids: return
    with conn() as c, c.cursor() as cur:
        cur.execute("BEGIN")
        cur.execute("SELECT DISTINCT order_id FROM order_items WHERE product_id = ANY(%s)", (pids,))
        oids = [r[0] for r in cur.fetchall()]
        cur.execute("DELETE FROM order_items WHERE product_id = ANY(%s)", (pids,))
        if oids:
            cur.execute("DELETE FROM order_items WHERE order_id = ANY(%s)", (oids,))
            cur.execute("DELETE FROM orders WHERE order_id = ANY(%s)", (oids,))
        cur.execute("DELETE FROM inventory_log WHERE product_id = ANY(%s)", (pids,))
        cur.execute("DELETE FROM products WHERE product_id = ANY(%s)", (pids,))
        cur.execute("COMMIT")

def main():
    if not DSN: print("DATABASE_URL not set"); return 2
    cust = q("SELECT min(customer_id) FROM customers", one=True)[0]
    base = q("SELECT coalesce(max(product_id),0)+5000 FROM products", one=True)[0]
    cleanup()
    try:
        print("\nTest 5 — mixed products, random quantities")
        pids = [base + i for i in range(5)]; start = 20
        for p in pids: fixture(p, start, "T5")
        random.seed(7)
        plan = [(random.choice(pids), random.randint(1, 3)) for _ in range(150)]
        res = fire(lambda i, cur: (cur.execute("SELECT success, order_id, message FROM place_order(%s,%s,%s)", (cust, *plan[i])), cur.fetchone())[1], 150)
        errs = [r for r in res if r and r[0] == "ERROR"]
        check(not errs, f"no unhandled errors ({len(errs)})")
        for p in pids:
            sold = sum(plan[i][1] for i, r in enumerate(res) if r and r[0] is True and plan[i][0] == p)
            wins = sum(1 for i, r in enumerate(res) if r and r[0] is True and plan[i][0] == p)
            stock = q("SELECT stock_quantity FROM products WHERE product_id=%s", (p,), one=True)[0]
            orders = q("SELECT count(DISTINCT order_id) FROM order_items WHERE product_id=%s", (p,), one=True)[0]
            logged = q("SELECT coalesce(-sum(change_qty),0) FROM inventory_log WHERE product_id=%s AND reason='sale'", (p,), one=True)[0]
            check(stock >= 0 and stock == start - sold, f"product {p}: stock {stock} = {start} - {sold} sold, never negative")
            check(orders == wins and logged == sold, f"product {p}: {orders} orders = {wins} successes, {logged} units logged = {sold} sold")
        bad = [r for i, r in enumerate(res) if r and r[0] is False and "out of stock" not in (r[2] or "").lower()]
        check(not bad, "every refusal says 'out of stock'")

        print("\nTest 6 — buy / cancel churn on one product")
        p6 = base + 10; fixture(p6, 10, "T6")
        def churn(i, cur):
            cur.execute("SELECT success, order_id, message FROM place_order(%s,%s,1)", (cust, p6)); r = cur.fetchone()
            if r[0] and i % 2 == 0:
                cur.execute("SELECT success FROM cancel_order(%s)", (r[1],)); return ("cancelled", cur.fetchone()[0])
            return ("bought" if r[0] else "refused", r[0])
        res = fire(churn, 60)
        errs = [r for r in res if r and r[0] == "ERROR"]
        check(not errs, f"no unhandled errors ({len(errs)})")
        kept = sum(1 for r in res if r and r[0] == "bought")
        stock = q("SELECT stock_quantity FROM products WHERE product_id=%s", (p6,), one=True)[0]
        net = q("SELECT sum(change_qty) FROM inventory_log WHERE product_id=%s", (p6,), one=True)[0]
        check(stock >= 0 and net == stock, f"stock {stock} equals sum of movements {net}, never negative")
        check(stock == 10 - kept, f"stock {stock} = 10 - {kept} orders that were kept")

        print("\nTest 7 — 20 simultaneous cancels of one order")
        p7 = base + 11; fixture(p7, 5, "T7")
        r = q("SELECT order_id FROM place_order(%s,%s,2)", (cust, p7), one=True); oid = r[0]
        res = fire(lambda i, cur: (cur.execute("SELECT success FROM cancel_order(%s)", (oid,)), cur.fetchone()[0])[1], 20)
        stock = q("SELECT stock_quantity FROM products WHERE product_id=%s", (p7,), one=True)[0]
        check(sum(1 for x in res if x is True) == 1, f"exactly one cancel succeeded ({sum(1 for x in res if x is True)})")
        check(stock == 5, f"stock restored once: {stock} (expected 5)")

        print("\nTest 8 — books balance on every fixture product")
        drift = q(f"SELECT count(*) FROM v_stock_drift WHERE product_name LIKE '{PREFIX}%%'", one=True)[0]
        check(drift == 0, f"{drift} fixture products drifting")
    finally:
        cleanup()
    print("\n" + "=" * 60)
    if FAILS: print(f"FAILED — {len(FAILS)} problem(s)"); return 1
    print("PASSED"); return 0

if __name__ == "__main__": sys.exit(main())
