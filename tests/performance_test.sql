
-- performance_test.sql
-- Repeatable performance evidence for the Kloud Kart M03 solution.
--
-- Reporting date: 2026-08-31 (last normal date in the supplied data)
-- Original Monday report baseline: approximately 40 minutes.
-- Timings depend on the machine, PostgreSQL configuration and cache state.
--
-- Run from the project root using psql -f.
-- EXPLAIN ANALYZE executes each read-only query and reports actual timings.

\pset pager off
\timing on

\echo ''
\echo '=============================================='
\echo '1. FULL MONDAY CUSTOMER REPORT'
\echo 'Expected rows from current dataset: 39,885'
\echo '=============================================='

SELECT COUNT(*) AS full_report_rows
FROM monday_report('2026-08-31');

EXPLAIN (ANALYZE, BUFFERS, SUMMARY)
SELECT *
FROM monday_report('2026-08-31');


\echo ''
\echo '=============================================='
\echo '2. MONDAY TOP-100 REPORT'
\echo 'Expected rows from current dataset: 100'
\echo '=============================================='

SELECT COUNT(*) AS top100_rows
FROM monday_top100('2026-08-31');

EXPLAIN (ANALYZE, BUFFERS, SUMMARY)
SELECT *
FROM monday_top100('2026-08-31');


\echo ''
\echo '=============================================='
\echo '3. RECURSIVE LOW-STOCK CATEGORY ROLLUP'
\echo 'Expected rows from current dataset: 95'
\echo '=============================================='

SELECT COUNT(*) AS category_rollup_rows
FROM low_stock_rollup(5);

EXPLAIN (ANALYZE, BUFFERS, SUMMARY)
SELECT *
FROM low_stock_rollup(5);

\echo ''
\echo '=============================================='
\echo 'PERFORMANCE TESTS COMPLETED'
\echo 'Check Execution Time and Buffers in each plan.'
\echo '=============================================='
