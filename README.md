# Kloud Kart — Inventory & Order Management

A PostgreSQL solution for Kloud Kart's inventory and order-management challenges.

This project addresses four main problems:

- **Overselling:** Prevents two customers from buying the same remaining stock simultaneously.
- **Stock visibility:** Records stock movements and provides checks to identify discrepancies.
- **Slow reporting:** Replaces the slow Monday customer-spending report with reusable SQL reports.
- **Nested categories:** Calculates low-stock totals across category trees of any depth.

The solution also includes data-quality checks, a controlled cleanup process, concurrency tests, performance benchmarks, and an additional stock-health and reorder report.

## 1. Requirements

- PostgreSQL 14 or later
- `psql`
- Python 3
- `psycopg2-binary` for the concurrency tests
- Bash to run `run_all.sh`

Install the Python dependency:

```bash
pip install psycopg2-binary
```

The race test requires PostgreSQL `max_connections` to be at least **450**.

## 2. Run the project

Set the database connection and the location of the supplied resource bundle.

```bash
export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
export BUNDLE_DIR=/path/to/M03_Resources
```

Run the complete setup:

```bash
RUN_RACE=1 ./run_all.sh
```

On a fresh database, the full run takes approximately 30 seconds.

`run_all.sh` uses the SQL scripts to build the solution and can optionally run the supplied race test.

**Important:** Use a fresh, disposable database for the initial setup. The cleanup and migration scripts modify the database.

## 3. Project structure

| File or folder | Purpose |
|---|---|
| `run_all.sh` | Runs the project setup and optional race test. |
| `sql/01_baseline_naive.sql` | Demonstrates the original naive order-placement and reporting approaches. Run manually; it is not part of `run_all.sh`. |
| `sql/02_audit_queries.sql` | Read-only audit queries supporting the diagnosis (F1–F13 and N1–N2). |
| `sql/03_cleanup_and_constraints.sql` | Quarantines problematic records, normalises data, reconciles stock, and adds constraints, indexes and category-loop protection. |
| `sql/04_place_order.sql` | Implements safe order placement, cancellation, stock-movement recording, audit triggers and application-role permissions. |
| `sql/05_report.sql` | Creates the Monday customer-spending reports and supporting views. |
| `sql/06_category_rollup.sql` | Calculates low-stock totals across nested category trees without hard-coding their depth. |
| `sql/07_improvement.sql` | Adds the stock-health reorder report and stock-movement balance check. |
| `sql/99_verify.sql` | Runs 33 self-checks and rolls back its test changes. |
| `tests/` | Contains additional concurrency and performance tests. |
| `logs/` | Stores saved audit, migration, verification, race-test and benchmark outputs. |
| `docs/` | Contains the written project deliverables. |

### Additional test files

- `M03_Resources/race_test.py` — supplied concurrency test.
- `tests/extra_concurrency_test.py` — additional tests for mixed-product orders, cancellation, cancellation races and stock-movement balance.
- `tests/performance_test.sql` — measures report and category-rollup performance.

## 4. Main functions and usage

Run these examples after the SQL setup has completed.

### Place an order

```sql
SELECT * FROM place_order(100001, 5001, 2);
```

Attempts to place an order for customer `100001`, product `5001`, and quantity `2`.

The function returns the result, order ID and message. It refuses an order when the requested quantity is unavailable.

### Cancel an order

```sql
SELECT * FROM cancel_order(12345);
```

Cancels an eligible pending order and restores stock associated with its recorded sale movements.

### Record a stock movement

```sql
SELECT * FROM record_stock_movement(
    5001,
    10,
    'restock',
    'Supplier delivery'
);
```

Records an approved stock adjustment, such as a restock, return, correction or damage movement.

### Run the Monday reports

```sql
SELECT * FROM monday_top100('2026-08-31');

SELECT * FROM monday_report('2026-08-31');
```

The first returns the top 100 customer-spending results. The second returns the full customer report.

The supplied dataset ends on **31 August 2026**, so the examples use that date rather than the current date.

To see which calendar months the report columns represent:

```sql
SELECT * FROM monday_report_months('2026-08-31');
```

### Run the category low-stock report

```sql
SELECT path, out_total, low_total
FROM low_stock_rollup();
```

The report includes category totals rolled up through the category hierarchy. The default low-stock threshold is five units.

### Run the stock-health report

```sql
SELECT *
FROM stock_health('2026-08-31')
WHERE flag <> 'OK'
ORDER BY reorder_qty DESC;
```

Shows products requiring attention, including stock availability, outstanding commitments, days of cover and suggested reorder quantities.

### Check stock-movement balances

```sql
SELECT * FROM v_stock_drift;
```

An empty result means the recorded stock balances match the balances calculated from the movement history.

## 5. Testing and verification

The project includes several levels of testing.

| Test | What it checks |
|---|---|
| `sql/99_verify.sql` | Data integrity, report totals, category rollups, stock movements, permissions and order-function behaviour. |
| `M03_Resources/race_test.py` | Concurrent order placement and prevention of overselling. |
| `tests/extra_concurrency_test.py` | Additional order, cancellation and stock-balance scenarios. |
| `tests/performance_test.sql` | Execution time and query plans for the main reports. |

The supplied race test includes repeated attempts by two buyers to purchase the same remaining unit, as well as a larger test with 400 buyers competing for 50 units.

Saved test outputs are available in `logs/`.

## 6. Performance results

The recorded test results include:

| Operation | Recorded result |
|---|---:|
| Full Monday report | 39,885 rows in approximately 2.22 seconds |
| Top-100 Monday report | 100 rows in approximately 1.71 seconds |
| Recursive category rollup | 95 rows in approximately 3.6 milliseconds |
| 400 buyers competing for 50 units | 50 successful orders; 350 refused |

The original case describes the Monday report as taking approximately 40 minutes. That is the case-provided baseline, not a controlled benchmark performed under identical conditions.

See `docs/benchmarks.md` and the saved outputs in `logs/` for the supporting evidence.

## 7. Written deliverables

The `docs/` folder contains the project documentation:

- `diagnosis.md` — identifies the data, inventory and reporting problems and their business risks.
- `decisions.md` — explains the technical choices, alternatives considered and key assumptions.
- `benchmarks.md` — records performance measurements and test evidence.
- `client_memo.md` — summarises the findings, solution and recommended next steps for the client.
- `improvement.md` — explains the additional stock-health report and stock-movement balance check.

## 8. Known limitations

- Testing was performed in a single-CPU test environment, not on Kloud Kart's production server.
- The supplied dataset does not establish how the solution will perform under every production workload.
- The table owner can still delete inventory-log records. The application role cannot.
- The race-test fixtures require a sufficiently high PostgreSQL connection limit (`max_connections` of at least 450).
- Stock-health reorder estimates assume recent demand continues. They do not account for supplier lead times or confirmed delivery dates.
- Historical data-quality issues that could not be safely resolved are retained or quarantined rather than silently discarded.

## 9. Important assumptions

- The supplied extract ends on 31 August 2026.
- Completed and shipped orders are used for the Monday spending report.
- Customer records sharing a normalised email address are grouped for reporting.
- The stock-health report uses a configurable demand window and reorder coverage period.
- The category low-stock report uses a default threshold of five units.

See `docs/decisions.md` for the reasoning behind these assumptions and the other implementation decisions.