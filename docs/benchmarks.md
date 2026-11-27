# Benchmarks — before / after (all numbers measured unless marked "estimate")

**Environment:** PostgreSQL 16, one virtual CPU, 4 GB RAM, `shared_buffers = 256MB`, `max_connections = 700`. The data is the M03 bundle (159,384 orders, 40,420 customers). A one-CPU box is a harsh place to run 400 simultaneous connections, so the contention figures below are a floor, not a ceiling.
Every command is in `run_all.sh` or `sql/`; timings are psql `\timing`, warm cache, best of repeated runs.

## 1. Overselling (`race_test.py`, run unmodified)

| Version | Test 1: two buyers, last unit (25 rounds) | Test 2: 400 buyers, 50 units | Test 3 / 4 |
|---|---|---|---|
| **A. "Check stock, then update"** inside the function | **25 of 25 rounds failed**: both buyers got the unit, stock ended at −1 | **400 sold of 50**, stock ended at **−350** | Test 3 passed (it checks stock before selling); Test 4 passed (12 of 12 logged). The race is only visible under contention. |
| **B. Trigger alone** that reads stock, then writes it | 24 to 25 of 25 rounds failed (two runs; stock −1) | **279 to 400 sold of 50** (varies run to run; two runs) | not run |
| **B + `CHECK (stock >= 0)`** as a backstop | 24 to 25 of 25 rounds failed (two runs): stock stayed safe, but the loser got the raw database error, not "out of stock" | 50 sold, 350 refused, **but with the raw constraint error as the message** | not run |
| **Built version** (`sql/04_place_order.sql`) | **25 of 25 rounds pass** | **exactly 50 sold, 350 told "out of stock", 0 errors** | pass / pass |

**A bug the test caught:** my first build of `place_order` failed the same way as version A (25 of 25 rounds, 400 sold of 50). In PL/pgSQL a `PERFORM` resets the `FOUND` flag, so my "no row was updated" check could never fire. The fix reads `ROW_COUNT` straight after the UPDATE. This is why the test is run against the real function and not just reasoned about.

**Repeatability:** the full test (all four tests) was run 30 times back to back on the finished build: **30 passed, 0 failed** (`docs/race_test_30_runs.log`). It also passes on a brand-new database built by `run_all.sh`.

**Latency under the 400-buyer burst** (server-side, includes waiting for the row lock, one CPU): median 1.5 s, 95th percentile 2.1 s, worst 2.2 s. The 5.5 s wall clock the test prints is mostly opening 400 connections on one CPU: the same wall clock appeared with the broken versions.

**Hot-row throughput** (`pgbench`, 10 s, every buyer on the same product, 1,000,000 units in stock):

| Concurrent buyers | Orders per second | Average wait | Failed |
|---|---|---|---|
| 50 | 595 | 84 ms | 0 |
| 400 | 123 | 3.3 s | 0 |

The brief's flash sale is about 40 orders per second. After 6,935 orders in these runs the books still balanced (`v_stock_drift` empty, sale movements = orders). The drop at 400 is 400 processes sharing one CPU, not the lock: the lock holds one row for a fraction of a millisecond.

## 2. Monday report

The original report was not supplied, so the "before" is my reconstruction: one subquery per figure per customer, no indexes, as on the raw load. Components measured on a sample and scaled up are marked estimate.

| State | Time | Notes |
|---|---|---|
| Naive query, raw schema, **all customers** | **did not finish in 120 s** (stopped) | measured |
| ...ranking part alone, 200-customer sample: 1.02 s, so 5.1 ms per customer | **≈ 3.5 min** | estimate: 40,420 × 5.1 ms |
| ...running total done the naive way (a subquery per order), 768-order sample: 5.04 s, so 6.6 ms per order | **≈ 13.6 min** for all 124,199 completed/shipped orders | estimate |
| Naive query + one index on `orders (customer_id, order_date)`, all customers | **1.35 s** | measured; the index alone is nearly the whole fix for this query shape |
| Set-based single pass on the raw schema, **no index**, all customers | **0.21 s** | measured (fewer columns than the final report) |
| **Final** `monday_report('2026-08-31')`: lifetime total, order count, 12 monthly columns, rank, last order date, duplicate customers merged, all 39,885 people | **0.29 to 0.31 s** | measured, 3 runs |
| `monday_top100()` | 0.29 s | measured |
| Running total for every order of every customer (`v_customer_running_total`) | 0.20 s | measured (124k rows) |
| Running total for one customer | 0.06 s | measured |

Reading: the bigger server Nana was quoted would not have been needed. The slowness came from scanning the whole orders table once per customer; either the index or the single-pass rewrite fixes it, and the final build has both. Index space for everything added: 38 MB.

## 3. Low-stock rollup by category

| Check | Result |
|---|---|
| `low_stock_rollup()` over 94 categories / 4,023 products | **1.8 to 2.8 ms** |
| Correctness: parent totals equal the sum of their children (e.g. Phones 395 = Feature Phones 63 + Accessories 265 + Smartphones 67) | pass (also asserted in `99_verify.sql`) |
| Depth: the hard-coded "four joins" version vs the recursive one, after adding a 5th level (Cases > Leather Cases) with one sold-out product | Electronics out-of-stock count: **hard-coded 182 (missed it), recursive 183** |
| A bad edit that would create a loop (Electronics under Cases) | refused with an error at write time |

## 4. Supporting queries
`stock_health()` (all 4,023 products, 28-day sales, days of cover, reorder quantity): 0.12 s. `v_stock_drift` (books-balance check over 282,000 movements): 0.06 s.

## 5. Whole build
`run_all.sh` from an empty database (load, audit, migration, all objects, 33 checks, race test): **30 s**, all checks pass.

## 6. Extra tests and saved logs
`tests/extra_concurrency_test.py` (does not touch `race_test.py`): mixed products with random quantities, buy/cancel churn, 20 simultaneous cancels of one order, and a books-balance check. **10 runs, 10 passed** (`logs/extra_tests_10_runs.log`).
Logs in `logs/`: `02_audit_output_on_raw_load.log` (audit on the untouched load), `03_migration_log.txt`, `99_verify_output.log`, `race_test_full_output_verbose.log`, `race_test_30_runs` (in `docs/`), `extra_tests_10_runs.log`, `baseline_variantA/B*.log` (the failing naive versions on the raw schema), `benchmarks_after_report_rollup.log`, `category_depth_demo.log`.
Not logged to a file: the naive-report samples, the `pgbench` runs and the 400-buyer latency percentiles; those figures in sections 1 and 2 come from console output only and are not in the log folder. Re-run to reproduce.
