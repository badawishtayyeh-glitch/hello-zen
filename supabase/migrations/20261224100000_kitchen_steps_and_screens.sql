-- =============================================================================
-- Migration: kitchen steps, cancelling, sold out by staff, paired screens
-- (Phase 4, step 2)
-- =============================================================================
-- After step 1 an item is "sent". This step moves it on:
--
--   sent > preparing > ready     the kitchen (a person or a paired screen)
--   ready > served               a waiter or cashier
--   any of these, one step back  the same people, for a wrong tap
--   > cancelled                  see rule 2
--
-- New table: branch_devices, one kitchen tablet or monitor of a branch.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
--
-- Tools for signed-in staff (each re-checks the caller):
--   kitchen_items(branch, station)            what the kitchen must do now
--   move_order_items(items, from, to)         kitchen.work, or orders.take to serve
--   cancel_order_items(items, reason)         orders.take / orders.cancel_started
--   set_sold_out(branch, product, option, y)  sold_out.manage (new permission)
--   add_kitchen_screen, change_kitchen_screen, new_screen_code,
--   disconnect_screen                         order_setup.manage
--
-- Tools for a paired screen, which has no login, only its key:
--   pair_screen(code)     the code from the manager > the screen's own key
--   screen_work(key), screen_move_items(key, ...),
--   screen_dishes(key), screen_set_sold_out(key, ...)
--
-- Rules enforced by the database itself:
--   1. Whoever moves an item says which step they saw. If someone else was
--      faster, nothing changes and they are told. Tapping twice is harmless.
--   2. Until the kitchen starts, waiters and cashiers may cancel. Afterwards
--      only Branch Managers and above. A reason is required, except for a
--      Pager order that is not paid yet. Every cancellation goes to the audit
--      log. A cancelled item stays cancelled.
--   3. After a table is freed, its items no longer change.
--   4. A pairing code works once and for 10 minutes. The database keeps only
--      scrambled forms (SHA-256) of codes and keys, so nobody can read them
--      back, and the app cannot read even those.
--   5. A screen can only do kitchen work, only at its own branch and, if it
--      was given a station, only for that station. It never sees prices.
--   6. A disconnected screen stops at once. A wrong, old or invented key
--      always gets the same answer.
--   7. A station cannot be archived while a screen or unfinished items use it.
--
-- NOT in this step: guests cancelling (4), Paid and Collected (6).
--
-- Error codes the app can show:
--   42501 not allowed / screen not connected   P0002 not found
--   22023 invalid input   23514 broken rule (DETAIL = the item's id)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Permission to mark dishes sold out (hiding dishes stays with managers)
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('sold_out.manage', 'Mark dishes and options sold out at a branch, and available again');

insert into public.role_permissions (role_id, permission_id)
select r, 'sold_out.manage'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'brand_manager',
                  'branch_manager', 'cashier', 'waiter', 'kitchen_staff']) as r;

-- -----------------------------------------------------------------------------
-- 2. Screens
-- -----------------------------------------------------------------------------
create table public.branch_devices (
  id                    uuid primary key default gen_random_uuid(),
  customer_id           uuid not null references public.customers (id) on delete restrict,
  brand_id              uuid not null,
  branch_id             uuid not null,
  name                  text not null check (length(btrim(name)) between 1 and 60),
  station_id            uuid,          -- empty = all stations (the supervisor view)
  pair_code_hash        text unique,   -- rule 4
  pair_code_expires_at  timestamptz,
  key_hash              text unique,   -- empty = not connected
  paired_at             timestamptz,
  last_seen_at          timestamptz,
  disconnected_at       timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default auth.uid() references auth.users (id) on delete set null,

  constraint branch_devices_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint branch_devices_station_fkey
    foreign key (station_id, branch_id) references public.kitchen_stations (id, branch_id) on delete restrict,
  constraint branch_devices_id_branch_key unique (id, branch_id),
  constraint branch_devices_code_expires check ((pair_code_hash is null) = (pair_code_expires_at is null))
);

create index branch_devices_branch_idx on public.branch_devices (branch_id);
create index branch_devices_customer_id_idx on public.branch_devices (customer_id);

comment on table public.branch_devices is
  'Kitchen tablets and monitors of a branch. Each is paired once by a manager and has no login.';

create trigger branch_devices_set_updated_at before update on public.branch_devices
  for each row execute function public.set_updated_at();

-- Which screen did it, in the history of an order.
alter table public.order_events add column device_id uuid;
alter table public.order_events
  add constraint order_events_device_fkey
  foreign key (device_id, branch_id) references public.branch_devices (id, branch_id) on delete restrict;

-- Items cancelled a moment ago are still shown to the kitchen.
create index order_items_cancelled_idx on public.order_items (branch_id, status_changed_at)
  where status = 'cancelled';

-- Rule 7.
create function authz.check_station_is_unused()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.archived_at is not null and old.archived_at is null then
    if exists (select 1 from public.branch_devices d where d.station_id = new.id and d.disconnected_at is null) then
      raise exception 'A kitchen screen shows this station. Change or disconnect the screen first'
        using errcode = 'check_violation';
    end if;
    if exists (
         select 1 from public.order_items i
         join public.orders o on o.id = i.order_id
         join public.branches b on b.id = i.branch_id
         left join public.table_sessions s on s.id = o.table_session_id
         where i.branch_id = new.branch_id and i.station_id = new.id and i.status in ('sent', 'preparing', 'ready')
           and s.closed_at is null
           and coalesce(s.business_date, o.business_date) >= authz.business_date(b.time_zone, now())) then
      raise exception 'This station still has items to finish' using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function authz.check_station_is_unused() from public, anon, authenticated;
create trigger kitchen_stations_check_unused before update of archived_at on public.kitchen_stations
  for each row execute function authz.check_station_is_unused();

-- -----------------------------------------------------------------------------
-- 3. Moving and cancelling items
-- -----------------------------------------------------------------------------
-- As in step 1, now also remembering the screen. A screen acts for itself, not
-- for whoever may be signed in on the same tablet.
drop function authz.log_order_event(public.branches, text, uuid, uuid, uuid, jsonb);
create function authz.log_order_event(
  b public.branches, p_event text, p_session_id uuid, p_order_id uuid, p_item_id uuid, p_details jsonb,
  p_device_id uuid default null
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.order_events
    (customer_id, brand_id, branch_id, table_session_id, order_id, order_item_id, event, details, actor_user_id, device_id)
  values (b.customer_id, b.brand_id, b.id, p_session_id, p_order_id, p_item_id, p_event, p_details,
          case when p_device_id is null then auth.uid() end, p_device_id);
$$;

-- The branch of a list of items, after checking the caller there.
create function authz.open_branch_of_items(p_item_ids uuid[], p_permission text)
returns public.branches
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_branch_id  uuid;
begin
  perform authz.require_login();
  select i.branch_id into v_branch_id from public.order_items i where i.id = p_item_ids[1];
  begin
    return authz.open_branch_for_orders(v_branch_id, p_permission);
  exception when no_data_found then
    raise exception 'Item not found' using errcode = 'no_data_found';
  end;
end;
$$;

-- The items to change, after taking the branch's turn (see step 1). Items of
-- another branch or station do not exist for the caller.
create function authz.lock_items(b public.branches, p_item_ids uuid[], p_station_id uuid)
returns table (id uuid, order_id uuid, order_no int, table_session_id uuid, status text,
               name_en text, name_ar text, quantity int)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count  int := (select count(distinct x) from unnest(p_item_ids) as x);
begin
  if v_count not between 1 and 50 then
    raise exception 'Choose 1 to 50 items' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.lock_branch_orders(b.id);
  if v_count <> (select count(*) from public.order_items i
                 where i.id = any (p_item_ids) and i.branch_id = b.id
                   and (p_station_id is null or i.station_id = p_station_id)) then
    raise exception 'Item not found' using errcode = 'no_data_found';
  end if;
  if exists (select 1 from public.order_items i
             join public.orders o on o.id = i.order_id
             join public.table_sessions s on s.id = o.table_session_id
             where i.id = any (p_item_ids) and s.closed_at is not null) then
    raise exception 'This table was already freed' using errcode = 'check_violation';   -- rule 3
  end if;
  return query
    select i.id, i.order_id, o.order_no, o.table_session_id, i.status, i.name_en, i.name_ar, i.quantity
    from public.order_items i join public.orders o on o.id = i.order_id
    where i.id = any (p_item_ids)
    order by i.created_at, i.line_no;
end;
$$;

-- Who may make this step: the permission needed, or empty if no such step.
create function authz.permission_for_step(p_from text, p_to text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when (p_from, p_to) in (('sent', 'preparing'), ('preparing', 'ready'),
                            ('preparing', 'sent'), ('ready', 'preparing')) then 'kitchen.work'
    when (p_from, p_to) in (('ready', 'served'), ('served', 'ready')) then 'orders.take'
  end;
$$;

-- All items move, or none.
create function authz.move_items(
  b public.branches, p_item_ids uuid[], p_from text, p_to text, p_station_id uuid, p_device_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  i  record;
begin
  for i in select * from authz.lock_items(b, p_item_ids, p_station_id) loop
    continue when i.status = p_to;   -- tapped twice
    if i.status <> p_from then
      raise exception 'Someone else already changed this item'
        using errcode = 'check_violation', detail = i.id::text;
    end if;
    update public.order_items set status = p_to, status_changed_at = now() where id = i.id;
    perform authz.log_order_event(b, 'item_moved', i.table_session_id, i.order_id, i.id,
      jsonb_build_object('from', p_from, 'to', p_to), p_device_id);
  end loop;
end;
$$;

create function public.move_order_items(p_item_ids uuid[], p_from text, p_to text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_permission  text := authz.permission_for_step(p_from, p_to);
begin
  if v_permission is null then
    raise exception 'An item cannot make this step' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.move_items(authz.open_branch_of_items(p_item_ids, v_permission), p_item_ids, p_from, p_to, null, null);
end;
$$;

-- Rule 2.
create function public.cancel_order_items(p_item_ids uuid[], p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b          public.branches := authz.open_branch_of_items(p_item_ids, 'orders.take');
  v_manager  boolean := authz.has_permission('orders.cancel_started', b.customer_id, b.brand_id, b.id);
  v_reason   text := nullif(btrim(p_reason), '');
  i          record;
begin
  if length(v_reason) > 200 then
    raise exception 'The reason can be at most 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  for i in select * from authz.lock_items(b, p_item_ids, null) loop
    continue when i.status = 'cancelled';
    if i.status not in ('waiting_payment', 'sent') and not v_manager then
      raise exception 'The kitchen has already started this item. Ask a manager to cancel it'
        using errcode = 'insufficient_privilege', detail = i.id::text;
    end if;
    if i.status <> 'waiting_payment' and v_reason is null then
      raise exception 'A reason is needed' using errcode = 'invalid_parameter_value';
    end if;
    update public.order_items set status = 'cancelled', status_changed_at = now() where id = i.id;
    perform authz.log_order_event(b, 'item_cancelled', i.table_session_id, i.order_id, i.id,
      jsonb_build_object('from', i.status, 'reason', v_reason));
    perform authz.log_branch_change(b, 'order_item.cancelled', 'order_items', i.id,
      jsonb_build_object('status', i.status),
      jsonb_build_object('status', 'cancelled', 'reason', v_reason, 'order_no', i.order_no,
                         'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', i.quantity));
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. What the kitchen must do now
-- -----------------------------------------------------------------------------
-- Oldest first, without prices. Station empty = all stations. Items cancelled
-- in the last 5 minutes are included, so the cook notices and stops. Items of
-- freed tables and earlier days are left out.
create function authz.kitchen_list(b public.branches, p_station_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_id', i.id, 'order_id', o.id, 'order_no', o.order_no, 'source', o.source,
           'batch_id', i.batch_id, 'table_name', t.name, 'guest_name', o.guest_name,
           'station_id', i.station_id, 'station_name_en', st.name_en, 'station_name_ar', st.name_ar,
           'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', i.quantity, 'note', i.note,
           'options', (select coalesce(jsonb_agg(jsonb_build_object(
                                'group_name_en', x.group_name_en, 'group_name_ar', x.group_name_ar,
                                'name_en', x.name_en, 'name_ar', x.name_ar) order by x.line_no), '[]')
                       from public.order_item_options x where x.order_item_id = i.id),
           'status', i.status, 'sent_at', i.created_at, 'status_changed_at', i.status_changed_at)
         order by i.created_at, o.order_no, i.line_no), '[]')
  from public.order_items i
  join public.orders o on o.id = i.order_id
  join public.kitchen_stations st on st.id = i.station_id
  left join public.table_sessions s on s.id = o.table_session_id
  left join public.dining_tables t on t.id = s.table_id
  where i.branch_id = b.id
    and (p_station_id is null or i.station_id = p_station_id)
    and s.closed_at is null
    and coalesce(s.business_date, o.business_date) >= authz.business_date(b.time_zone, now())
    and (i.status in ('sent', 'preparing', 'ready')
         or (i.status = 'cancelled' and i.status_changed_at > now() - interval '5 minutes'
             -- An unpaid Pager order was never in the kitchen.
             and not exists (select 1 from public.order_events e
                             where e.order_id = o.id and e.order_item_id = i.id
                               and e.event = 'item_cancelled' and e.details ->> 'from' = 'waiting_payment')));
$$;

create function public.kitchen_items(p_branch_id uuid, p_station_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return authz.kitchen_list(authz.open_branch_for_orders(p_branch_id, 'orders.view'), p_station_id);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Sold out
-- -----------------------------------------------------------------------------
-- The switch itself, its "last changed by" and its audit already exist (Phase 2).
create function authz.mark_sold_out(b public.branches, p_product_id uuid, p_option_id uuid, p_sold_out boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (p_product_id is null) = (p_option_id is null) or p_sold_out is null then
    raise exception 'Choose one dish or one option' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.products where id = p_product_id and brand_id = b.brand_id
                 union all
                 select 1 from public.options where id = p_option_id and brand_id = b.brand_id) then
    raise exception 'Dish not found' using errcode = 'no_data_found';
  end if;
  insert into public.branch_item_states as s (customer_id, brand_id, branch_id, product_id, option_id, sold_out)
  values (b.customer_id, b.brand_id, b.id, p_product_id, p_option_id, p_sold_out)
  on conflict on constraint branch_item_states_once
  do update set sold_out = excluded.sold_out where s.sold_out <> excluded.sold_out;
end;
$$;

create function public.set_sold_out(p_branch_id uuid, p_product_id uuid, p_option_id uuid, p_sold_out boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.mark_sold_out(authz.open_branch_for_orders(p_branch_id, 'sold_out.manage'),
                              p_product_id, p_option_id, p_sold_out);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Managers: adding, changing and disconnecting screens
-- -----------------------------------------------------------------------------
create function authz.scramble(p_secret text)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(sha256(convert_to(p_secret, 'UTF8')), 'hex');
$$;

-- Gives a screen a fresh pairing code and returns { screen_id, code, expires_at }.
-- 8 characters without look-alikes (no 0, O, 1, I, L).
create function authz.give_pair_code(p_device_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_random   bytea := sha256(uuid_send(gen_random_uuid()) || uuid_send(gen_random_uuid()));
  v_code     text;
  v_expires  timestamptz := now() + interval '10 minutes';
begin
  select string_agg(substr('23456789ABCDEFGHJKMNPQRSTUVWXYZ', get_byte(v_random, n) % 31 + 1, 1), '' order by n)
  into v_code from generate_series(0, 7) as n;
  update public.branch_devices
  set pair_code_hash = authz.scramble(v_code), pair_code_expires_at = v_expires
  where id = p_device_id;
  return jsonb_build_object('screen_id', p_device_id, 'code', v_code, 'expires_at', v_expires);
end;
$$;

create function authz.check_screen_station(b public.branches, p_station_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- "for share": the station cannot be archived meanwhile.
  perform 1 from public.kitchen_stations
  where id = p_station_id and branch_id = b.id and archived_at is null for share;
  if p_station_id is not null and not found then
    raise exception 'Station not found' using errcode = 'no_data_found';
  end if;
end;
$$;

create function authz.check_screen_name(p_name text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  if coalesce(length(btrim(p_name)), 0) not between 1 and 60 then
    raise exception 'A screen needs a name of at most 60 characters' using errcode = 'invalid_parameter_value';
  end if;
  return btrim(p_name);
end;
$$;

-- Checks the caller and returns the screen, locked, with its branch.
create function authz.open_screen_for_change(p_screen_id uuid, out d public.branch_devices, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.require_login();
  select x.* into d from public.branch_devices x where x.id = p_screen_id for update;
  begin
    b := authz.open_branch_for_orders(d.branch_id, 'order_setup.manage');
  exception when no_data_found then
    raise exception 'Screen not found' using errcode = 'no_data_found';
  end;
end;
$$;

create function public.add_kitchen_screen(p_branch_id uuid, p_name text, p_station_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b       public.branches := authz.open_branch_for_orders(p_branch_id, 'order_setup.manage');
  v_name  text := authz.check_screen_name(p_name);
  v_id    uuid;
begin
  perform authz.check_screen_station(b, p_station_id);
  insert into public.branch_devices (customer_id, brand_id, branch_id, name, station_id)
  values (b.customer_id, b.brand_id, b.id, v_name, p_station_id)
  returning id into v_id;
  perform authz.log_branch_change(b, 'kitchen_screen.created', 'branch_devices', v_id, null,
    jsonb_build_object('name', v_name, 'station_id', p_station_id));
  return authz.give_pair_code(v_id);
end;
$$;

create function public.change_kitchen_screen(p_screen_id uuid, p_name text, p_station_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x       record;
  v_name  text := authz.check_screen_name(p_name);
begin
  select * into x from authz.open_screen_for_change(p_screen_id);
  perform authz.check_screen_station(x.b, p_station_id);
  if v_name = (x.d).name and p_station_id is not distinct from (x.d).station_id then
    return;
  end if;
  update public.branch_devices set name = v_name, station_id = p_station_id where id = p_screen_id;
  perform authz.log_branch_change(x.b, 'kitchen_screen.updated', 'branch_devices', p_screen_id,
    jsonb_build_object('name', (x.d).name, 'station_id', (x.d).station_id),
    jsonb_build_object('name', v_name, 'station_id', p_station_id));
end;
$$;

-- To pair a new tablet in place of this one, or after the first code expired.
-- The old tablet stops at once.
create function public.new_screen_code(p_screen_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_screen_for_change(p_screen_id);
  -- The station may have been archived while the screen was disconnected.
  perform authz.check_screen_station(x.b, (x.d).station_id);
  update public.branch_devices set key_hash = null, disconnected_at = null where id = p_screen_id;
  perform authz.log_branch_change(x.b, 'kitchen_screen.new_code', 'branch_devices', p_screen_id, null,
    jsonb_build_object('name', (x.d).name));
  return authz.give_pair_code(p_screen_id);
end;
$$;

create function public.disconnect_screen(p_screen_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_screen_for_change(p_screen_id);
  if (x.d).disconnected_at is not null then
    return;
  end if;
  update public.branch_devices
  set key_hash = null, pair_code_hash = null, pair_code_expires_at = null, disconnected_at = now()
  where id = p_screen_id;
  perform authz.log_branch_change(x.b, 'kitchen_screen.disconnected', 'branch_devices', p_screen_id, null,
    jsonb_build_object('name', (x.d).name));
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. The screen itself (nobody is signed in)
-- -----------------------------------------------------------------------------
-- 31^8 possible codes that live 10 minutes cannot be guessed in time.
-- Returns { key, name }. The key is shown this once and kept by the tablet.
create function public.pair_screen(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key  text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  d      public.branch_devices%rowtype;
begin
  update public.branch_devices
  set key_hash = authz.scramble(v_key), paired_at = now(), last_seen_at = now(),
      pair_code_hash = null, pair_code_expires_at = null
  where pair_code_hash = authz.scramble(upper(regexp_replace(left(p_code, 40), '[\s-]', '', 'g')))
    and pair_code_expires_at > now()
    and not authz.place_is_archived(customer_id, brand_id, branch_id)
  returning * into d;
  if not found then
    raise exception 'This code is wrong or has expired. Ask your manager for a new one'
      using errcode = 'invalid_parameter_value';
  end if;
  insert into public.audit_log (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, new_values)
  values (null, 'kitchen_screen.paired', d.customer_id, d.brand_id, d.branch_id, 'branch_devices', d.id::text,
          jsonb_build_object('name', d.name));
  return jsonb_build_object('key', v_key, 'name', d.name);
end;
$$;

-- Rules 5 and 6: the screen that belongs to a key, or always the same error.
create function authz.open_screen(p_key text, p_to_change boolean, out d public.branch_devices, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- "for share": disconnecting waits for a tap in progress, and the next fails.
  select x.* into d from public.branch_devices x where x.key_hash = authz.scramble(left(p_key, 100)) for share;
  if not found or authz.place_is_archived(d.customer_id, d.brand_id, d.branch_id) then
    raise exception 'This screen is not connected' using errcode = 'insufficient_privilege';
  end if;
  if p_to_change and exists (select 1 from public.customers c where c.id = d.customer_id and c.status = 'suspended') then
    raise exception 'This restaurant group is suspended and read-only' using errcode = 'insufficient_privilege';
  end if;
  select x.* into b from public.branches x where x.id = d.branch_id;
end;
$$;

-- Everything the screen shows. It asks every few seconds, so after a lost
-- connection it simply has the full list again.
create function public.screen_work(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  -- First, so that two calls at once do not wait for each other in a circle.
  update public.branch_devices set last_seen_at = now()
  where key_hash = authz.scramble(left(p_key, 100)) and last_seen_at < now() - interval '1 minute';
  select * into x from authz.open_screen(p_key, false);
  return jsonb_build_object(
    'screen_name', (x.d).name, 'branch_name_en', (x.b).name_en, 'branch_name_ar', (x.b).name_ar,
    'station_id', (x.d).station_id,
    'station_name_en', (select s.name_en from public.kitchen_stations s where s.id = (x.d).station_id),
    'station_name_ar', (select s.name_ar from public.kitchen_stations s where s.id = (x.d).station_id),
    'now', now(),
    'items', authz.kitchen_list(x.b, (x.d).station_id));
end;
$$;

create function public.screen_move_items(p_key text, p_item_ids uuid[], p_from text, p_to text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_screen(p_key, true);
  if authz.permission_for_step(p_from, p_to) is distinct from 'kitchen.work' then
    raise exception 'A kitchen screen cannot make this step' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.move_items(x.b, p_item_ids, p_from, p_to, (x.d).station_id, (x.d).id);
end;
$$;

-- The branch's dishes and options with their sold-out marks, without prices.
create function public.screen_dishes(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_screen(p_key, false);
  return (
    select coalesce(jsonb_agg(q.dish order by q.menu_no, q.section_no, q.item_no), '[]')
    from (
      -- A dish on two menus is listed once.
      select distinct on (i.x ->> 'product_id') m.n as menu_no, s.n as section_no, i.n as item_no,
        jsonb_build_object(
          'product_id', i.x -> 'product_id', 'name_en', i.x -> 'name_en', 'name_ar', i.x -> 'name_ar',
          'sold_out', i.x -> 'sold_out',
          'options', (select coalesce(jsonb_agg(jsonb_build_object(
                               'option_id', o.x -> 'option_id', 'name_en', o.x -> 'name_en',
                               'name_ar', o.x -> 'name_ar', 'sold_out', o.x -> 'sold_out') order by g.n, o.n), '[]')
                      from jsonb_array_elements(i.x -> 'option_groups') with ordinality as g (x, n),
                           jsonb_array_elements(g.x -> 'options') with ordinality as o (x, n))) as dish
      from jsonb_array_elements(authz.branch_menu(x.b, now())) with ordinality as m (x, n),
           jsonb_array_elements(m.x -> 'sections') with ordinality as s (x, n),
           jsonb_array_elements(s.x -> 'items') with ordinality as i (x, n)
      order by i.x ->> 'product_id', m.n, s.n, i.n
    ) q);
end;
$$;

create function public.screen_set_sold_out(p_key text, p_product_id uuid, p_option_id uuid, p_sold_out boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_screen(p_key, true);
  perform authz.mark_sold_out(x.b, p_product_id, p_option_id, p_sold_out);
  -- The switch's own audit line has no person; this one names the screen.
  perform authz.log_branch_change(x.b, 'kitchen_screen.sold_out_changed', 'branch_devices', (x.d).id, null,
    jsonb_strip_nulls(jsonb_build_object('name', (x.d).name, 'product_id', p_product_id,
                                         'option_id', p_option_id, 'sold_out', p_sold_out)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.log_order_event(public.branches, text, uuid, uuid, uuid, jsonb, uuid),
  authz.open_branch_of_items(uuid[], text),
  authz.lock_items(public.branches, uuid[], uuid),
  authz.permission_for_step(text, text),
  authz.move_items(public.branches, uuid[], text, text, uuid, uuid),
  authz.kitchen_list(public.branches, uuid),
  authz.mark_sold_out(public.branches, uuid, uuid, boolean),
  authz.scramble(text),
  authz.give_pair_code(uuid),
  authz.check_screen_station(public.branches, uuid),
  authz.check_screen_name(text),
  authz.open_screen_for_change(uuid),
  authz.open_screen(text, boolean)
  from public, anon, authenticated;

revoke all on function
  public.move_order_items(uuid[], text, text),
  public.cancel_order_items(uuid[], text),
  public.kitchen_items(uuid, uuid),
  public.set_sold_out(uuid, uuid, uuid, boolean),
  public.add_kitchen_screen(uuid, text, uuid),
  public.change_kitchen_screen(uuid, text, uuid),
  public.new_screen_code(uuid),
  public.disconnect_screen(uuid),
  public.pair_screen(text),
  public.screen_work(text),
  public.screen_move_items(text, uuid[], text, text),
  public.screen_dishes(text),
  public.screen_set_sold_out(text, uuid, uuid, boolean)
  from public, anon;
grant execute on function
  public.move_order_items(uuid[], text, text),
  public.cancel_order_items(uuid[], text),
  public.kitchen_items(uuid, uuid),
  public.set_sold_out(uuid, uuid, uuid, boolean),
  public.add_kitchen_screen(uuid, text, uuid),
  public.change_kitchen_screen(uuid, text, uuid),
  public.new_screen_code(uuid),
  public.disconnect_screen(uuid)
  to authenticated;

-- Three internal Phase 1 helpers still had Postgres' default of "anyone may
-- call". Visitors could not reach them (they have no access to the authz
-- schema), but now the list of open functions is exactly the one below.
revoke all on function
  authz.customer_has_other_owner(uuid, uuid),
  authz.protect_last_owner_assignment(),
  authz.protect_last_owner_block()
  from public, anon;

-- The only functions so far that work without signing in. Each asks for a
-- pairing code or a screen key.
grant execute on function
  public.pair_screen(text),
  public.screen_work(text),
  public.screen_move_items(text, uuid[], text, text),
  public.screen_dishes(text),
  public.screen_set_sold_out(text, uuid, uuid, boolean)
  to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 9. Row Level Security
-- -----------------------------------------------------------------------------
alter table public.branch_devices enable row level security;
revoke all on table public.branch_devices from anon, authenticated;
-- Not the scrambled code and key.
grant select (id, customer_id, brand_id, branch_id, name, station_id, pair_code_expires_at, paired_at,
              last_seen_at, disconnected_at, created_at, updated_at, created_by)
  on public.branch_devices to authenticated;

create policy branch_devices_select on public.branch_devices
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
