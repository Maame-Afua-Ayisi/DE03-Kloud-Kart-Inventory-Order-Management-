-- run_tests.sql — runs every SQL test file using only psql (works on Windows). Stops at the first failing file.
--   psql "postgresql://user:pass@localhost:5432/kloudkart" -f tests/run_tests.sql
\echo '== test_03_cleanup'
\ir sql/test_03_cleanup.sql
\echo '== test_04_place_order'
\ir sql/test_04_place_order.sql
\echo '== test_05_report'
\ir sql/test_05_report.sql
\echo '== test_06_rollup'
\ir sql/test_06_rollup.sql
\echo '== test_07_improvement'
\ir sql/test_07_improvement.sql
\echo 'all SQL test files passed'
