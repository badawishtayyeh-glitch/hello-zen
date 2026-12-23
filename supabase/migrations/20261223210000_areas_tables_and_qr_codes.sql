-- =============================================================================
-- Migration: areas, tables and table QR codes (Phase 3, step 1)
-- =============================================================================
-- Adds what a branch needs before guests can order from a table:
--
--   dining_areas    a part of the branch, such as Terrace or Family Section
--   dining_tables   one table guests sit at, with a name and seats
--   table_qr_codes  the random code printed on a table's card, now or before
--
-- And the six Phase 3 permissions, linked to the existing roles, so the next
-- steps (stations, hours, service charge and tax) only add tables.
--
-- Spec: docs/phase-3/restaurant-setup-spec.md
--
-- NOT in this step (later PRs):
--   * Kitchen stations, opening hours, the QR ordering switch, rates.
--   * Screens and printable cards.
--   * Looking a table up from a scanned code. Guests are not signed in, so
--     that public door is built and reviewed with ordering in Phase 4.
--     Nothing in this file can be reached without signing in.
--
-- Who may do what (spec "Who can do what", decision 1):
--   * See areas and tables ('setup.view'): every role, inside its own place.
--   * Change them ('tables.manage'): Owner, Administrator, the Brand Manager
--     of that brand and the Branch Manager of that branch.
--   * Read the QR codes themselves: only people with 'tables.manage'.
--   * A suspended customer is read-only (Phase 1 rule, inside has_permission).
--     Its managers cannot open or print QR codes until it is reactivated.
--
-- Data rules enforced by the database itself:
--   1. An area, its tables and their codes all belong to ONE branch.
--   2. Two active tables of one branch cannot share a name ("T4" = "t4").
--      Another branch, or an archived table, can have the same name.
--   3. An area cannot be archived while it has active tables, and an active
--      table cannot be in an archived area.
--   4. Every table gets a code by itself and always has exactly one current
--      code. Renaming or moving a table does not touch it.
--   5. Only replace_table_qr_code() can change a code. The old one is kept,
--      marked as replaced, so it can never be handed out again.
--   6. Rows are archived, not deleted.
--   7. The audit log says that a code was replaced, never what the code is.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Phase 3 permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('setup.view',         'See tables, stations, hours and rates within your scope'),
  ('tables.manage',      'Create and edit areas and tables, print and replace QR codes'),
  ('stations.manage',    'Create and edit kitchen stations and routing rules'),
  ('hours.manage',       'Edit opening hours, special days and last order time'),
  ('qr_ordering.manage', 'Turn QR ordering on, pause and resume it'),
  ('charges.manage',     'Set service charge and tax rates');

-- Everyone may look, inside their own place.
insert into public.role_permissions (role_id, permission_id)
select r, 'setup.view'
from unnest(array[
  'platform_super_admin', 'platform_support_admin',
  'customer_owner', 'customer_admin', 'customer_group_manager', 'customer_authorized_person',
  'brand_manager', 'brand_supervisor',
  'branch_manager', 'cashier', 'waiter', 'kitchen_staff']) as r;

-- Decision 1: Branch Manager and above set up the branch.
insert into public.role_permissions (role_id, permission_id)
select r, p
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin',
                  'brand_manager', 'branch_manager']) as r
cross join unnest(array['tables.manage', 'stations.manage', 'hours.manage', 'qr_ordering.manage']) as p;

-- Decision 2: only the Owner and Administrators change rates.
insert into public.role_permissions (role_id, permission_id)
select r, 'charges.manage'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin']) as r;

-- -----------------------------------------------------------------------------
-- 2. dining_areas
-- -----------------------------------------------------------------------------
create table public.dining_areas (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  name_en      text check (length(name_en) <= 100),
  name_ar      text check (length(name_ar) <= 100),
  sort_order   int not null default 0,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at  timestamptz,

  constraint dining_areas_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint dining_areas_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  -- Lets tables point at (area, branch) together, see rule 1.
  constraint dining_areas_id_branch_key unique (id, branch_id)
);

create index dining_areas_branch_id_idx on public.dining_areas (branch_id, sort_order);
create index dining_areas_customer_id_idx on public.dining_areas (customer_id);

comment on table public.dining_areas is
  'A part of a branch where guests sit, e.g. Terrace or Family Section.';

-- -----------------------------------------------------------------------------
-- 3. dining_tables
-- -----------------------------------------------------------------------------
create table public.dining_tables (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  area_id      uuid not null,
  -- Short, the same in both languages, such as "12" or "T4".
  name         text not null check (length(btrim(name)) between 1 and 20),
  seats        int not null check (seats between 1 and 100),
  -- false = out of use for now, e.g. broken.
  is_in_use    boolean not null default true,
  sort_order   int not null default 0,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at  timestamptz,

  constraint dining_tables_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  -- Rule 1: the area must be in the same branch.
  constraint dining_tables_area_same_branch_fkey
    foreign key (area_id, branch_id) references public.dining_areas (id, branch_id) on delete restrict,
  constraint dining_tables_id_place_key unique (id, branch_id, brand_id, customer_id)
);

-- Rule 2.
create unique index dining_tables_name_once_per_branch
  on public.dining_tables (branch_id, lower(btrim(name))) where archived_at is null;
create index dining_tables_area_id_idx on public.dining_tables (area_id, sort_order);
create index dining_tables_customer_id_idx on public.dining_tables (customer_id);

comment on table public.dining_tables is
  'One table guests can sit at. Archived, never deleted, so old orders still show where they were served.';

-- -----------------------------------------------------------------------------
-- 4. table_qr_codes
-- -----------------------------------------------------------------------------
create table public.table_qr_codes (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  table_id     uuid not null,
  -- 32 random characters from the database's secure random generator. Says
  -- nothing about the table or the branch, and cannot be guessed.
  code         text not null unique default replace(gen_random_uuid()::text, '-', '')
                 check (code ~ '^[0-9a-f]{32}$'),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  replaced_at  timestamptz,           -- empty = the current code
  replaced_by  uuid references auth.users (id) on delete set null,

  constraint table_qr_codes_table_fkey
    foreign key (table_id, branch_id, brand_id, customer_id)
    references public.dining_tables (id, branch_id, brand_id, customer_id) on delete restrict
);

-- Rule 4: at most one current code per table.
create unique index table_qr_codes_one_current
  on public.table_qr_codes (table_id) where replaced_at is null;
create index table_qr_codes_table_id_idx on public.table_qr_codes (table_id);
create index table_qr_codes_branch_id_idx on public.table_qr_codes (branch_id);
create index table_qr_codes_customer_id_idx on public.table_qr_codes (customer_id);

comment on table public.table_qr_codes is
  'The random code on a table''s printed card. Replaced codes are kept but no longer count.';

-- -----------------------------------------------------------------------------
-- 5. Standard triggers: updated_at and locked customer_id
-- -----------------------------------------------------------------------------
create trigger dining_areas_set_updated_at before update on public.dining_areas
  for each row execute function public.set_updated_at();
create trigger dining_tables_set_updated_at before update on public.dining_tables
  for each row execute function public.set_updated_at();
create trigger table_qr_codes_set_updated_at before update on public.table_qr_codes
  for each row execute function public.set_updated_at();

create trigger dining_areas_lock_customer before update of customer_id on public.dining_areas
  for each row execute function public.prevent_customer_id_change();
create trigger dining_tables_lock_customer before update of customer_id on public.dining_tables
  for each row execute function public.prevent_customer_id_change();
create trigger table_qr_codes_lock_customer before update of customer_id on public.table_qr_codes
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- 6. Rule 3: archived areas hold no active tables
-- -----------------------------------------------------------------------------
-- Elevated rights are needed only to lock the area row, so that archiving an
-- area and adding a table to it at the same moment cannot both succeed.
create function authz.check_area_archiving()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_area_archived timestamptz;
begin
  if tg_table_name = 'dining_areas' then
    if new.archived_at is not null and old.archived_at is null
       and exists (select 1 from public.dining_tables t
                   where t.area_id = new.id and t.archived_at is null) then
      raise exception 'Move or archive this area''s tables before archiving it'
        using errcode = 'check_violation';
    end if;
  elsif new.archived_at is null then  -- an active table
    select a.archived_at into v_area_archived
    from public.dining_areas a where a.id = new.area_id for share;
    if v_area_archived is not null then
      raise exception 'An active table cannot be in an archived area'
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function authz.check_area_archiving() from public, anon, authenticated;

create trigger dining_areas_check_archiving
  before update of archived_at on public.dining_areas
  for each row execute function authz.check_area_archiving();
create trigger dining_tables_check_area
  before insert or update of area_id, archived_at on public.dining_tables
  for each row execute function authz.check_area_archiving();

-- -----------------------------------------------------------------------------
-- 7. Rule 4: every new table gets its code by itself
-- -----------------------------------------------------------------------------
-- The app cannot write table_qr_codes, so this runs with elevated rights. It
-- only ever acts on a table row that already passed the access rules.
create function authz.create_table_qr_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.table_qr_codes (customer_id, brand_id, branch_id, table_id)
  values (new.customer_id, new.brand_id, new.branch_id, new.id);
  return null;
end;
$$;

revoke all on function authz.create_table_qr_code() from public, anon, authenticated;

create trigger dining_tables_create_qr_code after insert on public.dining_tables
  for each row execute function authz.create_table_qr_code();

-- -----------------------------------------------------------------------------
-- 8. replace_table_qr_code(): the only way to change a code
-- -----------------------------------------------------------------------------
-- For a lost card, or a photo of it shared online. Returns the id of the new
-- table_qr_codes row.
--
-- Error codes the app can show:
--   42501 not allowed      22023 archived table or branch      P0002 not found
create function public.replace_table_qr_code(p_table_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me     uuid := authz.require_login();
  t      public.dining_tables%rowtype;
  v_old  uuid;
  v_new  uuid;
begin
  -- Lock the table so two people replacing at once take turns.
  select * into t from public.dining_tables where id = p_table_id for update;
  -- Someone who may not even see this table gets the same answer as for a
  -- table that does not exist.
  if not found or not authz.has_permission('setup.view', t.customer_id, t.brand_id, t.branch_id) then
    raise exception 'Table not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('tables.manage', t.customer_id, t.brand_id, t.branch_id) then
    raise exception 'You are not allowed to replace this QR code' using errcode = 'insufficient_privilege';
  end if;
  if t.archived_at is not null or authz.place_is_archived(t.customer_id, t.brand_id, t.branch_id) then
    raise exception 'This table or its branch is archived' using errcode = 'invalid_parameter_value';
  end if;

  update public.table_qr_codes
  set replaced_at = now(), replaced_by = me
  where table_id = t.id and replaced_at is null
  returning id into v_old;

  insert into public.table_qr_codes (customer_id, brand_id, branch_id, table_id, created_by)
  values (t.customer_id, t.brand_id, t.branch_id, t.id, me)
  returning id into v_new;

  -- Rule 7: ids only, never the codes.
  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (
    me, 'dining_table.qr_code_replaced', t.customer_id, t.brand_id, t.branch_id,
    'dining_tables', t.id::text,
    jsonb_build_object('qr_code_id', v_old),
    jsonb_build_object('qr_code_id', v_new, 'name', t.name));

  return v_new;
end;
$$;

revoke all on function public.replace_table_qr_code(uuid) from public, anon;
grant execute on function public.replace_table_qr_code(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 9. Audit log
-- -----------------------------------------------------------------------------
-- table_qr_codes is deliberately NOT watched row by row: that would copy the
-- codes into the audit log (rule 7).
create trigger dining_areas_audit after insert or update on public.dining_areas
  for each row execute function authz.audit_row_change();
create trigger dining_tables_audit after insert or update on public.dining_tables
  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 10. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.dining_areas   enable row level security;
alter table public.dining_tables  enable row level security;
alter table public.table_qr_codes enable row level security;

revoke all on table public.dining_areas, public.dining_tables, public.table_qr_codes
  from anon, authenticated;
grant select on table public.dining_areas, public.dining_tables, public.table_qr_codes
  to authenticated;

grant insert (customer_id, brand_id, branch_id, name_en, name_ar, sort_order)
  on public.dining_areas to authenticated;
grant update (name_en, name_ar, sort_order, archived_at)
  on public.dining_areas to authenticated;

grant insert (customer_id, brand_id, branch_id, area_id, name, seats, is_in_use, sort_order)
  on public.dining_tables to authenticated;
grant update (area_id, name, seats, is_in_use, sort_order, archived_at)
  on public.dining_tables to authenticated;

-- table_qr_codes: read only. The trigger and replace_table_qr_code() write it.

create policy dining_areas_select on public.dining_areas
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy dining_areas_insert on public.dining_areas
  for insert to authenticated
  with check (authz.has_permission('tables.manage', customer_id, brand_id, branch_id));
create policy dining_areas_update on public.dining_areas
  for update to authenticated
  using (authz.has_permission('tables.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('tables.manage', customer_id, brand_id, branch_id));

create policy dining_tables_select on public.dining_tables
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy dining_tables_insert on public.dining_tables
  for insert to authenticated
  with check (authz.has_permission('tables.manage', customer_id, brand_id, branch_id));
create policy dining_tables_update on public.dining_tables
  for update to authenticated
  using (authz.has_permission('tables.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('tables.manage', customer_id, brand_id, branch_id));

create policy table_qr_codes_select on public.table_qr_codes
  for select to authenticated
  using (authz.has_permission('tables.manage', customer_id, brand_id, branch_id));
