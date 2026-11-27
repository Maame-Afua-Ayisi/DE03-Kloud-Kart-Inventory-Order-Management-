#!/usr/bin/env bash
# run_tests.sh — runs every SQL test file, then the two Python concurrency tests (optional), and prints a summary.
#   export DATABASE_URL=postgresql://user:pass@localhost:5432/kloudkart
#   ./tests/run_tests.sh                 # SQL tests only
#   RUN_CONCURRENCY=1 BUNDLE_DIR=/path/to/M03_Resources ./tests/run_tests.sh   # + race_test.py and extra_concurrency_test.py
# The database must already be built (run_all.sh / run_all.sql). SQL tests roll back and change nothing.
set -uo pipefail
: "${DATABASE_URL:?set DATABASE_URL}"
HERE="$(cd "$(dirname "$0")" && pwd)"
pass=0; fail=0; failed_names=()
for f in "$HERE"/sql/test_*.sql; do
  name=$(basename "$f")
  out=$(cd "$HERE/sql" && psql "$DATABASE_URL" -X -q -f "$name" 2>&1); rc=$?
  counts=$(echo "$out" | grep -A2 "passed | failed" | tail -1 | tr -d ' ')
  if [ $rc -eq 0 ]; then printf 'PASS  %-28s %s\n' "$name" "$counts"; pass=$((pass+1))
  else printf 'FAIL  %-28s %s\n' "$name" "$counts"; echo "$out" | grep -E "FAIL|ERROR" | head -8 | sed 's/^/        /'; fail=$((fail+1)); failed_names+=("$name"); fi
done
if [ "${RUN_CONCURRENCY:-0}" = "1" ]; then
  : "${BUNDLE_DIR:?set BUNDLE_DIR for the concurrency tests}"
  for t in "$BUNDLE_DIR/race_test.py" "$HERE/extra_concurrency_test.py"; do
    if python3 "$t" > /tmp/conc.$$ 2>&1; then printf 'PASS  %s\n' "$(basename "$t")"; pass=$((pass+1))
    else printf 'FAIL  %s\n' "$(basename "$t")"; tail -8 /tmp/conc.$$ | sed 's/^/        /'; fail=$((fail+1)); fi
  done; rm -f /tmp/conc.$$
fi
echo; echo "test files passed: $pass   failed: $fail"
[ $fail -eq 0 ]
