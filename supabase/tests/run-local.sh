#!/usr/bin/env bash
# Runs every migration plus the tests on a brand-new, throwaway Postgres.
# Needs PostgreSQL 15+ installed locally (initdb, pg_ctl, psql on PATH or
# PG_BIN set). It never connects to Supabase.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
PG_BIN="${PG_BIN:-$(dirname "$(command -v initdb 2>/dev/null || ls /usr/lib/postgresql/*/bin/initdb | tail -1)")}"
tmp="$(mktemp -d)"
port="${PGTEST_PORT:-54329}"
trap '"$PG_BIN/pg_ctl" -D "$tmp/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
"$PG_BIN/initdb" -D "$tmp/data" -U postgres --auth=trust >/dev/null
"$PG_BIN/pg_ctl" -D "$tmp/data" -o "-p $port -k $tmp -c listen_addresses=''" -l "$tmp/log" -w start >/dev/null
psql=(psql -X -q -v ON_ERROR_STOP=1 -h "$tmp" -p "$port" -U postgres -d postgres)
"${psql[@]}" -f "$here/supabase_stub.sql"
for m in "$root"/supabase/migrations/*.sql; do
  echo "Applying $(basename "$m")"
  "${psql[@]}" -f "$m"
done
for t in "$here"/*_test.sql; do
  echo "Running $(basename "$t")"
  "${psql[@]}" -f "$t"
done
