-- =============================================================================
-- Migration: orders and table sessions (Phase 4, step 1)
-- =============================================================================
-- The one ordering engine that QR, staff and Pager orders will all use:
--
--   table_sessions      one group's stay at a table, until staff free it
--   orders              one order, with its number for the day
--   order_batches       one press of "Send", with its rates and totals
--   order_items         one dish line, with a copy of its name and price
--   order_item_options  one chosen option of a line
--   order_events        what happened to an order, step by step
--   order_counters      the last order number of a branch on a working day
--
-- And six new permissions, linked to the existing roles. Marking dishes sold
-- out by waiters and kitchen staff gets its own permission in step 2.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
--
-- NOT in this step (later PRs):
--   * Kitchen steps, serving, cancelling, sold-out by staff, paired screens (2).
--   * Screens (3). Guests: nothing here can be reached without signing in (4).
--   * The Pager (6). Bills and payments (Phase 5).
--
-- Tools the app calls (each re-checks the caller):
--   branch_order_menu(branch)     what can be ordered there now, with prices
--   quote_order(branch, items)    the same sums as sending, but saves nothing
--   place_staff_order(...)        a waiter or cashier sends an order or a batch
--   free_table(session, ...)      the guests have left
--   move_table_session(session, table)
--   branch_business_date(branch)  today's working day
--
-- Rules enforced by the database itself:
--   1. The app only says WHICH dishes and options. Names, prices, station,
--      rates and totals are always looked up here.
--   2. What was sent never changes: names, prices, rates and totals are
--      copies, and not even the database owner can edit or delete them. Only
--      an item's step (sent, preparing, ...) moves on.
--   3. Sending the same submission twice (bad connection) saves one batch.
--   4. One open session per table. Everything in an order belongs to one branch.
--   5. A branch without service charge and tax rates cannot take orders.
--   6. Order numbers start at 1 every working day of a branch. A working day
--      starts at 05:00, so an order at 00:30 still belongs to the evening.
--   7. A session left open from an earlier working day no longer counts. It
--      is closed when the table is next used.
--
-- Orders of one branch are written one after the other (a short lock), so
-- numbers, sessions and double sending are safe when several phones are busy.
--
-- Error codes the app can show:
--   42501 not allowed   P0002 not found   22023 invalid input   23514 broken rule
--   For a problem with one dish, the error's DETAIL is that dish's product id.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Phase 4 permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('orders.view',           'See orders and table sessions within your scope'),
  ('orders.take',           'Take and serve orders, free and move tables'),
  ('orders.mark_paid',      'Confirm that a Pager order was paid at the counter'),
  ('orders.cancel_started', 'Cancel an item after the kitchen has started it'),
  ('kitchen.work',          'Move items through the kitchen steps'),
  ('order_setup.manage',    'Pair kitchen screens and set up Pager counters');

insert into public.role_permissions (role_id, permission_id)
select r, 'orders.view'
from unnest(array[
  'platform_super_admin', 'platform_support_admin',
  'customer_owner', 'customer_admin', 'customer_group_manager', 'customer_authorized_person',
  'brand_manager', 'brand_supervisor',
  'branch_manager', 'cashier', 'waiter', 'kitchen_staff']) as r;

insert into public.role_permissions (role_id, permission_id)
select r, p
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin',
                  'brand_manager', 'branch_manager']) as r
cross join unnest(array['orders.take', 'orders.mark_paid', 'orders.cancel_started',
                        'kitchen.work', 'order_setup.manage']) as p;

insert into public.role_permissions (role_id, permission_id) values
  ('cashier',       'orders.take'),
  ('cashier',       'orders.mark_paid'),
  ('waiter',        'orders.take'),
  ('kitchen_staff', 'kitchen.work');

-- -----------------------------------------------------------------------------
-- 2. Tables
-- -----------------------------------------------------------------------------
create table public.table_sessions (
  id             uuid primary key default gen_random_uuid(),
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  table_id       uuid not null,
  business_date  date not null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid default auth.uid() references auth.users (id) on delete set null,
  closed_at      timestamptz,          -- empty = the guests are still there
  closed_by      uuid references auth.users (id) on delete set null,
  close_reason   text check (close_reason in ('freed', 'day_ended')),

  constraint table_sessions_closed_with_reason check ((closed_at is null) = (close_reason is null)),
  constraint table_sessions_table_fkey
    foreign key (table_id, branch_id, brand_id, customer_id)
    references public.dining_tables (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint table_sessions_id_place_key unique (id, branch_id, brand_id, customer_id)
);

create unique index table_sessions_one_open_per_table
  on public.table_sessions (table_id) where closed_at is null;
create index table_sessions_branch_idx on public.table_sessions (branch_id, business_date);
create index table_sessions_customer_id_idx on public.table_sessions (customer_id);

comment on table public.table_sessions is
  'One group''s stay at a table, from the first order until staff free the table.';

create table public.orders (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  source            text not null check (source in ('qr', 'staff', 'pager')),
  table_session_id  uuid,
  business_date     date not null,
  order_no          int not null check (order_no >= 1),
  currency          char(3) not null check (currency ~ '^[A-Z]{3}$'),
  -- Optional first name, so staff know whose order it is.
  guest_name        text check (length(btrim(guest_name)) between 1 and 40),
  created_at        timestamptz not null default now(),
  created_by        uuid default auth.uid() references auth.users (id) on delete set null,

  constraint orders_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint orders_session_fkey
    foreign key (table_session_id, branch_id, brand_id, customer_id)
    references public.table_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  -- Pager orders have no table; all others do.
  constraint orders_table_unless_pager check ((source = 'pager') = (table_session_id is null)),
  constraint orders_number_once_per_day unique (branch_id, business_date, order_no),
  constraint orders_id_place_key unique (id, branch_id, brand_id, customer_id)
);

create index orders_session_idx on public.orders (table_session_id);
create index orders_customer_id_idx on public.orders (customer_id);

comment on table public.orders is
  'What one guest, or staff for a guest, ordered. Ordering again adds a batch to the same order.';

create table public.order_batches (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  order_id          uuid not null,
  batch_no          int not null check (batch_no >= 1),
  -- Made by the phone or tablet before sending. The same id again = the same
  -- press of Send, see rule 3.
  submission_id     uuid not null unique,
  subtotal          numeric not null check (public.is_valid_money(subtotal)),
  service_percent   numeric not null check (public.is_valid_percent(service_percent)),
  tax_percent       numeric not null check (public.is_valid_percent(tax_percent)),
  calculation_rule  text not null,
  service_charge    numeric not null check (service_charge >= 0),
  tax               numeric not null check (tax >= 0),
  total             numeric not null check (total = subtotal + service_charge + tax),
  created_at        timestamptz not null default now(),
  created_by        uuid default auth.uid() references auth.users (id) on delete set null,

  constraint order_batches_order_fkey
    foreign key (order_id, branch_id, brand_id, customer_id)
    references public.orders (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint order_batches_number_once unique (order_id, batch_no),
  constraint order_batches_id_order_key unique (id, order_id)
);

create index order_batches_customer_id_idx on public.order_batches (customer_id);

comment on table public.order_batches is
  'One press of Send. Totals are as sent, before any cancelled items; Phase 5 bills work out what is owed.';

create table public.order_items (
  id                 uuid primary key default gen_random_uuid(),
  customer_id        uuid not null references public.customers (id) on delete restrict,
  brand_id           uuid not null,
  branch_id          uuid not null,
  order_id           uuid not null,
  batch_id           uuid not null,
  line_no            int not null check (line_no >= 1),
  product_id         uuid not null,
  menu_version_id    uuid not null references public.menu_versions (id) on delete restrict,
  -- Copies from the moment of sending.
  name_en            text,
  name_ar            text,
  quantity           int not null check (quantity between 1 and 99),
  unit_price         numeric not null check (public.is_valid_money(unit_price)),
  options_price      numeric not null check (public.is_valid_money(options_price)),
  line_total         numeric not null check (line_total = quantity * (unit_price + options_price)),
  note               text check (length(btrim(note)) between 1 and 200),
  station_id         uuid not null,
  -- The only part that moves on.
  status             text not null default 'sent'
                       check (status in ('waiting_payment', 'sent', 'preparing', 'ready', 'served', 'cancelled')),
  status_changed_at  timestamptz not null default now(),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),

  constraint order_items_order_fkey
    foreign key (order_id, branch_id, brand_id, customer_id)
    references public.orders (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint order_items_batch_fkey
    foreign key (batch_id, order_id) references public.order_batches (id, order_id) on delete restrict,
  constraint order_items_product_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint order_items_station_fkey
    foreign key (station_id, branch_id) references public.kitchen_stations (id, branch_id) on delete restrict,
  constraint order_items_line_once unique (batch_id, line_no),
  constraint order_items_id_order_place_key unique (id, order_id, branch_id, brand_id, customer_id)
);

create index order_items_order_idx on public.order_items (order_id);
-- What a kitchen screen asks for all day long.
create index order_items_kitchen_idx on public.order_items (branch_id, station_id, created_at)
  where status in ('sent', 'preparing', 'ready');
create index order_items_customer_id_idx on public.order_items (customer_id);

comment on table public.order_items is
  'One dish line of a batch. Name, price and station are copies, so later menu changes never alter it.';

create table public.order_item_options (
  id             uuid primary key default gen_random_uuid(),
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  order_id       uuid not null,
  order_item_id  uuid not null,
  line_no        int not null check (line_no >= 1),
  option_id      uuid not null references public.options (id) on delete restrict,
  group_name_en  text,
  group_name_ar  text,
  name_en        text,
  name_ar        text,
  price          numeric not null check (public.is_valid_money(price)),

  constraint order_item_options_item_fkey
    foreign key (order_item_id, order_id, branch_id, brand_id, customer_id)
    references public.order_items (id, order_id, branch_id, brand_id, customer_id) on delete restrict,
  constraint order_item_options_once unique (order_item_id, option_id)
);

create index order_item_options_order_idx on public.order_item_options (order_id);
create index order_item_options_customer_id_idx on public.order_item_options (customer_id);

comment on table public.order_item_options is 'One chosen option of a dish line, with its price at that moment.';

create table public.order_events (
  id                bigint generated always as identity primary key,
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  table_session_id  uuid,
  order_id          uuid,
  order_item_id     uuid references public.order_items (id) on delete restrict,
  event             text not null check (event ~ '^[a-z_]{1,40}$'),
  details           jsonb,
  actor_user_id     uuid references auth.users (id) on delete set null,   -- empty = a guest or the system
  created_at        timestamptz not null default now(),

  constraint order_events_about_something check (coalesce(table_session_id, order_id) is not null),
  constraint order_events_session_fkey
    foreign key (table_session_id, branch_id, brand_id, customer_id)
    references public.table_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint order_events_order_fkey
    foreign key (order_id, branch_id, brand_id, customer_id)
    references public.orders (id, branch_id, brand_id, customer_id) on delete restrict
);

create index order_events_order_idx on public.order_events (order_id, id);
create index order_events_session_idx on public.order_events (table_session_id, id);
create index order_events_customer_id_idx on public.order_events (customer_id);

comment on table public.order_events is
  'The history of orders and table sessions: what happened, who did it and when. Only added to.';

-- Internal: the app never sees this one.
create table public.order_counters (
  branch_id      uuid not null references public.branches (id) on delete restrict,
  business_date  date not null,
  last_no        int not null,
  primary key (branch_id, business_date)
);

comment on table public.order_counters is 'The last order number given out per branch and working day.';

create trigger table_sessions_set_updated_at before update on public.table_sessions
  for each row execute function public.set_updated_at();
create trigger order_items_set_updated_at before update on public.order_items
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- 3. Rule 2: what was sent never changes
-- -----------------------------------------------------------------------------
-- The trigger's arguments are the only columns that may change.
create function authz.protect_sent_order()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' or to_jsonb(new) - tg_argv <> to_jsonb(old) - tg_argv then
    raise exception 'A sent order cannot be changed or deleted' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

revoke all on function authz.protect_sent_order() from public, anon, authenticated;

create trigger orders_protect before update or delete on public.orders
  for each row execute function authz.protect_sent_order('created_by');
create trigger order_batches_protect before update or delete on public.order_batches
  for each row execute function authz.protect_sent_order('created_by');
create trigger order_items_protect before update or delete on public.order_items
  for each row execute function authz.protect_sent_order('status', 'status_changed_at', 'updated_at');
create trigger order_item_options_protect before update or delete on public.order_item_options
  for each row execute function authz.protect_sent_order('-');
create trigger order_events_protect before update or delete on public.order_events
  for each row execute function authz.protect_sent_order('actor_user_id');

-- -----------------------------------------------------------------------------
-- 4. Small helpers
-- -----------------------------------------------------------------------------
-- Rule 6: the working day a moment belongs to, in a time zone.
create function authz.business_date(p_time_zone text, p_at timestamptz)
returns date
language sql
stable
set search_path = ''
as $$
  select ((p_at at time zone p_time_zone) - interval '5 hours')::date;
$$;

-- Runs with the caller's own rights. Empty = a branch you may not see.
create function public.branch_business_date(p_branch_id uuid)
returns date
language sql
stable
set search_path = ''
as $$
  select ((now() at time zone b.time_zone) - interval '5 hours')::date
  from public.branches b where b.id = p_branch_id;
$$;

-- How many decimals a currency really has.
create function public.currency_decimals(p_currency text)
returns int
language sql
immutable
set search_path = ''
as $$
  select case
    when p_currency in ('JOD', 'KWD', 'BHD', 'OMR', 'TND', 'IQD', 'LYD') then 3
    when p_currency in ('JPY', 'KRW', 'VND', 'CLP') then 0
    else 2
  end;
$$;

-- Check the caller and return the branch.
create function authz.open_branch_for_orders(p_branch_id uuid, p_permission text)
returns public.branches
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b  public.branches%rowtype;
begin
  perform authz.require_login();
  select * into b from public.branches where id = p_branch_id;
  -- A branch you may not see gets the same answer as one that does not exist.
  if not found or not authz.has_permission('orders.view', b.customer_id, b.brand_id, b.id) then
    raise exception 'Branch not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission(p_permission, b.customer_id, b.brand_id, b.id) then
    raise exception 'You are not allowed to do this at this branch' using errcode = 'insufficient_privilege';
  end if;
  if authz.place_is_archived(b.customer_id, b.brand_id, b.id) then
    raise exception 'This branch is archived' using errcode = 'invalid_parameter_value';
  end if;
  return b;
end;
$$;

-- Everyone who writes orders at a branch takes turns, until their change is saved.
create function authz.lock_branch_orders(p_branch_id uuid)
returns void
language sql
set search_path = ''
as $$
  select pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('orders:' || p_branch_id, 0));
$$;

create function authz.log_order_event(b public.branches, p_event text, p_session_id uuid, p_order_id uuid, p_item_id uuid, p_details jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.order_events
    (customer_id, brand_id, branch_id, table_session_id, order_id, order_item_id, event, details, actor_user_id)
  values (b.customer_id, b.brand_id, b.id, p_session_id, p_order_id, p_item_id, p_event, p_details, auth.uid());
$$;

-- -----------------------------------------------------------------------------
-- 5. What a branch sells right now
-- -----------------------------------------------------------------------------
-- The branch's current menu versions with its approved prices, without hidden
-- dishes, and with sold-out marks. Both the menu on the screen and the price
-- of an order come from here, so they cannot disagree.
--
-- [ { menu_id, menu_version_id, currency, name_en, name_ar, active_now,
--     sections: [ { category_id, name_en, ..., items: [ { product_id, name_en, ...,
--       price, sold_out, option_groups: [ { ..., options: [ { option_id, ...,
--       price, sold_out } ] } ] } ] } ] } ]
--
-- active_now = inside the menu's own days and hours (Breakfast until 11:30).
create function authz.branch_menu(b public.branches, p_at timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with here as (
    select l.t::time as clock, l.t::date as today, extract(isodow from l.t)::int as dow
    from (select p_at at time zone b.time_zone as t) l
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'menu_id', m.id, 'menu_version_id', v.id, 'currency', v.currency,
           'name_en', d.menu ->> 'name_en', 'name_ar', d.menu ->> 'name_ar',
           'description_en', d.menu ->> 'description_en', 'description_ar', d.menu ->> 'description_ar',
           'active_now', case
             when d.starts is null then d.days @> to_jsonb(h.dow)
             when d.starts < d.ends then d.days @> to_jsonb(h.dow) and h.clock >= d.starts and h.clock < d.ends
             -- Past midnight: tonight's late part, or what is left of yesterday's.
             else (d.days @> to_jsonb(h.dow) and h.clock >= d.starts)
               or (d.days @> to_jsonb((h.dow + 5) % 7 + 1) and h.clock < d.ends)
           end,
           'sections', s.list)
         order by m.sort_order, m.created_at, m.id), '[]')
  from public.branch_menus bm
  join public.menus m on m.id = bm.menu_id and m.archived_at is null
  join public.menu_versions v on v.id = bm.menu_version_id
  cross join here h
  cross join lateral (
    select v.content -> 'menu' as menu, v.content #> '{menu,active_days}' as days,
           (v.content #>> '{menu,starts_at}')::time as starts, (v.content #>> '{menu,ends_at}')::time as ends
  ) d
  cross join lateral (
    select coalesce(jsonb_agg((sec.x - 'items') || jsonb_build_object('items', items.list) order by sec.n), '[]') as list
    from jsonb_array_elements(v.content -> 'sections') with ordinality as sec (x, n)
    cross join lateral (
      select jsonb_agg(i.x || jsonb_build_object(
               'price', coalesce(public.branch_override_price(b.id, i.id, null, h.today), (i.x ->> 'price')::numeric),
               'sold_out', coalesce(st.sold_out, false),
               'option_groups', groups.list) order by i.n) as list
      from (select e.x, e.n, (e.x ->> 'product_id')::uuid as id
            from jsonb_array_elements(sec.x -> 'items') with ordinality as e (x, n)) i
      left join public.branch_item_states st on st.branch_id = b.id and st.product_id = i.id
      cross join lateral (
        select coalesce(jsonb_agg((g.x - 'options') || jsonb_build_object('options', opts.list) order by g.n), '[]') as list
        from jsonb_array_elements(i.x -> 'option_groups') with ordinality as g (x, n)
        cross join lateral (
          select coalesce(jsonb_agg(o.x || jsonb_build_object(
                   'price', coalesce(public.branch_override_price(b.id, null, o.id, h.today), (o.x ->> 'price')::numeric),
                   'sold_out', coalesce(os.sold_out, false)) order by o.n), '[]') as list
          from (select e.x, e.n, (e.x ->> 'option_id')::uuid as id
                from jsonb_array_elements(g.x -> 'options') with ordinality as e (x, n)) o
          left join public.branch_item_states os on os.branch_id = b.id and os.option_id = o.id
        ) opts
      ) groups
      where not coalesce(st.hidden, false)
    ) items
    where items.list is not null
  ) s
  where bm.branch_id = b.id;
$$;

create function public.branch_order_menu(p_branch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return authz.branch_menu(authz.open_branch_for_orders(p_branch_id, 'orders.view'), now());
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Working out an order: lines, rates and totals
-- -----------------------------------------------------------------------------
-- p_items: [ { "menu_id", "product_id", "quantity", "option_ids": [...], "note" } ]
-- p_active_menus_only: true for guests. Staff may sell from every menu of the
-- branch at any time, just as they may order outside opening hours.
--
-- Returns { currency, subtotal, service_percent, tax_percent, calculation_rule,
--           service_charge, tax, total,
--           lines: [ { menu_version_id, product_id, name_en, name_ar, quantity,
--                      unit_price, options_price, line_total, note, options: [...] } ] }
create function authz.price_order(b public.branches, p_items jsonb, p_active_menus_only boolean)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_menu      jsonb;
  v_rates     public.branch_charge_rates%rowtype;
  e           jsonb;
  it          record;
  dish        record;
  v_note      text;
  v_options   jsonb;
  v_opt_price numeric;
  v_line      numeric;
  v_subtotal  numeric := 0;
  v_lines     jsonb := '[]';
  v_sums      record;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'An order needs 1 to 50 lines' using errcode = 'invalid_parameter_value';
  end if;

  select * into v_rates from public.branch_rates_on(b.id);
  if not found then   -- rule 5
    raise exception 'This branch has no service charge and tax rates yet' using errcode = 'check_violation';
  end if;

  v_menu := authz.branch_menu(b, now());

  for e in select x from jsonb_array_elements(p_items) with ordinality as l (x, n) order by n loop
    if jsonb_typeof(e) <> 'object' then
      raise exception 'Each line must describe one dish' using errcode = 'invalid_parameter_value';
    end if;
    select * into it from jsonb_to_record(e)
      as x (menu_id uuid, product_id uuid, quantity int, option_ids uuid[], note text);
    it.option_ids := coalesce(it.option_ids, '{}');
    v_note := nullif(btrim(it.note), '');

    if it.quantity is null or it.quantity not between 1 and 99 then
      raise exception 'The quantity must be from 1 to 99'
        using errcode = 'invalid_parameter_value', detail = coalesce(it.product_id::text, '');
    end if;
    if length(v_note) > 200 then
      raise exception 'A note can be at most 200 characters'
        using errcode = 'invalid_parameter_value', detail = coalesce(it.product_id::text, '');
    end if;

    select m.x ->> 'currency' as currency, (m.x ->> 'active_now')::boolean as active_now,
           m.x ->> 'menu_version_id' as version_id, i.x as item
    into dish
    from jsonb_array_elements(v_menu) as m (x),
         jsonb_array_elements(m.x -> 'sections') as s (x),
         jsonb_array_elements(s.x -> 'items') as i (x)
    where m.x ->> 'menu_id' = it.menu_id::text and i.x ->> 'product_id' = it.product_id::text;

    if not found or (p_active_menus_only and not dish.active_now) then
      raise exception 'A chosen dish is not on the menu now'
        using errcode = 'invalid_parameter_value', detail = coalesce(it.product_id::text, '');
    end if;
    if (dish.item ->> 'sold_out')::boolean then
      raise exception 'A chosen dish is sold out'
        using errcode = 'check_violation', detail = it.product_id::text;
    end if;
    if dish.currency <> b.currency then
      raise exception 'The menu was published in another currency. Publish it again'
        using errcode = 'check_violation';
    end if;

    -- The chosen options, in the menu's order.
    select coalesce(jsonb_agg(jsonb_build_object(
             'option_id', o.x -> 'option_id', 'group_name_en', g.x -> 'name_en', 'group_name_ar', g.x -> 'name_ar',
             'name_en', o.x -> 'name_en', 'name_ar', o.x -> 'name_ar', 'price', o.x -> 'price',
             'sold_out', o.x -> 'sold_out') order by g.n, o.n), '[]'),
           coalesce(sum((o.x ->> 'price')::numeric), 0)
    into v_options, v_opt_price
    from jsonb_array_elements(dish.item -> 'option_groups') with ordinality as g (x, n),
         jsonb_array_elements(g.x -> 'options') with ordinality as o (x, n)
    where (o.x ->> 'option_id')::uuid = any (it.option_ids);

    -- Each option at most once, and all of them really offered with this dish.
    if jsonb_array_length(v_options) <> cardinality(it.option_ids) then
      raise exception 'A chosen option is not offered with this dish'
        using errcode = 'invalid_parameter_value', detail = it.product_id::text;
    end if;
    if exists (select 1 from jsonb_array_elements(v_options) as o (x) where (o.x ->> 'sold_out')::boolean) then
      raise exception 'A chosen option is sold out'
        using errcode = 'check_violation', detail = it.product_id::text;
    end if;
    if exists (
         select 1 from jsonb_array_elements(dish.item -> 'option_groups') as g (x)
         cross join lateral (
           select count(*) as picked from jsonb_array_elements(g.x -> 'options') as o (x)
           where (o.x ->> 'option_id')::uuid = any (it.option_ids)) c
         where c.picked not between (g.x ->> 'min_choices')::int and (g.x ->> 'max_choices')::int) then
      raise exception 'Too few or too many options are chosen for a dish'
        using errcode = 'invalid_parameter_value', detail = it.product_id::text;
    end if;

    v_line := it.quantity * ((dish.item ->> 'price')::numeric + v_opt_price);
    v_subtotal := v_subtotal + v_line;
    v_lines := v_lines || jsonb_build_object(
      'menu_version_id', dish.version_id, 'product_id', it.product_id,
      'name_en', dish.item -> 'name_en', 'name_ar', dish.item -> 'name_ar',
      'quantity', it.quantity, 'unit_price', dish.item -> 'price', 'options_price', v_opt_price,
      'line_total', v_line, 'note', v_note,
      'options', (select coalesce(jsonb_agg(o.x - 'sold_out' order by o.n), '[]')
                  from jsonb_array_elements(v_options) with ordinality as o (x, n)));
  end loop;

  if v_subtotal >= 1000000 then
    raise exception 'This order is too large' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_sums from public.calculate_charges(
    v_subtotal, v_rates.service_percent, v_rates.tax_percent, public.currency_decimals(b.currency));

  return jsonb_build_object(
    'currency', b.currency, 'subtotal', v_subtotal,
    'service_percent', v_rates.service_percent, 'tax_percent', v_rates.tax_percent,
    'calculation_rule', v_rates.calculation_rule,
    'service_charge', v_sums.service_charge, 'tax', v_sums.tax,
    'total', v_subtotal + v_sums.service_charge + v_sums.tax,
    'lines', v_lines);
end;
$$;

create function public.quote_order(p_branch_id uuid, p_items jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return authz.price_order(authz.open_branch_for_orders(p_branch_id, 'orders.take'), p_items, false);
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. The table's current session
-- -----------------------------------------------------------------------------
-- Call only after lock_branch_orders(). Closes a forgotten session of an
-- earlier working day (rule 7), then returns the open one, or a new one when
-- p_create. Empty = the table is free.
create function authz.table_session(b public.branches, p_table_id uuid, p_create boolean)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today  date := authz.business_date(b.time_zone, now());
  v_id     uuid;
begin
  update public.table_sessions
  set closed_at = now(), close_reason = 'day_ended'
  where table_id = p_table_id and closed_at is null and business_date < v_today
  returning id into v_id;
  if found then
    perform authz.log_order_event(b, 'day_ended', v_id, null, null, null);
  end if;

  select id into v_id from public.table_sessions where table_id = p_table_id and closed_at is null;
  if v_id is null and p_create then
    insert into public.table_sessions (customer_id, brand_id, branch_id, table_id, business_date)
    values (b.customer_id, b.brand_id, b.id, p_table_id, v_today)
    returning id into v_id;
    perform authz.log_order_event(b, 'session_opened', v_id, null, null, null);
  end if;
  return v_id;
end;
$$;

-- A table that can take guests now, or an error.
create function authz.check_table_usable(b public.branches, p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  t  public.dining_tables%rowtype;
begin
  -- "for share": the table cannot be archived while the order is being saved.
  select * into t from public.dining_tables where id = p_table_id and branch_id = b.id for share;
  if not found or t.archived_at is not null then
    raise exception 'Table not found' using errcode = 'no_data_found';
  end if;
  if not t.is_in_use then
    raise exception 'This table is out of use' using errcode = 'check_violation';
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. The ordering engine
-- -----------------------------------------------------------------------------
-- Saves one batch, in a new order (p_order_id empty) or an existing one. The
-- caller has already been checked by the tool that calls this.
-- p_expected_total: the total the person saw. If prices changed meanwhile,
-- nothing is saved and they are asked to look again.
-- Returns { order_id, order_no, batch_id, batch_no, table_session_id, total, currency }.
create function authz.save_batch(
  b                   public.branches,
  p_source            text,
  p_table_id          uuid,
  p_order_id          uuid,
  p_items             jsonb,
  p_submission_id     uuid,
  p_guest_name        text,
  p_expected_total    numeric,
  p_active_menus_only boolean,
  p_first_status      text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me         uuid := auth.uid();
  v_name     text := nullif(btrim(p_guest_name), '');
  v_today    date := authz.business_date(b.time_zone, now());
  v_session  uuid;
  v_price    jsonb;
  o          public.orders%rowtype;
  bt         public.order_batches%rowtype;
  l          jsonb;
  v_line_no  int := 0;
  v_item_id  uuid;
begin
  if p_submission_id is null then
    raise exception 'A submission id is needed' using errcode = 'invalid_parameter_value';
  end if;
  if length(v_name) > 40 then
    raise exception 'The guest name can be at most 40 characters' using errcode = 'invalid_parameter_value';
  end if;

  perform authz.lock_branch_orders(b.id);

  -- Rule 3: the same press of Send again gets the same answer.
  select * into bt from public.order_batches where submission_id = p_submission_id;
  if found then
    if bt.branch_id <> b.id or bt.created_by is distinct from me then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    select * into o from public.orders where id = bt.order_id;
  else
    v_price := authz.price_order(b, p_items, p_active_menus_only);
    if p_expected_total is not null and p_expected_total <> (v_price ->> 'total')::numeric then
      raise exception 'Prices have changed. Check the new total before sending' using errcode = 'check_violation';
    end if;

    if p_table_id is not null then
      perform authz.check_table_usable(b, p_table_id);
      v_session := authz.table_session(b, p_table_id, p_order_id is null);
    end if;

    if p_order_id is null then
      insert into public.order_counters as c (branch_id, business_date, last_no)
      values (b.id, v_today, 1)
      on conflict (branch_id, business_date) do update set last_no = c.last_no + 1
      returning last_no into o.order_no;

      insert into public.orders
        (customer_id, brand_id, branch_id, source, table_session_id, business_date, order_no, currency, guest_name)
      values (b.customer_id, b.brand_id, b.id, p_source, v_session, v_today, o.order_no, b.currency, v_name)
      returning * into o;
    else
      select * into o from public.orders where id = p_order_id and branch_id = b.id;
      -- Only the guests sitting there now can order more on it.
      if not found or o.table_session_id is distinct from v_session or v_session is null then
        raise exception 'This order is closed. Start a new one' using errcode = 'invalid_parameter_value';
      end if;
      if o.currency <> b.currency then
        raise exception 'This order is in another currency. Start a new one' using errcode = 'check_violation';
      end if;
    end if;

    insert into public.order_batches
      (customer_id, brand_id, branch_id, order_id, batch_no, submission_id, subtotal,
       service_percent, tax_percent, calculation_rule, service_charge, tax, total)
    values
      (b.customer_id, b.brand_id, b.id, o.id,
       (select coalesce(max(x.batch_no), 0) + 1 from public.order_batches x where x.order_id = o.id),
       p_submission_id, (v_price ->> 'subtotal')::numeric,
       (v_price ->> 'service_percent')::numeric, (v_price ->> 'tax_percent')::numeric, v_price ->> 'calculation_rule',
       (v_price ->> 'service_charge')::numeric, (v_price ->> 'tax')::numeric, (v_price ->> 'total')::numeric)
    returning * into bt;

    for l in select x from jsonb_array_elements(v_price -> 'lines') with ordinality as e (x, n) order by n loop
      v_line_no := v_line_no + 1;
      insert into public.order_items
        (customer_id, brand_id, branch_id, order_id, batch_id, line_no, product_id, menu_version_id,
         name_en, name_ar, quantity, unit_price, options_price, line_total, note, station_id, status)
      values
        (b.customer_id, b.brand_id, b.id, o.id, bt.id, v_line_no, (l ->> 'product_id')::uuid, (l ->> 'menu_version_id')::uuid,
         l ->> 'name_en', l ->> 'name_ar', (l ->> 'quantity')::int, (l ->> 'unit_price')::numeric,
         (l ->> 'options_price')::numeric, (l ->> 'line_total')::numeric, l ->> 'note',
         public.station_for_product(b.id, (l ->> 'product_id')::uuid), p_first_status)
      returning id into v_item_id;

      insert into public.order_item_options
        (customer_id, brand_id, branch_id, order_id, order_item_id, line_no, option_id,
         group_name_en, group_name_ar, name_en, name_ar, price)
      select b.customer_id, b.brand_id, b.id, o.id, v_item_id, c.n, (c.x ->> 'option_id')::uuid,
             c.x ->> 'group_name_en', c.x ->> 'group_name_ar', c.x ->> 'name_en', c.x ->> 'name_ar', (c.x ->> 'price')::numeric
      from jsonb_array_elements(l -> 'options') with ordinality as c (x, n);
    end loop;

    perform authz.log_order_event(b, 'batch_sent', o.table_session_id, o.id, null,
      jsonb_build_object('batch_no', bt.batch_no, 'lines', v_line_no, 'total', bt.total));
  end if;

  return jsonb_build_object(
    'order_id', o.id, 'order_no', o.order_no, 'batch_id', bt.id, 'batch_no', bt.batch_no,
    'table_session_id', o.table_session_id, 'total', bt.total, 'currency', o.currency);
end;
$$;

-- A waiter, cashier or manager orders for a table. Allowed outside opening
-- hours and while QR ordering is paused.
create function public.place_staff_order(
  p_branch_id       uuid,
  p_table_id        uuid,
  p_items           jsonb,
  p_submission_id   uuid,
  p_order_id        uuid default null,
  p_guest_name      text default null,
  p_expected_total  numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'orders.take');
begin
  if p_table_id is null then
    raise exception 'Choose a table' using errcode = 'invalid_parameter_value';
  end if;
  return authz.save_batch(b, 'staff', p_table_id, p_order_id, p_items, p_submission_id,
                          p_guest_name, p_expected_total, false, 'sent');
end;
$$;

-- -----------------------------------------------------------------------------
-- 9. Freeing and moving a table
-- -----------------------------------------------------------------------------
-- Checks the caller, takes the branch's turn and returns the open session.
create function authz.open_session_for_change(p_session_id uuid, out s public.table_sessions, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branch_id  uuid;
begin
  select x.branch_id into v_branch_id from public.table_sessions x where x.id = p_session_id;
  if not found then
    raise exception 'Table session not found' using errcode = 'no_data_found';
  end if;
  begin
    b := authz.open_branch_for_orders(v_branch_id, 'orders.take');
  exception when no_data_found then
    raise exception 'Table session not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);
  select x.* into s from public.table_sessions x where x.id = p_session_id;
  if s.closed_at is not null then
    raise exception 'This table was already freed' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- p_even_if_not_served: staff saw the warning and free the table anyway, for
-- example because nobody pressed Served.
create function public.free_table(p_session_id uuid, p_even_if_not_served boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_session_for_change(p_session_id);
  if p_even_if_not_served is not true and exists (
       select 1 from public.orders o join public.order_items i on i.order_id = o.id
       where o.table_session_id = p_session_id and i.status in ('sent', 'preparing', 'ready')) then
    raise exception 'Some items at this table are not served yet' using errcode = 'check_violation';
  end if;
  update public.table_sessions
  set closed_at = now(), closed_by = auth.uid(), close_reason = 'freed'
  where id = p_session_id;
  perform authz.log_order_event(x.b, 'table_freed', p_session_id, null, null, null);
end;
$$;

create function public.move_table_session(p_session_id uuid, p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_session_for_change(p_session_id);
  if (x.s).table_id = p_table_id then
    return;
  end if;
  perform authz.check_table_usable(x.b, p_table_id);
  if authz.table_session(x.b, p_table_id, false) is not null then
    raise exception 'The other table already has guests' using errcode = 'check_violation';
  end if;
  update public.table_sessions set table_id = p_table_id where id = p_session_id;
  perform authz.log_order_event(x.b, 'table_moved', p_session_id, null, null,
    jsonb_build_object('from_table_id', (x.s).table_id, 'to_table_id', p_table_id));
end;
$$;

-- A table with guests cannot be archived.
create function authz.check_table_is_free()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.archived_at is not null and old.archived_at is null and exists (
       select 1 from public.table_sessions s join public.branches b on b.id = s.branch_id
       where s.table_id = new.id and s.closed_at is null
         and s.business_date >= authz.business_date(b.time_zone, now())) then
    raise exception 'Free this table before archiving it' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create trigger dining_tables_check_free before update of archived_at on public.dining_tables
  for each row execute function authz.check_table_is_free();

-- -----------------------------------------------------------------------------
-- 10. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.business_date(text, timestamptz),
  authz.open_branch_for_orders(uuid, text),
  authz.lock_branch_orders(uuid),
  authz.log_order_event(public.branches, text, uuid, uuid, uuid, jsonb),
  authz.branch_menu(public.branches, timestamptz),
  authz.price_order(public.branches, jsonb, boolean),
  authz.table_session(public.branches, uuid, boolean),
  authz.check_table_usable(public.branches, uuid),
  authz.save_batch(public.branches, text, uuid, uuid, jsonb, uuid, text, numeric, boolean, text),
  authz.open_session_for_change(uuid),
  authz.check_table_is_free()
  from public, anon, authenticated;

revoke all on function
  public.branch_business_date(uuid),
  public.currency_decimals(text),
  public.branch_order_menu(uuid),
  public.quote_order(uuid, jsonb),
  public.place_staff_order(uuid, uuid, jsonb, uuid, uuid, text, numeric),
  public.free_table(uuid, boolean),
  public.move_table_session(uuid, uuid)
  from public, anon;
grant execute on function
  public.branch_business_date(uuid),
  public.currency_decimals(text),
  public.branch_order_menu(uuid),
  public.quote_order(uuid, jsonb),
  public.place_staff_order(uuid, uuid, jsonb, uuid, uuid, text, numeric),
  public.free_table(uuid, boolean),
  public.move_table_session(uuid, uuid)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 11. Row Level Security: the app may only read. The tools above write.
-- -----------------------------------------------------------------------------
alter table public.table_sessions     enable row level security;
alter table public.orders             enable row level security;
alter table public.order_batches      enable row level security;
alter table public.order_items        enable row level security;
alter table public.order_item_options enable row level security;
alter table public.order_events       enable row level security;
alter table public.order_counters     enable row level security;

revoke all on table public.table_sessions, public.orders, public.order_batches, public.order_items,
                    public.order_item_options, public.order_events, public.order_counters
  from anon, authenticated;
grant select on table public.table_sessions, public.orders, public.order_batches, public.order_items,
                      public.order_item_options, public.order_events
  to authenticated;

create policy table_sessions_select on public.table_sessions
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy orders_select on public.orders
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy order_batches_select on public.order_batches
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy order_items_select on public.order_items
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy order_item_options_select on public.order_item_options
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy order_events_select on public.order_events
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
