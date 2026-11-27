-- _end.sql — shared test harness (finish): prints the results, then fails the run (exit code 3) if any assertion failed.
SELECT n, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM chk ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM chk;
DO $$ DECLARE f integer; BEGIN
  SELECT count(*) INTO f FROM chk WHERE NOT ok;
  IF f > 0 THEN RAISE EXCEPTION '% assertion(s) failed', f; END IF;
END $$;
ROLLBACK;
