-- _begin.sql — shared test harness (start). Every test file does:  \ir _begin.sql ... \ir _end.sql
-- Each assertion is one call:  SELECT pg_temp.t('what is being checked', <boolean>, 'detail');
-- Everything runs in one transaction that is rolled back, so tests never change your data.
\set ON_ERROR_STOP on
\pset pager off
BEGIN;
CREATE TEMP TABLE chk (n serial, name text, ok boolean, detail text);
CREATE FUNCTION pg_temp.t(p_name text, p_ok boolean, p_detail text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$ INSERT INTO chk (name, ok, detail) VALUES (p_name, coalesce(p_ok, false), p_detail) $$;
