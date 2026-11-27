# Tests

| File | What it tests | Kind |
|---|---|---|
| `sql/test_03_cleanup.sql` | The migration: nothing lost, quarantine, normalisation, reconciliation, constraints refuse bad rows, indexes, sequences, category guard | SQL, 37 checks |
| `sql/test_04_place_order.sql` | `place_order`, `cancel_order`, `record_stock_movement`, the movement trigger, the append-only log, the application role | SQL, 49 checks |
| `sql/test_05_report.sql` | The Monday report recomputed independently for every person and month, ranking, the month window and its edges, merging, running total | SQL, 25 checks |
| `sql/test_06_rollup.sql` | Parent = own + children at every level, a 14-level chain, thresholds, the loop guard, speed | SQL, 15 checks |
| `sql/test_07_improvement.sql` | `stock_health` flags, rates, window edges and parameters; the drift check detects and clears drift | SQL, 15 checks |
| `extra_concurrency_test.py` | Mixed-product buyers, buy/cancel churn, simultaneous cancels | Python, needs `psycopg2` |
| `M03_Resources/race_test.py` | The given race test (not in this folder, never edited) | Python |

Each SQL test runs inside a transaction that is rolled back, so it changes nothing, and fails the run (exit code 3) if any assertion fails.
Expected counts (such as 159,384 orders, 533 duplicate people) are the M03 bundle's: a different data set will fail them on purpose.

## Run
```
export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
./tests/run_tests.sh                                              # SQL tests
RUN_CONCURRENCY=1 BUNDLE_DIR=/path/to/M03_Resources ./tests/run_tests.sh   # plus the concurrency tests
psql "$DATABASE_URL" -f tests/run_tests.sql                       # psql only (Windows-friendly)
```
Docker, with the project mounted at `/work`:
```
docker exec -e DATABASE_URL=postgresql://postgres:postgres@localhost:5432/kloudkart kloudkart-pg bash /work/tests/run_tests.sh
docker exec kloudkart-pg psql -U postgres -d kloudkart -f /work/tests/run_tests.sql
```
(Run the concurrency tests from your own machine, as before.)

`logs/test_sensitivity_check.log` shows the suite failing when the code is deliberately broken (report counting pending orders, `place_order` without the conditional update, `stock_health` counting cancelled orders), then passing again once restored.
