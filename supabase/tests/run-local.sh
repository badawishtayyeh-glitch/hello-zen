#!/usr/bin/env bash
# Runs every migration plus the tests on a brand-new, throwaway Postgres.
# Needs PostgreSQL 15+ installed locally (initdb, pg_ctl, psql on PATH or
# PG_BIN set). It never connects to Supabase.
# Each *_test.sql file gets its own fresh copy of the migrated database.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
PG_BIN="${PG_BIN:-$(dirname "$(command -v initdb 2>/dev/null || ls /usr/lib/postgresql/*/bin/initdb | tail -1)")}"
tmp="$(mktemp -d)"
port="${PGTEST_PORT:-54329}"
trap '"$PG_BIN/pg_ctl" -D "$tmp/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
"$PG_BIN/initdb" -D "$tmp/data" -U postgres --auth=trust >/dev/null
"$PG_BIN/pg_ctl" -D "$tmp/data" -o "-p $port -k $tmp -c listen_addresses=''" -l "$tmp/log" -w start >/dev/null
psql=(psql -X -q -v ON_ERROR_STOP=1 -h "$tmp" -p "$port" -U postgres)
"${psql[@]}" -d postgres -c "create database migrated"
"${psql[@]}" -d migrated -f "$here/supabase_stub.sql"
for m in "$root"/supabase/migrations/*.sql; do
  echo "Applying $(basename "$m")"
  "${psql[@]}" -d migrated -f "$m"
done
"${psql[@]}" -d postgres -c "alter database migrated is_template true"
for t in "$here"/*_test.sql; do
  echo "Running $(basename "$t")"
  PGOPTIONS="-c client_min_messages=warning" "${psql[@]}" -d postgres -c "drop database if exists test_run" -c "create database test_run template migrated"
  "${psql[@]}" -d test_run -f "$t"
done
echo "Running the sample data (load twice, check, remove)"
"${psql[@]}" -d postgres -c "drop database if exists test_run" -c "create database test_run template migrated"
sample="$root/supabase/sample-data"
"${psql[@]}" -d test_run -f "$sample/load.sql" >/dev/null
"${psql[@]}" -d test_run -f "$sample/load.sql" >/dev/null
checked="$("${psql[@]}" -At -d test_run -f "$sample/check.sql")"
echo "$checked"
if [ -z "$checked" ] || grep -q WRONG <<<"$checked"; then echo "FAIL: sample data"; exit 1; fi
"${psql[@]}" -d test_run -f "$sample/remove.sql" >/dev/null
left="$("${psql[@]}" -At -d test_run -c "select (select count(*) from customers) + (select count(*) from auth.users) + (select count(*) from orders) + (select count(*) from audit_log)")"
if [ "$left" != 0 ]; then echo "FAIL: remove.sql left $left rows"; exit 1; fi
