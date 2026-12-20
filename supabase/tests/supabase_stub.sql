-- Minimal stand-in for the parts of Supabase this repo's migrations rely on,
-- so migrations can be tested on a plain, throwaway Postgres.
-- NEVER run this against the real Supabase project (it already has these).
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text);
-- Same logic as Supabase's real auth.uid() / auth.jwt(): read the login
-- token that the API puts into these settings for each request.
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim', true), ''),
    nullif(current_setting('request.jwt.claims', true), '')
  )::jsonb
$$;
create function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
-- Supabase's default: browser roles may use the public schema, but tables are
-- only reachable if granted (project has "automatic API access" off).
grant usage on schema public to anon, authenticated, service_role;
