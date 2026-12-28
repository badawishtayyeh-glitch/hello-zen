-- Minimal stand-in for the parts of Supabase this repo's migrations rely on,
-- so migrations can be tested on a plain, throwaway Postgres.
-- NEVER run this against the real Supabase project (it already has these).
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text,
  -- only sample-data/load.sql fills these
  instance_id uuid, aud text, role text, encrypted_password text, email_confirmed_at timestamptz, raw_app_meta_data jsonb, raw_user_meta_data jsonb,
  created_at timestamptz, updated_at timestamptz, confirmation_token text, recovery_token text, email_change text, email_change_token_new text);
create table auth.identities (id uuid primary key default gen_random_uuid(), provider_id text not null, user_id uuid not null references auth.users (id) on delete cascade,
  identity_data jsonb not null, provider text not null, last_sign_in_at timestamptz, created_at timestamptz, updated_at timestamptz, unique (provider_id, provider));
create schema extensions;
create extension pgcrypto schema extensions;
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
-- Storage (file uploads): just the two tables the photo rules use. In real
-- Supabase these tables exist already, with row security switched on and
-- access given to the browser roles; the rules decide the rest.
create schema storage;
create table storage.buckets (
  id text primary key, name text not null, public boolean default false,
  file_size_limit bigint, allowed_mime_types text[], created_at timestamptz default now()
);
create table storage.objects (
  id uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets (id), name text, owner uuid default auth.uid(),
  created_at timestamptz default now(), metadata jsonb
);
alter table storage.objects enable row level security;
alter table storage.buckets enable row level security;
grant usage on schema storage to anon, authenticated, service_role;
grant all on storage.objects, storage.buckets to anon, authenticated, service_role;

-- Storage says which operation is running; policies ask with this function.
create function storage.allow_only_operation(expected_operation text) returns boolean
language sql stable as $$
  select coalesce(regexp_replace(current_setting('storage.operation', true), '^storage\.', '')
                  = regexp_replace(nullif(expected_operation, ''), '^storage\.', ''), false);
$$;

-- Supabase Realtime announces changes of the tables in this publication.
create publication supabase_realtime;

-- The Vault. The real one encrypts; this one only has the same shape.
create schema vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, description text, secret text not null);
create view vault.decrypted_secrets as select id, name, description, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(new_secret text, new_name text default null, new_description text default '') returns uuid language sql as $$
  insert into vault.secrets (secret, name, description) values (new_secret, new_name, new_description) returning id;
$$;
create function vault.update_secret(secret_id uuid, new_secret text default null) returns void language sql as $$
  update vault.secrets set secret = coalesce(new_secret, secret) where id = secret_id;
$$;
