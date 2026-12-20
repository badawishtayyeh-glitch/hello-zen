-- =============================================================================
-- Migration: people, roles, assignments and access rules (Phase 1, step 2)
-- =============================================================================
-- Creates:
--   user_profiles     one row per real person (same id as their Supabase login)
--   roles             the 12 fixed Phase 1 roles
--   permissions       the fixed list of named actions, e.g. 'branch.edit'
--   role_permissions  which role may do which action
--   assignments       one person holding one role at one place
--
-- And the access rules (RLS policies) that unlock the four organization
-- tables from step 1, so each person sees and edits only what their
-- assignments cover.
--
-- Spec: docs/phase-1/platform-foundation-spec.md
--
-- NOT in this step (later PRs): invitations, audit_log, and the server-side
-- functions that invite staff, grant/end roles and block users. Until those
-- exist nobody can grant roles from the app; the first Owner is created by
-- Platform staff with server-side access.
--
-- How access works, in one paragraph:
--   An assignment is (person, role, place). The place is the platform, a
--   customer, a brand, or a branch. A place covers everything below it.
--   authz.has_permission('branch.edit', customer, brand, branch) is true when
--   the current user holds an ACTIVE assignment (started, not ended, user not
--   blocked) whose role has 'branch.edit' and whose place covers that branch.
--   Platform roles count only after two-step login (MFA, decision Q4). The
--   Support Admin role reaches a customer only while that customer's support
--   window is open (decision Q6).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Private schema for security helper functions. It is NOT exposed through the
-- Supabase API, so these functions cannot be called from the browser as RPC;
-- they are only used inside the access rules below.
-- -----------------------------------------------------------------------------
create schema if not exists authz;
revoke all on schema authz from public;
grant usage on schema authz to authenticated;

-- -----------------------------------------------------------------------------
-- user_profiles: one row per real person
-- -----------------------------------------------------------------------------
create table public.user_profiles (
  id                  uuid primary key references auth.users (id) on delete cascade,
  email               text,          -- copied from the login, kept in sync by a trigger
  name_en             text,
  name_ar             text,
  phone               text,
  preferred_language  text not null default 'ar' check (preferred_language in ('ar', 'en')),
  is_blocked          boolean not null default false,
  blocked_at          timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

comment on table public.user_profiles is
  'One real person. Same id as their Supabase Auth login; we never store passwords.';
comment on column public.user_profiles.is_blocked is
  'Blocked users lose all access at their next action. Changed only server-side.';

create trigger user_profiles_set_updated_at
  before update on public.user_profiles
  for each row execute function public.set_updated_at();

-- A profile is created automatically for every new login, and its email is
-- kept in sync when the login's email changes.
create function authz.sync_user_profile_from_auth()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.user_profiles (id, email) values (new.id, new.email)
    on conflict (id) do nothing;
  elsif new.email is distinct from old.email then
    update public.user_profiles set email = new.email where id = new.id;
  end if;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function authz.sync_user_profile_from_auth();

create trigger on_auth_user_email_changed
  after update of email on auth.users
  for each row execute function authz.sync_user_profile_from_auth();

-- Profiles for any logins that already exist.
insert into public.user_profiles (id, email)
select id, email from auth.users
on conflict (id) do nothing;

-- -----------------------------------------------------------------------------
-- roles and permissions: fixed reference lists (no custom roles in Phase 1)
-- -----------------------------------------------------------------------------
create table public.roles (
  id           text primary key,
  scope_level  text not null check (scope_level in ('platform', 'customer', 'brand', 'branch')),
  name_en      text not null,
  name_ar      text not null,
  sort_order   int  not null,
  -- Lets assignments copy (role, scope_level) and be checked against it.
  constraint roles_id_scope_key unique (id, scope_level)
);

comment on table public.roles is 'The fixed list of Phase 1 roles and the level each one works at.';

create table public.permissions (
  id              text primary key,
  description_en  text not null
);

comment on table public.permissions is 'The fixed list of named actions, e.g. branch.edit.';

create table public.role_permissions (
  role_id        text not null references public.roles (id) on delete cascade,
  permission_id  text not null references public.permissions (id) on delete cascade,
  primary key (role_id, permission_id)
);

comment on table public.role_permissions is 'Which role may perform which action.';

insert into public.roles (id, scope_level, name_en, name_ar, sort_order) values
  ('platform_super_admin',       'platform', 'Platform Super Admin',       'المشرف العام للمنصة',       10),
  ('platform_support_admin',     'platform', 'Platform Support Admin',     'مسؤول دعم المنصة',          20),
  ('customer_owner',             'customer', 'Owner',                      'المالك',                    30),
  ('customer_admin',             'customer', 'Administrator',              'المسؤول الإداري',           40),
  ('customer_group_manager',     'customer', 'Group Manager',              'مدير المجموعة',             50),
  ('customer_authorized_person', 'customer', 'Authorized Person',          'الشخص المفوّض',             60),
  ('brand_manager',              'brand',    'Brand Manager',              'مدير العلامة التجارية',     70),
  ('brand_supervisor',           'brand',    'Brand Supervisor',           'مشرف العلامة التجارية',     80),
  ('branch_manager',             'branch',   'Branch Manager',             'مدير الفرع',                90),
  ('cashier',                    'branch',   'Cashier',                    'أمين الصندوق',             100),
  ('waiter',                     'branch',   'Waiter',                     'النادل',                   110),
  ('kitchen_staff',              'branch',   'Kitchen Staff',              'طاقم المطبخ',              120);

insert into public.permissions (id, description_en) values
  ('customers.access_all',   'Platform: reach every customer account without a support window'),
  ('customer.create',        'Platform: create a customer account'),
  ('customer.suspend',       'Platform: change a customer account status (suspend/reactivate)'),
  ('platform_staff.manage',  'Platform: manage Hello-Zen staff'),
  ('customer.edit',          'Edit customer account details and the support window'),
  ('customer.close',         'Close (archive) the customer account and manage its subscription'),
  ('approval_rules.manage',  'Change approval rules (used from Phase 3)'),
  ('org.view',               'View the organization within your scope'),
  ('legal_entity.manage',    'Create, edit and archive legal entities'),
  ('brand.create',           'Create brands'),
  ('brand.edit',             'Edit brand details'),
  ('brand.archive',          'Archive brands'),
  ('branch.create',          'Create branches'),
  ('branch.edit',            'Edit branch details'),
  ('branch.archive',         'Archive branches'),
  ('staff.view',             'See staff and their assignments within your scope'),
  ('audit.view',             'Read the audit log (table arrives in a later step)');

-- One "assign.<role>" permission per role: "may grant this role to someone".
-- Used by the grant-role server function (later step) for the no-escalation rule.
insert into public.permissions (id, description_en)
select 'assign.' || id, 'Grant the ' || name_en || ' role' from public.roles;

-- Who may do what. Super Admin gets every permission.
insert into public.role_permissions (role_id, permission_id)
select 'platform_super_admin', id from public.permissions;

insert into public.role_permissions (role_id, permission_id)
select r.role_id, r.permission_id
from (values
  -- Support Admin: read-only, and only inside an open support window (Q6)
  ('platform_support_admin', 'org.view'),
  ('platform_support_admin', 'staff.view'),

  -- Owner: everything inside the customer (Q2)
  ('customer_owner', 'customer.edit'),
  ('customer_owner', 'customer.close'),
  ('customer_owner', 'approval_rules.manage'),
  ('customer_owner', 'org.view'),
  ('customer_owner', 'legal_entity.manage'),
  ('customer_owner', 'brand.create'),
  ('customer_owner', 'brand.edit'),
  ('customer_owner', 'brand.archive'),
  ('customer_owner', 'branch.create'),
  ('customer_owner', 'branch.edit'),
  ('customer_owner', 'branch.archive'),
  ('customer_owner', 'staff.view'),
  ('customer_owner', 'audit.view'),
  ('customer_owner', 'assign.customer_owner'),
  ('customer_owner', 'assign.customer_admin'),
  ('customer_owner', 'assign.customer_group_manager'),
  ('customer_owner', 'assign.customer_authorized_person'),
  ('customer_owner', 'assign.brand_manager'),
  ('customer_owner', 'assign.brand_supervisor'),
  ('customer_owner', 'assign.branch_manager'),
  ('customer_owner', 'assign.cashier'),
  ('customer_owner', 'assign.waiter'),
  ('customer_owner', 'assign.kitchen_staff'),

  -- Administrator: like Owner, except Owners, approval rules, closing (Q2)
  ('customer_admin', 'customer.edit'),
  ('customer_admin', 'org.view'),
  ('customer_admin', 'legal_entity.manage'),
  ('customer_admin', 'brand.create'),
  ('customer_admin', 'brand.edit'),
  ('customer_admin', 'brand.archive'),
  ('customer_admin', 'branch.create'),
  ('customer_admin', 'branch.edit'),
  ('customer_admin', 'branch.archive'),
  ('customer_admin', 'staff.view'),
  ('customer_admin', 'audit.view'),
  ('customer_admin', 'assign.customer_admin'),
  ('customer_admin', 'assign.customer_group_manager'),
  ('customer_admin', 'assign.customer_authorized_person'),
  ('customer_admin', 'assign.brand_manager'),
  ('customer_admin', 'assign.brand_supervisor'),
  ('customer_admin', 'assign.branch_manager'),
  ('customer_admin', 'assign.cashier'),
  ('customer_admin', 'assign.waiter'),
  ('customer_admin', 'assign.kitchen_staff'),

  -- Group Manager: view all, manage branch-level staff only (Q3)
  ('customer_group_manager', 'org.view'),
  ('customer_group_manager', 'staff.view'),
  ('customer_group_manager', 'assign.branch_manager'),
  ('customer_group_manager', 'assign.cashier'),
  ('customer_group_manager', 'assign.waiter'),
  ('customer_group_manager', 'assign.kitchen_staff'),

  -- Authorized Person: view-only in Phase 1
  ('customer_authorized_person', 'org.view'),

  -- Brand Manager: edit their brand and its branches, manage branch staff
  ('brand_manager', 'org.view'),
  ('brand_manager', 'brand.edit'),
  ('brand_manager', 'branch.create'),
  ('brand_manager', 'branch.edit'),
  ('brand_manager', 'staff.view'),
  ('brand_manager', 'assign.branch_manager'),
  ('brand_manager', 'assign.cashier'),
  ('brand_manager', 'assign.waiter'),
  ('brand_manager', 'assign.kitchen_staff'),

  -- Brand Supervisor: view-only (Q3)
  ('brand_supervisor', 'org.view'),

  -- Branch Manager: edit their branch, invite Cashiers/Waiters/Kitchen Staff
  ('branch_manager', 'org.view'),
  ('branch_manager', 'branch.edit'),
  ('branch_manager', 'staff.view'),
  ('branch_manager', 'assign.cashier'),
  ('branch_manager', 'assign.waiter'),
  ('branch_manager', 'assign.kitchen_staff'),

  -- Cashier, Waiter, Kitchen Staff: log in and see their branch (real powers later)
  ('cashier', 'org.view'),
  ('waiter', 'org.view'),
  ('kitchen_staff', 'org.view')
) as r (role_id, permission_id);

-- -----------------------------------------------------------------------------
-- assignments: one person holding one role at one place
-- -----------------------------------------------------------------------------

-- Lets an assignment point at (branch, brand, customer) together so a branch
-- assignment can never name a brand or customer the branch is not in.
alter table public.branches
  add constraint branches_id_brand_customer_key unique (id, brand_id, customer_id);

create table public.assignments (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.user_profiles (id) on delete restrict,
  role_id      text not null,
  scope_level  text not null,   -- copied from the role, checked by the foreign key below
  customer_id  uuid references public.customers (id) on delete restrict,
  brand_id     uuid,
  branch_id    uuid,
  starts_at    timestamptz not null default now(),
  ends_at      timestamptz,     -- set to end the assignment; the row is kept as history
  granted_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),

  constraint assignments_role_scope_fkey
    foreign key (role_id, scope_level) references public.roles (id, scope_level),
  -- The place must have exactly the shape the role's level needs.
  constraint assignments_place_matches_level check (
    case scope_level
      when 'platform' then customer_id is null     and brand_id is null     and branch_id is null
      when 'customer' then customer_id is not null and brand_id is null     and branch_id is null
      when 'brand'    then customer_id is not null and brand_id is not null and branch_id is null
      when 'branch'   then customer_id is not null and brand_id is not null and branch_id is not null
    end
  ),
  -- The brand must belong to the customer, and the branch to that brand.
  constraint assignments_brand_in_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id),
  constraint assignments_branch_in_brand_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id),
  constraint assignments_ends_after_start check (ends_at is null or ends_at > starts_at)
);

create index assignments_user_id_idx     on public.assignments (user_id);
create index assignments_customer_id_idx on public.assignments (customer_id);
create index assignments_brand_id_idx    on public.assignments (brand_id);
create index assignments_branch_id_idx   on public.assignments (branch_id);

comment on table public.assignments is
  'One person holding one role at one place (platform, customer, brand or branch). Ended, never deleted.';

create trigger assignments_set_updated_at
  before update on public.assignments
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- Security helper functions (used by the access rules)
-- -----------------------------------------------------------------------------
-- These run as SECURITY DEFINER so they can read assignments/roles without
-- being blocked by RLS themselves. They only ever answer about the CURRENT
-- user (auth.uid()), and never return row data.

-- The current user's assignments that count right now.
create function authz.my_active_assignments()
returns setof public.assignments
language sql
stable
security definer
set search_path = ''
as $$
  select a.*
  from public.assignments a
  join public.user_profiles u on u.id = a.user_id
  where a.user_id = auth.uid()
    and not u.is_blocked
    and a.starts_at <= now()
    and (a.ends_at is null or a.ends_at > now())
    -- Platform roles require two-step login (MFA) in this session (Q4).
    and (a.scope_level <> 'platform' or coalesce(auth.jwt() ->> 'aal', '') = 'aal2');
$$;

-- Does a platform assignment reach this customer?
--   * roles with 'customers.access_all' (Super Admin): always
--   * other platform roles (Support Admin): only while the customer's support
--     window is open (Q6)
create function authz.platform_reaches(p_role_id text, p_customer_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
           select 1 from public.role_permissions rp
           where rp.role_id = p_role_id and rp.permission_id = 'customers.access_all')
      or (p_customer_id is not null and exists (
           select 1 from public.customers c
           where c.id = p_customer_id and c.support_access_until > now()));
$$;

-- May the current user perform p_permission on this place?
-- The place is given top-down; pass NULL for levels below the target, e.g.
-- a brand is (customer_id, brand_id, NULL); a customer is (customer_id, NULL, NULL).
create function authz.has_permission(
  p_permission  text,
  p_customer_id uuid,
  p_brand_id    uuid,
  p_branch_id   uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from authz.my_active_assignments() a
    join public.role_permissions rp
      on rp.role_id = a.role_id and rp.permission_id = p_permission
    where
      (a.scope_level = 'platform' and authz.platform_reaches(a.role_id, p_customer_id))
      or (
        -- An assignment covers its own place and everything below it.
        a.customer_id = p_customer_id
        and (a.brand_id  is null or a.brand_id  = p_brand_id)
        and (a.branch_id is null or a.branch_id = p_branch_id)
      )
  );
$$;

-- May the current user SEE this place? True if any active assignment covers
-- it, or sits below it (a Cashier can see their own brand's and customer's
-- names, but not sibling branches).
create function authz.can_view(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from authz.my_active_assignments() a
    where
      (a.scope_level = 'platform' and authz.platform_reaches(a.role_id, p_customer_id))
      or (
        a.customer_id = p_customer_id
        and (p_brand_id  is null or a.brand_id  is null or a.brand_id  = p_brand_id)
        and (p_branch_id is null or a.branch_id is null or a.branch_id = p_branch_id)
      )
  );
$$;

-- May the current user see this person? True for yourself, or when you have
-- 'staff.view' over a place where that person holds (or held) an assignment.
create function authz.can_view_user(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id = auth.uid()
      or exists (
           select 1 from public.assignments t
           where t.user_id = p_user_id
             and authz.has_permission('staff.view', t.customer_id, t.brand_id, t.branch_id));
$$;

revoke all on all functions in schema authz from public, anon;
grant execute on function
  authz.has_permission(text, uuid, uuid, uuid),
  authz.can_view(uuid, uuid, uuid),
  authz.can_view_user(uuid)
  to authenticated;

-- -----------------------------------------------------------------------------
-- Owner protection: every customer always keeps at least one active Owner
-- -----------------------------------------------------------------------------
-- Applies to everyone, including server-side code. Locks the customer row so
-- two Owners cannot be removed at the same moment by two requests.

create function authz.customer_has_other_owner(p_customer_id uuid, p_except_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.assignments a
    join public.user_profiles u on u.id = a.user_id
    where a.customer_id = p_customer_id
      and a.role_id = 'customer_owner'
      and a.user_id <> p_except_user
      and a.ends_at is null
      and a.starts_at <= now()
      and not u.is_blocked
  );
$$;

create function authz.protect_last_owner_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  still_owner boolean;
begin
  -- Only an open-ended, already-started Owner assignment counts.
  if old.role_id <> 'customer_owner' or old.ends_at is not null or old.starts_at > now() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  still_owner := tg_op = 'UPDATE'
             and new.role_id = 'customer_owner'
             and new.user_id = old.user_id
             and new.customer_id = old.customer_id
             and new.ends_at is null
             and new.starts_at <= now();
  if still_owner then
    return new;
  end if;

  perform 1 from public.customers where id = old.customer_id for update;
  if not authz.customer_has_other_owner(old.customer_id, old.user_id) then
    raise exception 'Cannot remove the last active Owner of this customer'
      using errcode = 'check_violation';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

create trigger assignments_protect_last_owner
  before update or delete on public.assignments
  for each row execute function authz.protect_last_owner_assignment();

create function authz.protect_last_owner_block()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  c uuid;
begin
  if new.is_blocked and not old.is_blocked then
    for c in
      select a.customer_id from public.assignments a
      where a.user_id = new.id and a.role_id = 'customer_owner'
        and a.ends_at is null and a.starts_at <= now()
    loop
      perform 1 from public.customers where id = c for update;
      if not authz.customer_has_other_owner(c, new.id) then
        raise exception 'Cannot block the last active Owner of a customer'
          using errcode = 'check_violation';
      end if;
    end loop;
  end if;
  return new;
end;
$$;

create trigger user_profiles_protect_last_owner
  before update of is_blocked on public.user_profiles
  for each row execute function authz.protect_last_owner_block();

-- -----------------------------------------------------------------------------
-- Extra checks on sensitive columns, for requests coming from the app
-- -----------------------------------------------------------------------------
-- An access rule allows or refuses a whole row. Some columns need a stronger
-- permission than the rest of the row:
--   customers.status       -> 'customer.suspend' (Platform only)
--   customers.archived_at  -> 'customer.close'   (Owner)
--   brands.archived_at     -> 'brand.archive'    (Owner, Administrator)
--   branches.archived_at   -> 'branch.archive'   (Owner, Administrator)
-- Server-side code (not the anon/authenticated roles) is not limited here.
create function authz.guard_sensitive_columns()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;

  if tg_table_name = 'customers' then
    if new.status is distinct from old.status
       and not authz.has_permission('customer.suspend', old.id, null, null) then
      raise exception 'Not allowed to change the customer status' using errcode = 'insufficient_privilege';
    end if;
    if new.archived_at is distinct from old.archived_at
       and not authz.has_permission('customer.close', old.id, null, null) then
      raise exception 'Not allowed to close this customer account' using errcode = 'insufficient_privilege';
    end if;
  elsif tg_table_name = 'brands' then
    if new.archived_at is distinct from old.archived_at
       and not authz.has_permission('brand.archive', old.customer_id, old.id, null) then
      raise exception 'Not allowed to archive this brand' using errcode = 'insufficient_privilege';
    end if;
  elsif tg_table_name = 'branches' then
    if new.archived_at is distinct from old.archived_at
       and not authz.has_permission('branch.archive', old.customer_id, old.brand_id, null) then
      raise exception 'Not allowed to archive this branch' using errcode = 'insufficient_privilege';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function authz.guard_sensitive_columns() from public, anon;
grant execute on function authz.guard_sensitive_columns() to authenticated;

create trigger customers_guard_sensitive_columns
  before update on public.customers
  for each row execute function authz.guard_sensitive_columns();
create trigger brands_guard_sensitive_columns
  before update on public.brands
  for each row execute function authz.guard_sensitive_columns();
create trigger branches_guard_sensitive_columns
  before update on public.branches
  for each row execute function authz.guard_sensitive_columns();

-- -----------------------------------------------------------------------------
-- Row Level Security: on for every new table
-- -----------------------------------------------------------------------------
alter table public.user_profiles    enable row level security;
alter table public.roles            enable row level security;
alter table public.permissions      enable row level security;
alter table public.role_permissions enable row level security;
alter table public.assignments      enable row level security;

-- -----------------------------------------------------------------------------
-- What logged-in users may touch at all (table/column grants).
-- Logged-out visitors (anon) get nothing. Deleting rows is never granted:
-- records are archived or ended instead. Columns such as id, created_by,
-- created_at and customer_id (after creation) cannot be set from the app.
-- -----------------------------------------------------------------------------
revoke all on table public.user_profiles, public.roles, public.permissions,
                    public.role_permissions, public.assignments
  from anon, authenticated;

grant select on table
  public.customers, public.legal_entities, public.brands, public.branches,
  public.user_profiles, public.roles, public.permissions, public.role_permissions,
  public.assignments
  to authenticated;

grant insert (name_en, name_ar, status, default_country, default_currency)
  on public.customers to authenticated;
grant update (name_en, name_ar, status, default_country, default_currency,
              support_access_until, archived_at)
  on public.customers to authenticated;

grant insert (customer_id, name_en, name_ar, registration_number, tax_number, country)
  on public.legal_entities to authenticated;
grant update (name_en, name_ar, registration_number, tax_number, country, archived_at)
  on public.legal_entities to authenticated;

grant insert (customer_id, legal_entity_id, name_en, name_ar, logo_url)
  on public.brands to authenticated;
grant update (legal_entity_id, name_en, name_ar, logo_url, archived_at)
  on public.brands to authenticated;

grant insert (brand_id, customer_id, name_en, name_ar, address_en, address_ar,
              country, city, time_zone, currency, phone, email)
  on public.branches to authenticated;
grant update (name_en, name_ar, address_en, address_ar, country, city,
              time_zone, currency, phone, email, archived_at)
  on public.branches to authenticated;

-- People edit only their own basic details; blocking is server-side only.
grant update (name_en, name_ar, phone, preferred_language)
  on public.user_profiles to authenticated;

-- -----------------------------------------------------------------------------
-- Access rules (policies)
-- -----------------------------------------------------------------------------

-- customers
create policy customers_select on public.customers
  for select to authenticated
  using (authz.can_view(id, null, null));
create policy customers_insert on public.customers
  for insert to authenticated
  with check (authz.has_permission('customer.create', null, null, null));
create policy customers_update on public.customers
  for update to authenticated
  using (authz.has_permission('customer.edit', id, null, null))
  with check (authz.has_permission('customer.edit', id, null, null));

-- legal_entities: customer-level roles only (brand/branch staff do not see them)
create policy legal_entities_select on public.legal_entities
  for select to authenticated
  using (authz.has_permission('org.view', customer_id, null, null));
create policy legal_entities_insert on public.legal_entities
  for insert to authenticated
  with check (authz.has_permission('legal_entity.manage', customer_id, null, null));
create policy legal_entities_update on public.legal_entities
  for update to authenticated
  using (authz.has_permission('legal_entity.manage', customer_id, null, null))
  with check (authz.has_permission('legal_entity.manage', customer_id, null, null));

-- brands
create policy brands_select on public.brands
  for select to authenticated
  using (authz.can_view(customer_id, id, null));
create policy brands_insert on public.brands
  for insert to authenticated
  with check (authz.has_permission('brand.create', customer_id, null, null));
create policy brands_update on public.brands
  for update to authenticated
  using (authz.has_permission('brand.edit', customer_id, id, null))
  with check (authz.has_permission('brand.edit', customer_id, id, null));

-- branches
create policy branches_select on public.branches
  for select to authenticated
  using (authz.can_view(customer_id, brand_id, id));
create policy branches_insert on public.branches
  for insert to authenticated
  with check (authz.has_permission('branch.create', customer_id, brand_id, null));
create policy branches_update on public.branches
  for update to authenticated
  using (authz.has_permission('branch.edit', customer_id, brand_id, id))
  with check (authz.has_permission('branch.edit', customer_id, brand_id, id));

-- user_profiles
create policy user_profiles_select on public.user_profiles
  for select to authenticated
  using (authz.can_view_user(id));
create policy user_profiles_update_self on public.user_profiles
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- roles, permissions, role_permissions: the fixed lists are readable by any
-- logged-in user (the app needs them to show role names and menus).
create policy roles_select on public.roles
  for select to authenticated using (true);
create policy permissions_select on public.permissions
  for select to authenticated using (true);
create policy role_permissions_select on public.role_permissions
  for select to authenticated using (true);

-- assignments: your own, plus those you manage. No writes from the app:
-- granting and ending roles go through server-side functions (later step).
create policy assignments_select on public.assignments
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or authz.has_permission('staff.view', customer_id, brand_id, branch_id)
  );
