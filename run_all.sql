-- run_all.sql — runs the whole build in order, using only psql (works on Windows, Mac and Linux).
--
--   cd <folder containing this file>
--   psql "postgresql://user:pass@localhost:5432/kloudkart" -v bundle="/path/to/M03_Resources" -v here="$(pwd)" -f run_all.sql
--   (Windows PowerShell:  -v here="$PWD".Path   — or just type the full folder paths)
--
-- bundle = folder holding schema.sql, load.sql and data/      here = folder holding this file and sql/
\set ON_ERROR_STOP on
\if :{?bundle} \else \echo 'ERROR: pass -v bundle=/path/to/M03_Resources' \quit \endif
\if :{?here}   \else \echo 'ERROR: pass -v here=/path/to/this/folder'      \quit \endif

\echo '== fresh load (schema.sql, load.sql)'
\cd :bundle
\i schema.sql
\i load.sql
\cd :here

\echo '== 02 audit (read-only; prints the evidence behind docs/diagnosis.md)'
\i sql/02_audit_queries.sql
\echo '== 03 cleanup and constraints'
\i sql/03_cleanup_and_constraints.sql
\echo '== 04 place_order and the trail'
\i sql/04_place_order.sql
\echo '== 05 Monday report'
\i sql/05_report.sql
\echo '== 06 category rollup'
\i sql/06_category_rollup.sql
\echo '== 07 improvement'
\i sql/07_improvement.sql
\echo '== 99 verify (expect 33 PASS, 0 FAIL)'
\i sql/99_verify.sql
\echo 'done. Now run the race test:  python <bundle>/race_test.py'
