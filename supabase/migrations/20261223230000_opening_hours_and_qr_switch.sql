-- =============================================================================
-- Migration: opening hours, special days and the QR ordering switch
--            (Phase 3, step 3)
-- =============================================================================
--   special_days              dates with different hours, e.g. Ramadan or Eid
--   opening_hours             the open periods of a normal week or special day
--   branch_ordering_settings  QR ordering on/off, pause, last order time
--
-- Spec: docs/phase-3/restaurant-setup-spec.md
--
-- How "is it open?" is decided, see branch_open_until():
--   * All times are in the branch's own time zone.
--   * If a special day covers a date, only the special day counts for it.
--     Otherwise the normal hours of that weekday count.
--   * A period belongs to the day it STARTS. Closing at or before the opening
--     time means the next day: Thursday 18:00 to 01:00 ends on Friday at
--     01:00, even when Friday itself is closed. 00:00 to 00:00 is a full day.
--   * QR ordering stops some minutes before closing (decision 6: 30 at first).
--     When one period runs straight into the next, that is not a closing.
--
-- Who may do what:
--   * See everything here ('setup.view'): every role, inside its own place.
--   * Hours, special days, last order time ('hours.manage') and the switch
--     ('qr_ordering.manage'): Owner, Administrator, the Brand Manager of that
--     brand and the Branch Manager of that branch.
--   * A suspended customer is read-only (Phase 1 rule, inside has_permission).
--
-- The app can only READ these tables. All changes go through the functions
-- below, because one save touches several rows that must agree. Each function
-- checks the caller, locks the branch's settings row so two people saving at
-- once take turns, and writes one clear audit log entry.
--
-- Rules:
--   1. Periods of one week, or of one special day, never overlap.
--   2. Two special days of one branch never cover the same date.
--   3. Every branch has exactly one settings row, with QR ordering OFF at
--      first. Existing branches get theirs here.
--   4. A timed pause ends by itself, by comparing times (no background job).
--
-- Error codes the app can show:
--   42501 not allowed   P0002 not found   22023 invalid input
--   23514 broken rule (overlap)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------
create table public.special_days (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  name_en      text check (length(name_en) <= 100),
  name_ar      text check (length(name_ar) <= 100),
  starts_on    date not null,
  ends_on      date not null,          -- the last day, included
  is_closed    boolean not null,       -- false = open, with its own hours
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint special_days_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint special_days_dates_valid check (ends_on >= starts_on and ends_on - starts_on <= 366),
  constraint special_days_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint special_days_id_branch_key unique (id, branch_id)
);

create index special_days_branch_dates_idx on public.special_days (branch_id, starts_on);
create index special_days_customer_id_idx on public.special_days (customer_id);

comment on table public.special_days is
  'One date or range when a branch is closed or has different hours. Replaces the normal hours on those dates.';

create table public.opening_hours (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  branch_id       uuid not null,
  special_day_id  uuid,                -- empty = the normal week
  weekday         smallint check (weekday between 1 and 7),   -- 1 = Monday ... 7 = Sunday (ISO)
  opens_at        time not null check (opens_at < '24:00' and extract(second from opens_at) = 0),
  closes_at       time not null check (closes_at < '24:00' and extract(second from closes_at) = 0),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,

  -- A normal period names its weekday. A special day's periods apply to every
  -- date it covers.
  constraint opening_hours_weekday_or_special check ((weekday is null) = (special_day_id is not null)),
  constraint opening_hours_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint opening_hours_special_day_fkey
    foreign key (special_day_id, branch_id) references public.special_days (id, branch_id) on delete cascade
);

create index opening_hours_branch_idx on public.opening_hours (branch_id, weekday);
create index opening_hours_special_day_idx on public.opening_hours (special_day_id);
create index opening_hours_customer_id_idx on public.opening_hours (customer_id);

comment on table public.opening_hours is
  'One open period, e.g. Thursday 18:00 to 01:00. Closing at or before the opening time means the next day.';

create table public.branch_ordering_settings (
  id                  uuid primary key default gen_random_uuid(),
  customer_id         uuid not null references public.customers (id) on delete restrict,
  brand_id            uuid not null,
  branch_id           uuid not null unique,
  qr_ordering_on      boolean not null default false,
  paused_at           timestamptz,     -- empty = not paused
  paused_until        timestamptz,     -- empty while paused = until someone resumes
  pause_reason        text check (length(pause_reason) <= 200),
  paused_by           uuid references auth.users (id) on delete set null,
  last_order_minutes  int not null default 30 check (last_order_minutes between 0 and 240),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid default auth.uid() references auth.users (id) on delete set null,

  constraint branch_ordering_settings_pause_valid check (
    (paused_at is not null and qr_ordering_on)
    or (paused_at is null and paused_until is null and pause_reason is null and paused_by is null)
  ),
  constraint branch_ordering_settings_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict
);

create index branch_ordering_settings_customer_id_idx on public.branch_ordering_settings (customer_id);

comment on table public.branch_ordering_settings is
  'One row per branch: QR ordering on/off, the current pause, and how long before closing QR ordering stops.';

create trigger special_days_set_updated_at before update on public.special_days
  for each row execute function public.set_updated_at();
create trigger opening_hours_set_updated_at before update on public.opening_hours
  for each row execute function public.set_updated_at();
create trigger branch_ordering_settings_set_updated_at before update on public.branch_ordering_settings
  for each row execute function public.set_updated_at();
create trigger special_days_lock_customer before update of customer_id on public.special_days
  for each row execute function public.prevent_customer_id_change();
create trigger opening_hours_lock_customer before update of customer_id on public.opening_hours
  for each row execute function public.prevent_customer_id_change();
create trigger branch_ordering_settings_lock_customer before update of customer_id on public.branch_ordering_settings
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- 2. Rule 3: every branch has its settings row
-- -----------------------------------------------------------------------------
create function authz.create_branch_ordering_settings()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.branch_ordering_settings (customer_id, brand_id, branch_id)
  values (new.customer_id, new.brand_id, new.id);
  return null;
end;
$$;

revoke all on function authz.create_branch_ordering_settings() from public, anon, authenticated;

create trigger branches_create_ordering_settings after insert on public.branches
  for each row execute function authz.create_branch_ordering_settings();

insert into public.branch_ordering_settings (customer_id, brand_id, branch_id)
select b.customer_id, b.brand_id, b.id from public.branches b;

-- -----------------------------------------------------------------------------
-- 3. Shared helpers (not callable from the app)
-- -----------------------------------------------------------------------------
-- Check the caller, lock the branch's settings row, return the branch.
create function authz.open_branch_for_change(p_branch_id uuid, p_permission text)
returns public.branches
language plpgsql
security definer
set search_path = ''
as $$
declare
  b  public.branches%rowtype;
begin
  perform authz.require_login();
  select * into b from public.branches where id = p_branch_id;
  -- A branch you may not see gets the same answer as one that does not exist.
  if not found or not authz.has_permission('setup.view', b.customer_id, b.brand_id, b.id) then
    raise exception 'Branch not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission(p_permission, b.customer_id, b.brand_id, b.id) then
    raise exception 'You are not allowed to change this branch' using errcode = 'insufficient_privilege';
  end if;
  if authz.place_is_archived(b.customer_id, b.brand_id, b.id) then
    raise exception 'This branch is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform 1 from public.branch_ordering_settings where branch_id = b.id for update;
  return b;
end;
$$;

create function authz.log_branch_change(b public.branches, p_action text, p_table text, p_row_id uuid, p_old jsonb, p_new jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (auth.uid(), p_action, b.customer_id, b.brand_id, b.id, p_table, p_row_id::text, p_old, p_new);
$$;

-- The saved periods as JSON, in order: the normal week, or one special day.
create function authz.hours_as_json(p_branch_id uuid, p_special_day_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
           'weekday', h.weekday,
           'opens_at', to_char(h.opens_at, 'HH24:MI'),
           'closes_at', to_char(h.closes_at, 'HH24:MI')))
         order by h.weekday, h.opens_at), '[]')
  from public.opening_hours h
  where h.branch_id = p_branch_id and h.special_day_id is not distinct from p_special_day_id;
$$;

-- Replace all periods of the normal week (p_special_day_id empty) or of one
-- special day. p_periods: [{"weekday": 4, "opens_at": "18:00", "closes_at": "01:00"}, ...]
-- p_cycle_minutes: after how long the pattern repeats (a week, a day, or 0 =
-- never), so a late Sunday period is compared with early Monday too.
create function authz.replace_hours(b public.branches, p_special_day_id uuid, p_periods jsonb, p_cycle_minutes int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cycle  int := case when p_cycle_minutes = 0 then 1000000 else p_cycle_minutes end;
begin
  if p_periods is null or jsonb_typeof(p_periods) <> 'array' or jsonb_array_length(p_periods) > 50 then
    raise exception 'Opening hours must be a list of at most 50 periods' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_periods) as x (weekday smallint, opens_at time, closes_at time)
             where x.opens_at is null or x.closes_at is null
                or (x.weekday is null) <> (p_special_day_id is not null)
                or x.weekday not between 1 and 7) then
    raise exception 'Every period needs a day, an opening time and a closing time'
      using errcode = 'invalid_parameter_value';
  end if;

  delete from public.opening_hours h
  where h.branch_id = b.id and h.special_day_id is not distinct from p_special_day_id;
  insert into public.opening_hours (customer_id, brand_id, branch_id, special_day_id, weekday, opens_at, closes_at)
  select b.customer_id, b.brand_id, b.id, p_special_day_id, x.weekday, x.opens_at,
         case when x.closes_at = '24:00' then '00:00' else x.closes_at end
  from jsonb_to_recordset(p_periods) as x (weekday smallint, opens_at time, closes_at time);

  -- Rule 1. Each period as "start minute + length"; two overlap when one
  -- starts before the other has finished, also around the end of the cycle.
  if exists (
    with p as (
      select h.id,
             (coalesce(h.weekday, 1) - 1) * 1440 + (extract(epoch from h.opens_at) / 60)::int as start_min,
             case when h.closes_at > h.opens_at
                  then (extract(epoch from h.closes_at - h.opens_at) / 60)::int
                  else (extract(epoch from h.closes_at - h.opens_at) / 60)::int + 1440 end as len
      from public.opening_hours h
      where h.branch_id = b.id and h.special_day_id is not distinct from p_special_day_id
    )
    select 1 from p p1 join p p2 on p1.id <> p2.id
    where mod(p2.start_min - p1.start_min + v_cycle, v_cycle) < p1.len
  ) then
    raise exception 'Two opening periods overlap' using errcode = 'check_violation';
  end if;
end;
$$;

revoke all on function
  authz.open_branch_for_change(uuid, text),
  authz.log_branch_change(public.branches, text, text, uuid, jsonb, jsonb),
  authz.hours_as_json(uuid, uuid),
  authz.replace_hours(public.branches, uuid, jsonb, int)
  from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. Saving hours and special days
-- -----------------------------------------------------------------------------
-- Save the whole normal week at once. A weekday with no period is closed.
create function public.set_opening_hours(p_branch_id uuid, p_periods jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b      public.branches := authz.open_branch_for_change(p_branch_id, 'hours.manage');
  v_old  jsonb := authz.hours_as_json(p_branch_id, null);
  v_new  jsonb;
begin
  perform authz.replace_hours(b, null, p_periods, 7 * 1440);
  v_new := authz.hours_as_json(b.id, null);
  if v_new <> v_old then
    perform authz.log_branch_change(b, 'opening_hours.updated', 'opening_hours', b.id,
      jsonb_build_object('periods', v_old), jsonb_build_object('periods', v_new));
  end if;
end;
$$;

-- Create a special day (p_special_day_id empty) or change one. Returns its id.
-- p_periods is ignored when the branch is closed on those dates.
create function public.save_special_day(
  p_branch_id       uuid,
  p_special_day_id  uuid,
  p_name_en         text,
  p_name_ar         text,
  p_starts_on       date,
  p_ends_on         date,
  p_is_closed       boolean,
  p_periods         jsonb default '[]'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  b       public.branches := authz.open_branch_for_change(p_branch_id, 'hours.manage');
  v_id    uuid := p_special_day_id;
  v_old   jsonb;
  v_new   jsonb;
begin
  if p_starts_on is null or p_ends_on is null or p_is_closed is null then
    raise exception 'A special day needs its dates, and whether the branch is closed'
      using errcode = 'invalid_parameter_value';
  end if;
  if not p_is_closed and coalesce(jsonb_array_length(p_periods), 0) = 0 then
    raise exception 'Add at least one opening period, or mark the day as closed'
      using errcode = 'invalid_parameter_value';
  end if;

  if v_id is not null then
    select jsonb_build_object('name_en', s.name_en, 'name_ar', s.name_ar, 'starts_on', s.starts_on,
                              'ends_on', s.ends_on, 'is_closed', s.is_closed,
                              'periods', authz.hours_as_json(b.id, s.id))
    into v_old from public.special_days s where s.id = v_id and s.branch_id = b.id;
    if not found then
      raise exception 'Special day not found' using errcode = 'no_data_found';
    end if;
  end if;

  -- Rule 2. The lock taken above makes this check safe.
  if exists (select 1 from public.special_days s
             where s.branch_id = b.id and s.id is distinct from v_id
               and s.starts_on <= p_ends_on and s.ends_on >= p_starts_on) then
    raise exception 'Another special day already covers one of these dates' using errcode = 'check_violation';
  end if;

  if v_id is null then
    insert into public.special_days (customer_id, brand_id, branch_id, name_en, name_ar, starts_on, ends_on, is_closed)
    values (b.customer_id, b.brand_id, b.id, p_name_en, p_name_ar, p_starts_on, p_ends_on, p_is_closed)
    returning id into v_id;
  else
    update public.special_days
    set name_en = p_name_en, name_ar = p_name_ar, starts_on = p_starts_on, ends_on = p_ends_on, is_closed = p_is_closed
    where id = v_id;
  end if;

  perform authz.replace_hours(b, v_id, case when p_is_closed then '[]'::jsonb else p_periods end,
                              case when p_starts_on = p_ends_on then 0 else 1440 end);

  v_new := jsonb_build_object('name_en', p_name_en, 'name_ar', p_name_ar, 'starts_on', p_starts_on,
                              'ends_on', p_ends_on, 'is_closed', p_is_closed,
                              'periods', authz.hours_as_json(b.id, v_id));
  if v_new is distinct from v_old then
    perform authz.log_branch_change(b, case when v_old is null then 'special_day.created' else 'special_day.updated' end,
                                    'special_days', v_id, v_old, v_new);
  end if;
  return v_id;
end;
$$;

create function public.remove_special_day(p_special_day_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s  public.special_days%rowtype;
  b  public.branches%rowtype;
begin
  select * into s from public.special_days where id = p_special_day_id;
  if not found then
    raise exception 'Special day not found' using errcode = 'no_data_found';
  end if;
  b := authz.open_branch_for_change(s.branch_id, 'hours.manage');
  perform authz.log_branch_change(b, 'special_day.removed', 'special_days', s.id,
    jsonb_build_object('name_en', s.name_en, 'name_ar', s.name_ar, 'starts_on', s.starts_on, 'ends_on', s.ends_on,
                       'is_closed', s.is_closed, 'periods', authz.hours_as_json(b.id, s.id)), null);
  delete from public.special_days where id = s.id;   -- its periods go with it
end;
$$;

create function public.set_last_order_minutes(p_branch_id uuid, p_minutes int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b      public.branches := authz.open_branch_for_change(p_branch_id, 'hours.manage');
  v_old  int;
begin
  if p_minutes is null or p_minutes not between 0 and 240 then
    raise exception 'Last order time must be 0 to 240 minutes before closing' using errcode = 'invalid_parameter_value';
  end if;
  select last_order_minutes into v_old from public.branch_ordering_settings where branch_id = b.id;
  if v_old <> p_minutes then
    update public.branch_ordering_settings set last_order_minutes = p_minutes where branch_id = b.id;
    perform authz.log_branch_change(b, 'opening_hours.last_order_changed', 'branch_ordering_settings', b.id,
      jsonb_build_object('last_order_minutes', v_old), jsonb_build_object('last_order_minutes', p_minutes));
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. The QR ordering switch
-- -----------------------------------------------------------------------------
-- Turning it on or off also ends any pause.
create function public.set_qr_ordering(p_branch_id uuid, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b      public.branches := authz.open_branch_for_change(p_branch_id, 'qr_ordering.manage');
  v_old  boolean;
begin
  if p_on is null then
    raise exception 'Choose on or off' using errcode = 'invalid_parameter_value';
  end if;
  select qr_ordering_on into v_old from public.branch_ordering_settings where branch_id = b.id;
  if v_old <> p_on then
    update public.branch_ordering_settings
    set qr_ordering_on = p_on, paused_at = null, paused_until = null, pause_reason = null, paused_by = null
    where branch_id = b.id;
    perform authz.log_branch_change(b, case when p_on then 'qr_ordering.turned_on' else 'qr_ordering.turned_off' end,
                                    'branch_ordering_settings', b.id, null, null);
  end if;
end;
$$;

-- p_minutes: 15, 30 or 60; empty = until someone resumes. Pausing again
-- replaces the current pause.
create function public.pause_qr_ordering(p_branch_id uuid, p_minutes int default null, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b         public.branches := authz.open_branch_for_change(p_branch_id, 'qr_ordering.manage');
  v_reason  text := nullif(btrim(coalesce(p_reason, '')), '');
  v_until   timestamptz := now() + make_interval(mins => p_minutes);
begin
  if p_minutes is not null and p_minutes not in (15, 30, 60) then
    raise exception 'Pause for 15, 30 or 60 minutes, or until you resume' using errcode = 'invalid_parameter_value';
  end if;
  if length(v_reason) > 200 then
    raise exception 'The reason can be at most 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  update public.branch_ordering_settings
  set paused_at = now(), paused_until = v_until, pause_reason = v_reason, paused_by = auth.uid()
  where branch_id = b.id and qr_ordering_on;
  if not found then
    raise exception 'QR ordering is off at this branch' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.log_branch_change(b, 'qr_ordering.paused', 'branch_ordering_settings', b.id, null,
    jsonb_build_object('minutes', p_minutes, 'paused_until', v_until, 'reason', v_reason));
end;
$$;

create function public.resume_qr_ordering(p_branch_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b         public.branches := authz.open_branch_for_change(p_branch_id, 'qr_ordering.manage');
  v_active  boolean;
begin
  select paused_at is not null and (paused_until is null or paused_until > now()) into v_active
  from public.branch_ordering_settings where branch_id = b.id;
  update public.branch_ordering_settings
  set paused_at = null, paused_until = null, pause_reason = null, paused_by = null
  where branch_id = b.id and paused_at is not null;
  if v_active then   -- a timed pause that already ended needs no entry
    perform authz.log_branch_change(b, 'qr_ordering.resumed', 'branch_ordering_settings', b.id, null, null);
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Is it open?
-- -----------------------------------------------------------------------------
-- These run with the caller's own rights, so they only answer for branches
-- the caller may see. Phase 4 decides how guests get the answer.

-- When does the period that is open at this moment end? Empty = closed.
create function public.branch_open_until(p_branch_id uuid, p_at timestamptz default now())
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_tz    text;
  v_from  timestamptz := p_at;
  v_end   timestamptz;
  v_last  timestamptz;
begin
  select time_zone into v_tz from public.branches where id = p_branch_id;
  -- Follow periods that run straight into each other, for a branch that never
  -- closes. Eight steps reach further than any last order time.
  for i in 1..8 loop
    select max(p.ends) into v_end
    from (
      select (d.day + h.opens_at) at time zone v_tz as starts,
             (d.day + h.closes_at + case when h.closes_at <= h.opens_at then interval '1 day' else interval '0' end)
               at time zone v_tz as ends
      -- A period that started yesterday can still be running.
      from (select (v_from at time zone v_tz)::date - n as day from generate_series(0, 1) as n) d
      left join public.special_days s
        on s.branch_id = p_branch_id and d.day between s.starts_on and s.ends_on
      join public.opening_hours h
        on h.branch_id = p_branch_id
       and case when s.id is null then h.weekday = extract(isodow from d.day)
                else h.special_day_id = s.id end
    ) p
    where p.starts <= v_from and v_from < p.ends;
    exit when v_end is null;
    v_last := v_end;
    v_from := v_end;
  end loop;
  return v_last;
end;
$$;

-- One word for the screens:
--   off | paused | closed | last_order_passed | open     (empty = not found)
create function public.qr_ordering_status(p_branch_id uuid, p_at timestamptz default now())
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when not s.qr_ordering_on then 'off'
    when s.paused_at <= p_at and (s.paused_until is null or s.paused_until > p_at) then 'paused'
    when o.until is null then 'closed'
    when p_at >= o.until - make_interval(mins => s.last_order_minutes) then 'last_order_passed'
    else 'open'
  end
  from public.branch_ordering_settings s
  cross join lateral (select public.branch_open_until(s.branch_id, p_at) as until) o
  where s.branch_id = p_branch_id;
$$;

revoke all on function
  public.set_opening_hours(uuid, jsonb),
  public.save_special_day(uuid, uuid, text, text, date, date, boolean, jsonb),
  public.remove_special_day(uuid),
  public.set_last_order_minutes(uuid, int),
  public.set_qr_ordering(uuid, boolean),
  public.pause_qr_ordering(uuid, int, text),
  public.resume_qr_ordering(uuid),
  public.branch_open_until(uuid, timestamptz),
  public.qr_ordering_status(uuid, timestamptz)
  from public, anon;
grant execute on function
  public.set_opening_hours(uuid, jsonb),
  public.save_special_day(uuid, uuid, text, text, date, date, boolean, jsonb),
  public.remove_special_day(uuid),
  public.set_last_order_minutes(uuid, int),
  public.set_qr_ordering(uuid, boolean),
  public.pause_qr_ordering(uuid, int, text),
  public.resume_qr_ordering(uuid),
  public.branch_open_until(uuid, timestamptz),
  public.qr_ordering_status(uuid, timestamptz)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 7. Row Level Security: read only
-- -----------------------------------------------------------------------------
alter table public.special_days             enable row level security;
alter table public.opening_hours            enable row level security;
alter table public.branch_ordering_settings enable row level security;

revoke all on table public.special_days, public.opening_hours, public.branch_ordering_settings
  from anon, authenticated;
grant select on table public.special_days, public.opening_hours, public.branch_ordering_settings
  to authenticated;

create policy special_days_select on public.special_days
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy opening_hours_select on public.opening_hours
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
create policy branch_ordering_settings_select on public.branch_ordering_settings
  for select to authenticated
  using (authz.has_permission('setup.view', customer_id, brand_id, branch_id));
