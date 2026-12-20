-- Minimal stand-in for the parts of Supabase this repo's migrations rely on,
-- so migrations can be tested on a plain, throwaway Postgres.
-- NEVER run this against the real Supabase project (it already has these).
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
-- Supabase's default: browser roles may use the public schema, but tables are
-- only reachable if granted (project has "automatic API access" off).
grant usage on schema public to anon, authenticated, service_role;
