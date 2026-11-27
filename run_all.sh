#!/usr/bin/env bash
# run_all.sh — build the whole Kloud Kart solution from a fresh load, then check it.
#   export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
#   export BUNDLE_DIR=/path/to/M03_Resources      # folder holding schema.sql, load.sql, data/, race_test.py
#   ./run_all.sh            # build + verify
#   RUN_RACE=1 ./run_all.sh # ...and run race_test.py (needs psycopg2 and max_connections >= 450)
set -euo pipefail
HERE0="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE0/config.env" ] && { set -a; . "$HERE0/config.env"; set +a; }   # optional settings file
: "${DATABASE_URL:?set DATABASE_URL}"; : "${BUNDLE_DIR:?set BUNDLE_DIR to the folder holding schema.sql}"
HERE="$(cd "$(dirname "$0")" && pwd)"
P="psql $DATABASE_URL -X -v ON_ERROR_STOP=1 -q"
step() { printf '\n== %s\n' "$1"; }

step "fresh load of the bundle (schema.sql, load.sql)"
( cd "$BUNDLE_DIR" && $P -f schema.sql 2>&1 | grep -v NOTICE || true; cd "$BUNDLE_DIR" && $P -f load.sql )
step "02 audit (read-only evidence for docs/diagnosis.md)"; $P -f "$HERE/sql/02_audit_queries.sql" >/dev/null
for f in 03_cleanup_and_constraints 04_place_order 05_report 06_category_rollup 07_improvement; do
  step "$f"; $P -f "$HERE/sql/$f.sql" 2>&1 | grep -v NOTICE || true
done
step "99 verify"; psql "$DATABASE_URL" -X -P pager=off -q -f "$HERE/sql/99_verify.sql" 2>&1 | grep -E "FAIL|passed|failed|^ +[0-9]+ +\|" | tail -4
if [ "${RUN_RACE:-0}" = "1" ]; then step "race_test.py (unmodified)"; python3 "$BUNDLE_DIR/race_test.py"; fi
echo; echo "done."
