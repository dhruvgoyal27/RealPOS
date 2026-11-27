#!/usr/bin/env bash
# Database tests. Needs a PostgreSQL 14+ server and a superuser connection (set PGHOST/PGUSER/PGPASSWORD as usual).
# Builds a throw-away database, loads a small stand-in for Supabase login, the real schema, then the tests.
# Prints only the "... OK" lines and any failure.
set -u
DB=realpos_test; here="$(cd "$(dirname "$0")" && pwd)"
psql -q -d postgres -c "drop database if exists $DB" -c "create database $DB" || exit 1
rc=0
for f in "$here/00_supabase_stub.sql" "$here/../../supabase/schema.sql" "$here"/test_*.sql; do
  out=$(PGOPTIONS='-c client_min_messages=warning' psql -q -t -A -d "$DB" -f "$f" 2>&1)
  echo "$out" | grep -E "OK|ASSERT|ERROR|FATAL" | sed "s#^#[$(basename "$f")] #"
  echo "$out" | grep -qE "ASSERT|ERROR|FATAL" && rc=1
done
[ $rc -eq 0 ] && echo "ALL DATABASE TESTS PASSED" || echo "SOME DATABASE TESTS FAILED"
exit $rc
