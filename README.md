# Kloud Kart — Inventory & Order Management (M03)

## Run it
```
export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
export BUNDLE_DIR=/path/to/M03_Resources     # schema.sql, load.sql, data/, race_test.py
RUN_RACE=1 ./run_all.sh                      # about 30 s on a fresh database
```
Needs PostgreSQL 14+, `psql`, and for the race test `pip install psycopg2-binary` and `max_connections` of at least 450.

## Files
| File | Purpose |
|---|---|
| `sql/01_baseline_naive.sql` | The "before": naive `place_order` versions and the naive report. Run by hand only, not by `run_all.sh`. |
| `sql/02_audit_queries.sql` | Read-only evidence for the diagnosis (F1–F13, N1–N2). |
| `sql/03_cleanup_and_constraints.sql` | Quarantine, normalisation, reconciliation, foreign keys, checks, indexes, category-loop guard. One transaction. |
| `sql/04_place_order.sql` | `place_order`, `cancel_order`, `record_stock_movement`, the movement trigger, the app role. |
| `sql/05_report.sql` | `monday_report(as_of)`, `monday_top100(as_of)`, `v_customer_running_total`. |
| `sql/06_category_rollup.sql` | `low_stock_rollup(threshold)` over any tree depth. |
| `sql/07_improvement.sql` | `stock_health()` reorder list and `v_stock_drift` books-balance check. |
| `sql/99_verify.sql` | 33 self-checks, rolled back. |
| `tests/extra_concurrency_test.py` | Extra concurrency tests (mixed products, buy/cancel churn, cancel race, books balance). |
| `logs/` | Saved outputs: audit, migration, verify, race test, extra tests, baseline failures, benchmarks. |
| `docs/improvement.md` | The improvement beyond the brief: what it is, what it showed, what it is worth. |
| `docs/diagnosis.md` · `decisions.md` · `benchmarks.md` · `memo.md` | The four written deliverables. |

## Using it
```sql
SELECT * FROM place_order(100001, 5001, 2);                 -- success, order_id, message
SELECT * FROM monday_top100('2026-08-31');                  -- default as-of is today
SELECT * FROM monday_report_months('2026-08-31');           -- what m01..m12 mean
SELECT path, out_total, low_total FROM low_stock_rollup();
SELECT * FROM stock_health('2026-08-31') WHERE flag <> 'OK' ORDER BY reorder_qty DESC;
SELECT * FROM v_stock_drift;                                -- empty = books balance
```
The extract ends 2026-08-31, so the examples pass that date.

## Known limits
Tested on one CPU, not on Kloud Kart's server. The table owner can still delete log rows (the application role cannot). Race-test fixtures need `max_connections`; see `docs/decisions.md` section 1.
