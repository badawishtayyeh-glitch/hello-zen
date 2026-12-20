-- =============================================================================
-- Migration: create the organization tables (Phase 1, step 1)
-- =============================================================================
-- Creates the four tables that describe how a restaurant group is organized:
--
--   customers        one paying account (restaurant group)
--   legal_entities   registered companies owned by a customer (optional)
--   brands           restaurant concepts, each owned by one customer
--   branches         physical locations, each belonging to one brand
--
-- Spec: docs/phase-1/platform-foundation-spec.md
--
-- SECURITY STATE AFTER THIS MIGRATION: LOCKED.
--   * Row Level Security is ON for all four tables and there are NO policies
--     yet, so no logged-in user and no anonymous visitor can read or write
--     any row through the API. Only server-side admin access can.
--   * Access rules ("you may see a branch if you hold an assignment on it")
--     need the roles and assignments tables, which arrive in the next
--     migration together with the policies and their tests.
--
-- Data-integrity rules enforced by the database itself:
--   1. A brand can only link to a legal entity of the SAME customer.
--   2. A branch's customer_id always equals its brand's customer_id.
--   3. customer_id can never be changed after a row is created
--      (no moving brands/branches between customers in Phase 1).
--   4. Every name needs at least one language (English or Arabic).
--   5. Rows are archived (archived_at), not deleted: deleting a customer,
--      legal entity or brand that still has rows below it is refused.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Shared helper functions
-- -----------------------------------------------------------------------------

-- Keeps updated_at current on every UPDATE.
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

comment on function public.set_updated_at() is
  'Trigger helper: sets updated_at to the current time on every update.';

-- Refuses any change to customer_id after a row exists (spec: moving a brand
-- or branch to another customer is not allowed in Phase 1).
create or replace function public.prevent_customer_id_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.customer_id is distinct from old.customer_id then
    raise exception 'customer_id cannot be changed on table %', tg_table_name
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

comment on function public.prevent_customer_id_change() is
  'Trigger helper: blocks moving a row to another customer.';

-- Validates an IANA time zone name such as 'Asia/Amman'.
create or replace function public.is_valid_time_zone(tz text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from pg_catalog.pg_timezone_names where name = tz);
$$;

comment on function public.is_valid_time_zone(text) is
  'True when the text is a time zone name the database knows, e.g. Asia/Amman.';

-- -----------------------------------------------------------------------------
-- customers: one paying account (restaurant group)
-- -----------------------------------------------------------------------------
create table public.customers (
  id                    uuid primary key default gen_random_uuid(),
  name_en               text,
  name_ar               text,
  status                text not null default 'trial'
                          check (status in ('trial', 'active', 'suspended')),
  default_country       char(2) not null default 'JO'
                          check (default_country ~ '^[A-Z]{2}$'),   -- ISO 3166-1, e.g. JO
  default_currency      char(3) not null default 'JOD'
                          check (default_currency ~ '^[A-Z]{3}$'),  -- ISO 4217, e.g. JOD
  -- Decision Q6: Platform Support Admins may view this customer's data only
  -- until this moment. NULL means no support window is open.
  support_access_until  timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at           timestamptz,

  constraint customers_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  )
);

comment on table public.customers is
  'One paying customer account (restaurant group). Top of the tenant hierarchy.';
comment on column public.customers.support_access_until is
  'Support window set by the customer Owner/Admin (decision Q6). NULL = closed.';
comment on column public.customers.archived_at is
  'Soft delete: set instead of deleting the row.';

create trigger customers_set_updated_at
  before update on public.customers
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- legal_entities: a registered company owned by a customer (decision Q8)
-- -----------------------------------------------------------------------------
create table public.legal_entities (
  id                    uuid primary key default gen_random_uuid(),
  customer_id           uuid not null references public.customers (id) on delete restrict,
  name_en               text,
  name_ar               text,
  registration_number   text,
  tax_number            text,
  country               char(2) not null default 'JO'
                          check (country ~ '^[A-Z]{2}$'),
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at           timestamptz,

  constraint legal_entities_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  -- Lets brands point at (legal entity, customer) together, see rule 1.
  constraint legal_entities_id_customer_key unique (id, customer_id)
);

create index legal_entities_customer_id_idx on public.legal_entities (customer_id);

comment on table public.legal_entities is
  'A registered company owned by a customer. A customer can have none, one or many.';

create trigger legal_entities_set_updated_at
  before update on public.legal_entities
  for each row execute function public.set_updated_at();

create trigger legal_entities_lock_customer
  before update of customer_id on public.legal_entities
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- brands: a restaurant concept, owned by exactly one customer
-- -----------------------------------------------------------------------------
create table public.brands (
  id                    uuid primary key default gen_random_uuid(),
  customer_id           uuid not null references public.customers (id) on delete restrict,
  legal_entity_id       uuid,
  name_en               text,
  name_ar               text,
  logo_url              text,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at           timestamptz,

  constraint brands_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  -- Rule 1: the legal entity must belong to the SAME customer. Because both
  -- columns are checked together, pointing at another customer's legal entity
  -- fails. When legal_entity_id is NULL the check is skipped (it is optional).
  constraint brands_legal_entity_same_customer_fkey
    foreign key (legal_entity_id, customer_id)
    references public.legal_entities (id, customer_id) on delete restrict,
  -- Lets branches point at (brand, customer) together, see rule 2.
  constraint brands_id_customer_key unique (id, customer_id)
);

create index brands_customer_id_idx on public.brands (customer_id);
create index brands_legal_entity_id_idx on public.brands (legal_entity_id);

comment on table public.brands is
  'A restaurant brand/concept. Belongs to one customer; optionally linked to one of that customer''s legal entities.';

create trigger brands_set_updated_at
  before update on public.brands
  for each row execute function public.set_updated_at();

create trigger brands_lock_customer
  before update of customer_id on public.brands
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- branches: one physical location, belonging to one brand
-- -----------------------------------------------------------------------------
create table public.branches (
  id                    uuid primary key default gen_random_uuid(),
  brand_id              uuid not null,
  -- Copied from the brand so access rules stay simple and fast. Rule 2 below
  -- guarantees the copy can never disagree with the brand.
  customer_id           uuid not null references public.customers (id) on delete restrict,
  name_en               text,
  name_ar               text,
  address_en            text,
  address_ar            text,
  country               char(2) not null default 'JO'
                          check (country ~ '^[A-Z]{2}$'),
  city                  text,
  time_zone             text not null default 'Asia/Amman'
                          check (public.is_valid_time_zone(time_zone)),
  currency              char(3) not null default 'JOD'
                          check (currency ~ '^[A-Z]{3}$'),
  phone                 text,
  email                 text,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at           timestamptz,

  constraint branches_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  -- Rule 2: (brand_id, customer_id) must match a real brand row, so a branch
  -- can never claim a different customer than its brand.
  constraint branches_brand_same_customer_fkey
    foreign key (brand_id, customer_id)
    references public.brands (id, customer_id) on delete restrict
);

create index branches_brand_id_idx on public.branches (brand_id);
create index branches_customer_id_idx on public.branches (customer_id);

comment on table public.branches is
  'One physical location. Belongs to one brand; customer_id is a checked copy of the brand''s customer.';

create trigger branches_set_updated_at
  before update on public.branches
  for each row execute function public.set_updated_at();

create trigger branches_lock_customer
  before update of customer_id on public.branches
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- Row Level Security: ON everywhere, no policies yet  ->  nobody can use the
-- tables through the API until the next migration adds reviewed rules.
-- -----------------------------------------------------------------------------
alter table public.customers      enable row level security;
alter table public.legal_entities enable row level security;
alter table public.brands         enable row level security;
alter table public.branches       enable row level security;

-- The project has "automatic API access" OFF, so these tables are not exposed
-- to the browser roles. We also revoke explicitly, so the locked state does
-- not depend on that dashboard setting. The next migration grants exactly
-- what each policy needs.
revoke all on table public.customers, public.legal_entities, public.brands, public.branches
  from anon, authenticated;

-- Trigger helpers are internal; browser roles never call them directly.
revoke execute on function public.set_updated_at()             from public, anon, authenticated;
revoke execute on function public.prevent_customer_id_change() from public, anon, authenticated;
