-- =============================================================================
-- Migration: kitchen stations and routing (Phase 3, step 2)
-- =============================================================================
-- Adds where each dish is prepared:
--
--   kitchen_stations  a place in the kitchen, such as Grill or Bar
--   station_routes    "at this branch, this category (or dish) goes there"
--
-- Spec: docs/phase-3/restaurant-setup-spec.md
--
-- How a dish finds its station (decision 5), see station_for_product():
--   1. the dish's own rule at this branch, otherwise
--   2. its category's rule at this branch, otherwise
--   3. the branch's main station.
--
-- NOT in this step: kitchen screens, sound alerts and tickets (Phase 4).
--
-- Who may do what:
--   * See stations and rules ('setup.view'): every role, inside its own place.
--   * Change them ('stations.manage'): Owner, Administrator, the Brand Manager
--     of that brand and the Branch Manager of that branch.
--   * A suspended customer is read-only (Phase 1 rule, inside has_permission).
--
-- Data rules enforced by the database itself:
--   1. A station belongs to one branch. A rule uses a station of its own
--      branch, and a category or product of its own brand.
--   2. Every branch always has exactly one main station. New branches get one
--      called "Main Kitchen"; so do the branches that already exist.
--   3. The main station cannot be archived. set_main_station() moves the role
--      to another station first.
--   4. A station cannot be archived while rules point to it, and a rule cannot
--      point to an archived station.
--   5. At most one rule per category and per dish at each branch.
--   6. Stations are archived, not deleted. Rules can be removed (audited).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. kitchen_stations
-- -----------------------------------------------------------------------------
create table public.kitchen_stations (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  name_en      text check (length(name_en) <= 100),
  name_ar      text check (length(name_ar) <= 100),
  is_main      boolean not null default false,
  sort_order   int not null default 0,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at  timestamptz,

  constraint kitchen_stations_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  -- Rule 3.
  constraint kitchen_stations_main_not_archived check (not (is_main and archived_at is not null)),
  constraint kitchen_stations_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  -- Lets rules point at (station, branch) together, see rule 1.
  constraint kitchen_stations_id_branch_key unique (id, branch_id)
);

-- Rule 2: never two main stations.
create unique index kitchen_stations_one_main
  on public.kitchen_stations (branch_id) where is_main;
create index kitchen_stations_branch_id_idx on public.kitchen_stations (branch_id, sort_order);
create index kitchen_stations_customer_id_idx on public.kitchen_stations (customer_id);

comment on table public.kitchen_stations is
  'A place in a branch where food or drinks are prepared. Every branch has exactly one main station.';

-- -----------------------------------------------------------------------------
-- 2. station_routes
-- -----------------------------------------------------------------------------
create table public.station_routes (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  station_id   uuid not null,
  category_id  uuid,
  product_id   uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint station_routes_category_or_product check (num_nonnulls(category_id, product_id) = 1),
  constraint station_routes_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  -- Rule 1.
  constraint station_routes_station_same_branch_fkey
    foreign key (station_id, branch_id) references public.kitchen_stations (id, branch_id) on delete restrict,
  constraint station_routes_category_same_brand_fkey
    foreign key (category_id, brand_id) references public.menu_categories (id, brand_id) on delete restrict,
  constraint station_routes_product_same_brand_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  -- Rule 5 (empty values never clash with each other).
  constraint station_routes_category_once unique (branch_id, category_id),
  constraint station_routes_product_once unique (branch_id, product_id)
);

create index station_routes_station_id_idx on public.station_routes (station_id);
create index station_routes_category_id_idx on public.station_routes (category_id);
create index station_routes_product_id_idx on public.station_routes (product_id);
create index station_routes_customer_id_idx on public.station_routes (customer_id);

comment on table public.station_routes is
  'One routing rule: at this branch, this category or this single dish goes to this station.';

-- -----------------------------------------------------------------------------
-- 3. Standard triggers: updated_at, locked customer_id, audit log
-- -----------------------------------------------------------------------------
create trigger kitchen_stations_set_updated_at before update on public.kitchen_stations
  for each row execute function public.set_updated_at();
create trigger station_routes_set_updated_at before update on public.station_routes
  for each row execute function public.set_updated_at();

create trigger kitchen_stations_lock_customer before update of customer_id on public.kitchen_stations
  for each row execute function public.prevent_customer_id_change();
create trigger station_routes_lock_customer before update of customer_id on public.station_routes
  for each row execute function public.prevent_customer_id_change();

create trigger kitchen_stations_audit after insert or update on public.kitchen_stations
  for each row execute function authz.audit_row_change();
create trigger station_routes_audit after insert or update or delete on public.station_routes
  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 4. Rule 4: archived stations have no rules
-- -----------------------------------------------------------------------------
-- Elevated rights are needed only to lock the station row, so that archiving
-- a station and adding a rule to it at the same moment cannot both succeed.
create function authz.check_station_archiving()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_archived timestamptz;
begin
  if tg_table_name = 'kitchen_stations' then
    if new.archived_at is not null and old.archived_at is null
       and exists (select 1 from public.station_routes r where r.station_id = new.id) then
      raise exception 'Move or remove this station''s rules before archiving it'
        using errcode = 'check_violation';
    end if;
  else  -- station_routes
    select s.archived_at into v_archived
    from public.kitchen_stations s where s.id = new.station_id for share;
    if v_archived is not null then
      raise exception 'A rule cannot point to an archived station'
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function authz.check_station_archiving() from public, anon, authenticated;

create trigger kitchen_stations_check_archiving
  before update of archived_at on public.kitchen_stations
  for each row execute function authz.check_station_archiving();
create trigger station_routes_check_station
  before insert or update of station_id on public.station_routes
  for each row execute function authz.check_station_archiving();

-- -----------------------------------------------------------------------------
-- 5. Rule 2: every branch starts with a main station
-- -----------------------------------------------------------------------------
create function authz.create_main_station()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.kitchen_stations (customer_id, brand_id, branch_id, name_en, name_ar, is_main)
  values (new.customer_id, new.brand_id, new.id, 'Main Kitchen', 'المطبخ الرئيسي', true);
  return null;
end;
$$;

revoke all on function authz.create_main_station() from public, anon, authenticated;

create trigger branches_create_main_station after insert on public.branches
  for each row execute function authz.create_main_station();

-- Branches that already exist.
insert into public.kitchen_stations (customer_id, brand_id, branch_id, name_en, name_ar, is_main)
select b.customer_id, b.brand_id, b.id, 'Main Kitchen', 'المطبخ الرئيسي', true
from public.branches b;

-- -----------------------------------------------------------------------------
-- 6. set_main_station(): move the main role to another station
-- -----------------------------------------------------------------------------
-- Error codes the app can show (also for copy_station_setup):
--   42501 not allowed      22023 invalid input      P0002 not found
create function public.set_main_station(p_station_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s  public.kitchen_stations%rowtype;
begin
  perform authz.require_login();
  select * into s from public.kitchen_stations where id = p_station_id;
  if not found or not authz.has_permission('setup.view', s.customer_id, s.brand_id, s.branch_id) then
    raise exception 'Station not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('stations.manage', s.customer_id, s.brand_id, s.branch_id) then
    raise exception 'You are not allowed to change this branch''s stations' using errcode = 'insufficient_privilege';
  end if;

  -- Lock the branch's stations in one fixed order, so two people changing the
  -- main station at once take turns. Then read this one again.
  perform 1 from public.kitchen_stations where branch_id = s.branch_id order by id for update;
  select * into s from public.kitchen_stations where id = p_station_id;
  if s.archived_at is not null or authz.place_is_archived(s.customer_id, s.brand_id, s.branch_id) then
    raise exception 'This station or its branch is archived' using errcode = 'invalid_parameter_value';
  end if;
  if s.is_main then
    return;   -- nothing to do
  end if;

  update public.kitchen_stations set is_main = false where branch_id = s.branch_id and is_main;
  update public.kitchen_stations set is_main = true where id = s.id;
end;
$$;

revoke all on function public.set_main_station(uuid) from public, anon;
grant execute on function public.set_main_station(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 7. copy_station_setup(): copy stations and rules from a sister branch
-- -----------------------------------------------------------------------------
-- Only into a branch that is still untouched (just its main station, no
-- rules), so copying can never overwrite someone's work. The caller must be
-- able to see the source branch. Returns the number of rules copied.
create function public.copy_station_setup(p_from_branch_id uuid, p_to_branch_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  me     uuid := authz.require_login();
  src    public.branches%rowtype;
  dst    public.branches%rowtype;
  st     record;
  v_id   uuid;
  v_map  jsonb := '{}';   -- old station id -> new station id
  v_n    int;
begin
  select * into src from public.branches where id = p_from_branch_id;
  if not found or not authz.has_permission('setup.view', src.customer_id, src.brand_id, src.id) then
    raise exception 'Branch to copy from not found' using errcode = 'no_data_found';
  end if;
  select * into dst from public.branches where id = p_to_branch_id;
  if not found or not authz.has_permission('setup.view', dst.customer_id, dst.brand_id, dst.id) then
    raise exception 'Branch to copy to not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('stations.manage', dst.customer_id, dst.brand_id, dst.id) then
    raise exception 'You are not allowed to change this branch''s stations' using errcode = 'insufficient_privilege';
  end if;
  if src.id = dst.id or src.brand_id <> dst.brand_id then
    raise exception 'Choose another branch of the same brand' using errcode = 'invalid_parameter_value';
  end if;
  if authz.place_is_archived(dst.customer_id, dst.brand_id, dst.id) then
    raise exception 'This branch is archived' using errcode = 'invalid_parameter_value';
  end if;

  -- Lock the target's stations so two copies at once take turns.
  perform 1 from public.kitchen_stations where branch_id = dst.id order by id for update;
  if exists (select 1 from public.kitchen_stations
             where branch_id = dst.id and not is_main and archived_at is null)
     or exists (select 1 from public.station_routes where branch_id = dst.id) then
    raise exception 'This branch already has its own stations or rules' using errcode = 'invalid_parameter_value';
  end if;

  for st in select * from public.kitchen_stations
            where branch_id = src.id and archived_at is null loop
    if st.is_main then
      update public.kitchen_stations
      set name_en = st.name_en, name_ar = st.name_ar, sort_order = st.sort_order
      where branch_id = dst.id and is_main
      returning id into v_id;
    else
      insert into public.kitchen_stations
        (customer_id, brand_id, branch_id, name_en, name_ar, sort_order, created_by)
      values (dst.customer_id, dst.brand_id, dst.id, st.name_en, st.name_ar, st.sort_order, me)
      returning id into v_id;
    end if;
    v_map := v_map || jsonb_build_object(st.id::text, v_id);
  end loop;

  insert into public.station_routes
    (customer_id, brand_id, branch_id, station_id, category_id, product_id, created_by)
  select dst.customer_id, dst.brand_id, dst.id, (v_map ->> r.station_id::text)::uuid,
         r.category_id, r.product_id, me
  from public.station_routes r
  where r.branch_id = src.id;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

revoke all on function public.copy_station_setup(uuid, uuid) from public, anon;
grant execute on function public.copy_station_setup(uuid, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 8. station_for_product(): where does this dish go at this branch?
-- -----------------------------------------------------------------------------
-- Runs with the caller's own rights, so it only answers for branches and
-- products the caller may see. Empty for a dish of another brand.
create function public.station_for_product(p_branch_id uuid, p_product_id uuid)
returns uuid
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select r.station_id from public.station_routes r
     where r.branch_id = b.id and r.product_id = p.id),
    (select r.station_id from public.station_routes r
     where r.branch_id = b.id and r.category_id = p.category_id),
    (select s.id from public.kitchen_stations s
     where s.branch_id = b.id and s.is_main))
  from public.branches b
  join public.products p on p.brand_id = b.brand_id
  where b.id = p_branch_id and p.id = p_product_id;
$$;

revoke all on function public.station_for_product(uuid, uuid) from public, anon;
grant execute on function public.station_for_product(uuid, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 9. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.kitchen_stations enable row level security;
alter table public.station_routes   enable row level security;

revoke all on table public.kitchen_stations, public.station_routes from anon, authenticated;
grant select on table public.kitchen_stations, public.station_routes to authenticated;

-- is_main is not in these lists: only set_main_station() changes it.
grant insert (customer_id, brand_id, branch_id, name_en, name_ar, sort_order)
  on public.kitchen_stations to authenticated;
grant update (name_en, name_ar, sort_order, archived_at)
  on public.kitchen_stations to authenticated;

grant insert (customer_id, brand_id, branch_id, station_id, category_id, product_id)
  on public.station_routes to authenticated;
grant update (station_id) on public.station_routes to authenticated;
grant delete on public.station_routes to authenticated;

create policy kitchen_stations_select on public.kitchen_stations
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy kitchen_stations_insert on public.kitchen_stations
  for insert to authenticated
  with check (authz.has_permission('stations.manage', customer_id, brand_id, branch_id));
create policy kitchen_stations_update on public.kitchen_stations
  for update to authenticated
  using (authz.has_permission('stations.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('stations.manage', customer_id, brand_id, branch_id));

create policy station_routes_select on public.station_routes
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy station_routes_insert on public.station_routes
  for insert to authenticated
  with check (authz.has_permission('stations.manage', customer_id, brand_id, branch_id));
create policy station_routes_update on public.station_routes
  for update to authenticated
  using (authz.has_permission('stations.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('stations.manage', customer_id, brand_id, branch_id));
create policy station_routes_delete on public.station_routes
  for delete to authenticated
  using (authz.has_permission('stations.manage', customer_id, brand_id, branch_id));
