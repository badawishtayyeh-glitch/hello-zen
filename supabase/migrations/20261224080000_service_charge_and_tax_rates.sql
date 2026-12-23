-- =============================================================================
-- Migration: service charge and sales tax rates (Phase 3, step 4)
-- =============================================================================
--   branch_charge_rates   a branch's service charge % and tax %, from a date
--   charge_rate_presets   ready-made rates prepared by Hello-Zen, per place
--
-- Spec: docs/phase-3/restaurant-setup-spec.md
--
-- The approved Jordan calculation, see calculate_charges():
--   service charge = subtotal x service %
--   sales tax      = (subtotal + service charge) x tax %
--   total          = subtotal + service charge + sales tax
--
-- Decisions: only the Owner and Administrators change rates (2); counter
-- pickup pays the same service charge as tables (3); one tax rate for every
-- dish of a branch (4).
--
-- Who may do what:
--   * See a branch's rates ('setup.view'): every role, inside its own place.
--   * Change them ('charges.manage'): Owner and Administrator.
--   * Manage presets ('rate_preset.manage', new): Platform Super Admin.
--     Everyone else sees only presets that were confirmed, for example by an
--     accountant. This migration adds no presets.
--   * A suspended customer is read-only (Phase 1 rule, inside has_permission).
--
-- Rules enforced by the database itself:
--   1. A saved line is never edited or deleted, not even by an administrator
--      of the database. A change is a new line with its own start date.
--   2. A line starts today or later, in the branch's own time zone.
--   3. A line can be cancelled only before the day it starts.
--   4. One planned line per future date. For TODAY a second line is allowed,
--      so a typing mistake can be corrected at once: the newest one counts,
--      and both stay visible.
--   5. Percentages are 0 to 100 with at most 3 decimals.
--
-- Phase 5 copies the rates and the rule's name onto each bill, and decides
-- the rounding of bills.
--
-- Error codes the app can show:
--   42501 not allowed   P0002 not found   22023 invalid input   23514 broken rule
-- =============================================================================

insert into public.permissions (id, description_en) values
  ('rate_preset.manage', 'Platform: manage ready-made service charge and tax rates');
insert into public.role_permissions (role_id, permission_id) values
  ('platform_super_admin', 'rate_preset.manage');

create function public.is_valid_percent(p numeric)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p >= 0 and p <= 100 and scale(p) <= 3;
$$;

comment on function public.is_valid_percent(numeric) is
  'True for a percentage from 0 to 100 with at most 3 decimal places.';

-- -----------------------------------------------------------------------------
-- 1. branch_charge_rates
-- -----------------------------------------------------------------------------
create table public.branch_charge_rates (
  id                uuid primary key default gen_random_uuid(),
  -- Order of saving: decides between two lines that start on the same day.
  line_no           bigint generated always as identity,
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  service_percent   numeric not null check (public.is_valid_percent(service_percent)),
  tax_percent       numeric not null check (public.is_valid_percent(tax_percent)),
  -- How the amounts are worked out. Other countries can add rules later.
  calculation_rule  text not null default 'tax_on_subtotal_and_service'
                      check (calculation_rule in ('tax_on_subtotal_and_service')),
  starts_on         date not null,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid default auth.uid() references auth.users (id) on delete set null,
  cancelled_at      timestamptz,
  cancelled_by      uuid references auth.users (id) on delete set null,

  constraint branch_charge_rates_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict
);

create index branch_charge_rates_branch_idx
  on public.branch_charge_rates (branch_id, starts_on desc, line_no desc) where cancelled_at is null;
create index branch_charge_rates_customer_id_idx on public.branch_charge_rates (customer_id);

comment on table public.branch_charge_rates is
  'Service charge and sales tax of one branch from a start date. Lines are never edited; a change is a new line.';

create trigger branch_charge_rates_set_updated_at before update on public.branch_charge_rates
  for each row execute function public.set_updated_at();

-- Rule 1. Only the cancel fields may change, once. The links to people may
-- still be emptied when a login is deleted.
create function authz.protect_charge_rates()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE'
     or old.cancelled_at is not null and new.cancelled_at is distinct from old.cancelled_at
     or to_jsonb(new) - array['cancelled_at', 'cancelled_by', 'created_by', 'updated_at']
        <> to_jsonb(old) - array['cancelled_at', 'cancelled_by', 'created_by', 'updated_at'] then
    raise exception 'Saved rates cannot be changed. Add a new line instead'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

revoke all on function authz.protect_charge_rates() from public, anon, authenticated;

create trigger branch_charge_rates_protect before update or delete on public.branch_charge_rates
  for each row execute function authz.protect_charge_rates();

-- -----------------------------------------------------------------------------
-- 2. charge_rate_presets
-- -----------------------------------------------------------------------------
create table public.charge_rate_presets (
  id               uuid primary key default gen_random_uuid(),
  country          char(2) not null check (country ~ '^[A-Z]{2}$'),
  city             text check (length(btrim(city)) between 1 and 100),   -- empty = whole country
  name_en          text check (length(name_en) <= 100),
  name_ar          text check (length(name_ar) <= 100),
  service_percent  numeric not null check (public.is_valid_percent(service_percent)),
  tax_percent      numeric not null check (public.is_valid_percent(tax_percent)),
  -- Where the rates come from, and when someone confirmed them. Restaurants
  -- see a preset only after it is confirmed.
  source           text check (length(source) <= 500),
  confirmed_on     date,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at      timestamptz,

  constraint charge_rate_presets_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint charge_rate_presets_confirmed_needs_source check (
    confirmed_on is null or nullif(btrim(source), '') is not null
  )
);

comment on table public.charge_rate_presets is
  'Ready-made rates a restaurant can pick. Picking one copies its numbers; changing a preset later never changes a branch.';

create trigger charge_rate_presets_set_updated_at before update on public.charge_rate_presets
  for each row execute function public.set_updated_at();
create trigger charge_rate_presets_audit after insert or update on public.charge_rate_presets
  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 3. Saving and cancelling a branch's rates
-- -----------------------------------------------------------------------------
-- p_starts_on empty = today at the branch. Returns the id of the new line.
create function public.set_branch_charge_rates(
  p_branch_id        uuid,
  p_service_percent  numeric,
  p_tax_percent      numeric,
  p_starts_on        date default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  b        public.branches := authz.open_branch_for_change(p_branch_id, 'charges.manage');
  v_today  date := (now() at time zone b.time_zone)::date;
  v_start  date := coalesce(p_starts_on, v_today);
  v_id     uuid;
begin
  if public.is_valid_percent(p_service_percent) is not true
     or public.is_valid_percent(p_tax_percent) is not true then
    raise exception 'Rates must be from 0 to 100 percent, with at most 3 decimals'
      using errcode = 'invalid_parameter_value';
  end if;
  if v_start < v_today then
    raise exception 'New rates can start today or later' using errcode = 'invalid_parameter_value';
  end if;
  -- Rule 4. open_branch_for_change() locked the branch, so this is safe.
  if v_start > v_today and exists (
       select 1 from public.branch_charge_rates r
       where r.branch_id = b.id and r.starts_on = v_start and r.cancelled_at is null) then
    raise exception 'Another change is already planned for this date. Cancel it first'
      using errcode = 'check_violation';
  end if;

  insert into public.branch_charge_rates (customer_id, brand_id, branch_id, service_percent, tax_percent, starts_on)
  values (b.customer_id, b.brand_id, b.id, p_service_percent, p_tax_percent, v_start)
  returning id into v_id;

  perform authz.log_branch_change(b, 'charge_rate.set', 'branch_charge_rates', v_id, null,
    jsonb_build_object('service_percent', p_service_percent, 'tax_percent', p_tax_percent, 'starts_on', v_start));
  return v_id;
end;
$$;

create function public.cancel_branch_charge_rates(p_rate_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r  public.branch_charge_rates%rowtype;
  b  public.branches%rowtype;
begin
  select * into r from public.branch_charge_rates where id = p_rate_id;
  if not found then
    raise exception 'Rates not found' using errcode = 'no_data_found';
  end if;
  b := authz.open_branch_for_change(r.branch_id, 'charges.manage');
  if r.starts_on <= (now() at time zone b.time_zone)::date then
    raise exception 'These rates have already started. Add new ones instead' using errcode = 'invalid_parameter_value';
  end if;
  update public.branch_charge_rates set cancelled_at = now(), cancelled_by = auth.uid()
  where id = r.id and cancelled_at is null;
  if not found then
    raise exception 'This change was already cancelled' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.log_branch_change(b, 'charge_rate.cancelled', 'branch_charge_rates', r.id,
    jsonb_build_object('service_percent', r.service_percent, 'tax_percent', r.tax_percent, 'starts_on', r.starts_on), null);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Reading and calculating
-- -----------------------------------------------------------------------------
-- The line that counts at a branch on a date (empty = today there). No row =
-- the branch has no rates yet and is not ready to take orders. Runs with the
-- caller's own rights.
create function public.branch_rates_on(p_branch_id uuid, p_on date default null)
returns setof public.branch_charge_rates
language sql
stable
set search_path = ''
as $$
  select r.*
  from public.branch_charge_rates r
  join public.branches b on b.id = r.branch_id
  where r.branch_id = p_branch_id
    and r.cancelled_at is null
    and r.starts_on <= coalesce(p_on, (now() at time zone b.time_zone)::date)
  order by r.starts_on desc, r.line_no desc
  limit 1;
$$;

-- Plain arithmetic, no data access. p_decimals: 3 for JOD, 2 for most others.
create function public.calculate_charges(
  p_subtotal         numeric,
  p_service_percent  numeric,
  p_tax_percent      numeric,
  p_decimals         int default 3,
  out service_charge numeric,
  out tax            numeric,
  out total          numeric
)
language plpgsql
immutable
set search_path = ''
as $$
begin
  service_charge := round(p_subtotal * p_service_percent / 100, p_decimals);
  tax            := round((p_subtotal + service_charge) * p_tax_percent / 100, p_decimals);
  total          := round(p_subtotal + service_charge + tax, p_decimals);
end;
$$;

revoke all on function
  public.set_branch_charge_rates(uuid, numeric, numeric, date),
  public.cancel_branch_charge_rates(uuid),
  public.branch_rates_on(uuid, date),
  public.calculate_charges(numeric, numeric, numeric, int)
  from public, anon;
grant execute on function
  public.set_branch_charge_rates(uuid, numeric, numeric, date),
  public.cancel_branch_charge_rates(uuid),
  public.branch_rates_on(uuid, date),
  public.calculate_charges(numeric, numeric, numeric, int)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 5. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.branch_charge_rates enable row level security;
alter table public.charge_rate_presets enable row level security;

revoke all on table public.branch_charge_rates, public.charge_rate_presets from anon, authenticated;
grant select on table public.branch_charge_rates, public.charge_rate_presets to authenticated;

-- branch_charge_rates: read only. The two functions above write it.
create policy branch_charge_rates_select on public.branch_charge_rates
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));

grant insert (country, city, name_en, name_ar, service_percent, tax_percent, source, confirmed_on)
  on public.charge_rate_presets to authenticated;
grant update (country, city, name_en, name_ar, service_percent, tax_percent, source, confirmed_on, archived_at)
  on public.charge_rate_presets to authenticated;

create policy charge_rate_presets_select on public.charge_rate_presets
  for select to authenticated
  using ((confirmed_on is not null and archived_at is null)
         or authz.has_permission('rate_preset.manage', null, null, null));
create policy charge_rate_presets_insert on public.charge_rate_presets
  for insert to authenticated
  with check (authz.has_permission('rate_preset.manage', null, null, null));
create policy charge_rate_presets_update on public.charge_rate_presets
  for update to authenticated
  using (authz.has_permission('rate_preset.manage', null, null, null))
  with check (authz.has_permission('rate_preset.manage', null, null, null));
