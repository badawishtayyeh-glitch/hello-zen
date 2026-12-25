-- =============================================================================
-- Migration: the Pager (Phase 4, step 6)
-- =============================================================================
-- Counters where guests order, pay, wait and collect. It uses the same menu,
-- prices, ordering engine and kitchen as tables.
--
-- New tables: pager_counters, one counter of a branch; pager_counter_codes,
-- its QR code, current or replaced.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
--
-- Rules enforced by the database itself:
--   1. A Pager order waits for payment and never reaches the kitchen before
--      someone with orders.mark_paid presses Paid (mark_order_paid).
--   2. The amount to pay leaves out what was cancelled before paying. Paid is
--      refused if that amount changed meanwhile, and the amount is kept.
--   3. At a counter every Send is a new order, paid on its own. A phone sees
--      only its own orders there, never those of other guests.
--   4. A guest can cancel until the order is paid. After that only staff can,
--      because money must be given back.
--   5. When the cashier takes the order, it gets a short code. The guest's
--      phone follows the order after typing its number and this code. One
--      phone per order, and at most 10 tries per phone.
--   6. A counter's code works like a table's: random, replaceable, and the
--      same answer for wrong, replaced and invented ones.
--   7. Limits: 2 unpaid orders per phone, 5 Sends per phone and 60 per
--      counter in 10 minutes, 300 new phones per counter code an hour.
--
-- NOT in this step: notifications to a closed page (push), and SMS.
--
-- Error codes: as in the guest door (step 4), and for ordering the DETAIL
-- can also be "unpaid".
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Counters and their codes
-- -----------------------------------------------------------------------------
create table public.pager_counters (
  id                  uuid primary key default gen_random_uuid(),
  customer_id         uuid not null references public.customers (id) on delete restrict,
  brand_id            uuid not null,
  branch_id           uuid not null,
  name                text not null check (name = btrim(name) and length(name) between 1 and 20),
  is_in_use           boolean not null default true,
  -- false = the guest is told once, when everything is ready.
  announce_each_item  boolean not null default false,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at         timestamptz,

  constraint pager_counters_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint pager_counters_id_place_key unique (id, branch_id, brand_id, customer_id)
);
create unique index pager_counters_name_once_per_branch
  on public.pager_counters (branch_id, lower(name)) where archived_at is null;
create index pager_counters_customer_id_idx on public.pager_counters (customer_id);

create table public.pager_counter_codes (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  counter_id   uuid not null,
  code         text not null unique default replace(gen_random_uuid()::text, '-', '')
                 check (code ~ '^[0-9a-f]{32}$'),
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  replaced_at  timestamptz,           -- empty = the current code
  replaced_by  uuid references auth.users (id) on delete set null,

  constraint pager_counter_codes_counter_fkey
    foreign key (counter_id, branch_id, brand_id, customer_id)
    references public.pager_counters (id, branch_id, brand_id, customer_id) on delete restrict
);
create unique index pager_counter_codes_one_current
  on public.pager_counter_codes (counter_id) where replaced_at is null;
create index pager_counter_codes_counter_id_idx on public.pager_counter_codes (counter_id);
create index pager_counter_codes_customer_id_idx on public.pager_counter_codes (customer_id);

create trigger pager_counters_set_updated_at before update on public.pager_counters
  for each row execute function public.set_updated_at();
create trigger pager_counters_lock_customer before update of customer_id on public.pager_counters
  for each row execute function public.prevent_customer_id_change();
-- The codes are not watched: they must never be copied into the audit log.
create trigger pager_counters_audit after insert or update on public.pager_counters
  for each row execute function authz.audit_row_change();

create function authz.create_counter_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.pager_counter_codes (customer_id, brand_id, branch_id, counter_id)
  values (new.customer_id, new.brand_id, new.branch_id, new.id);
  return null;
end;
$$;
revoke all on function authz.create_counter_code() from public, anon, authenticated;
create trigger pager_counters_create_code after insert on public.pager_counters
  for each row execute function authz.create_counter_code();

create function public.replace_counter_qr_code(p_counter_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c      public.pager_counters%rowtype;
  b      public.branches;
  v_old  uuid;
  v_new  uuid;
begin
  -- Lock the counter so two people replacing at once take turns.
  select * into c from public.pager_counters where id = p_counter_id for update;
  begin
    b := authz.open_branch_for_orders(c.branch_id, 'order_setup.manage');
  exception when no_data_found then
    raise exception 'Counter not found' using errcode = 'no_data_found';
  end;
  if c.archived_at is not null then
    raise exception 'This counter is archived' using errcode = 'invalid_parameter_value';
  end if;
  update public.pager_counter_codes set replaced_at = now(), replaced_by = auth.uid()
  where counter_id = c.id and replaced_at is null returning id into v_old;
  insert into public.pager_counter_codes (customer_id, brand_id, branch_id, counter_id)
  values (c.customer_id, c.brand_id, c.branch_id, c.id) returning id into v_new;
  perform authz.log_branch_change(b, 'pager_counter.qr_code_replaced', 'pager_counters', c.id,
    jsonb_build_object('qr_code_id', v_old), jsonb_build_object('qr_code_id', v_new, 'name', c.name));
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. Orders and phones at a counter
-- -----------------------------------------------------------------------------
alter table public.orders
  add column counter_id   uuid,
  add column pickup_code  text,          -- only when the cashier took the order
  add column paid_at      timestamptz,
  add column paid_by      uuid references auth.users (id) on delete set null,
  add column paid_total   numeric,
  add constraint orders_counter_fkey
    foreign key (counter_id, branch_id, brand_id, customer_id)
    references public.pager_counters (id, branch_id, brand_id, customer_id) on delete restrict,
  add constraint orders_counter_for_pager check ((source = 'pager') = (counter_id is not null)),
  add constraint orders_paid_with_total check ((paid_at is null) = (paid_total is null));
create index orders_pager_idx on public.orders (branch_id, business_date) where source = 'pager';

-- Rule 3: one order per phone is a rule for tables only.
drop index public.orders_one_per_phone;
create unique index orders_one_per_phone on public.orders (guest_session_id) where source = 'qr';
create index orders_guest_idx on public.orders (guest_session_id) where guest_session_id is not null;

drop trigger orders_protect on public.orders;
create trigger orders_protect before update or delete on public.orders
  for each row execute function authz.protect_sent_order('created_by', 'guest_session_id', 'paid_at', 'paid_by', 'paid_total');

alter table public.guest_sessions
  alter column table_id drop not null,
  alter column qr_code_id drop not null,
  add column counter_id       uuid,
  add column counter_code_id  uuid references public.pager_counter_codes (id) on delete restrict,
  add column claim_tries      int not null default 0,
  add constraint guest_sessions_counter_fkey
    foreign key (counter_id, branch_id, brand_id, customer_id)
    references public.pager_counters (id, branch_id, brand_id, customer_id) on delete restrict,
  add constraint guest_sessions_table_or_counter check (
    (table_id is null) = (qr_code_id is null) and (counter_id is null) = (counter_code_id is null)
    and (table_id is null) <> (counter_id is null) and (counter_id is null or table_session_id is null));
create index guest_sessions_counter_idx on public.guest_sessions (counter_id, created_at);
grant select (counter_id) on public.guest_sessions to authenticated;

-- Archiving would disconnect the guests who are still waiting.
create function authz.check_counter_archiving()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.lock_branch_orders(new.branch_id);
  if exists (
       select 1 from public.orders o
       join public.order_items i on i.order_id = o.id
       join public.branches b on b.id = o.branch_id
       where o.counter_id = new.id and i.status in ('waiting_payment', 'sent', 'preparing', 'ready')
         and o.business_date >= authz.business_date(b.time_zone, now())) then
    raise exception 'This counter still has orders to finish' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function authz.check_counter_archiving() from public, anon, authenticated;
create trigger pager_counters_check_archiving before update of archived_at on public.pager_counters
  for each row when (old.archived_at is null and new.archived_at is not null)
  execute function authz.check_counter_archiving();

-- Random letters and digits without look-alikes (no 0, O, 1, I, L).
create function authz.short_code(p_length int)
returns text
language sql
volatile
security definer
set search_path = ''
as $$
  select string_agg(substr('23456789ABCDEFGHJKMNPQRSTUVWXYZ', get_byte(r.x, n) % 31 + 1, 1), '' order by n)
  from (select sha256(uuid_send(gen_random_uuid()) || uuid_send(gen_random_uuid())) as x) r,
       generate_series(0, p_length - 1) as n;
$$;

-- Same as before, with the counter added. Nothing changes for tables.
drop function authz.save_batch(public.branches, text, uuid, uuid, jsonb, uuid, text, numeric, boolean, text, uuid);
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
  p_first_status      text,
  p_guest_session_id  uuid default null,
  p_counter_id        uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- A guest is nobody, even when staff happen to be signed in on that phone.
  me         uuid := case when p_guest_session_id is null then auth.uid() end;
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
    if bt.branch_id <> b.id or bt.created_by is distinct from me
       or bt.guest_session_id is distinct from p_guest_session_id then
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
      v_session := authz.table_session(b, p_table_id, p_order_id is null, p_guest_session_id);
    end if;

    if p_order_id is null then
      insert into public.order_counters as c (branch_id, business_date, last_no)
      values (b.id, v_today, 1)
      on conflict (branch_id, business_date) do update set last_no = c.last_no + 1
      returning last_no into o.order_no;

      insert into public.orders
        (customer_id, brand_id, branch_id, source, table_session_id, business_date, order_no, currency, guest_name,
         created_by, guest_session_id, counter_id, pickup_code)
      values (b.customer_id, b.brand_id, b.id, p_source, v_session, v_today, o.order_no, b.currency, v_name,
              me, p_guest_session_id, p_counter_id,
              -- The cashier took it: with this the guest's phone can follow it.
              case when p_counter_id is not null and p_guest_session_id is null then authz.short_code(4) end)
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
       service_percent, tax_percent, calculation_rule, service_charge, tax, total,
       created_by, guest_session_id)
    values
      (b.customer_id, b.brand_id, b.id, o.id,
       (select coalesce(max(x.batch_no), 0) + 1 from public.order_batches x where x.order_id = o.id),
       p_submission_id, (v_price ->> 'subtotal')::numeric,
       (v_price ->> 'service_percent')::numeric, (v_price ->> 'tax_percent')::numeric, v_price ->> 'calculation_rule',
       (v_price ->> 'service_charge')::numeric, (v_price ->> 'tax')::numeric, (v_price ->> 'total')::numeric,
       me, p_guest_session_id)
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
      jsonb_build_object('batch_no', bt.batch_no, 'lines', v_line_no, 'total', bt.total),
      null, p_guest_session_id);
  end if;

  return jsonb_build_object(
    'order_id', o.id, 'order_no', o.order_no, 'batch_id', bt.id, 'batch_no', bt.batch_no,
    'table_session_id', o.table_session_id, 'total', bt.total, 'currency', o.currency);
end;
$$;

-- Rule 2: the total of what was not cancelled, with the rates it was sent with.
create function authz.pager_due(p_order_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(s.subtotal + c.service_charge + c.tax), 0)
  from public.orders o
  join public.order_batches ob on ob.order_id = o.id
  cross join lateral (select coalesce(sum(i.line_total), 0) as subtotal from public.order_items i
                      where i.batch_id = ob.id and i.status <> 'cancelled') s
  cross join lateral public.calculate_charges(s.subtotal, ob.service_percent, ob.tax_percent, public.currency_decimals(o.currency)) c
  where o.id = p_order_id;
$$;

-- For a Pager order, waiting starts when it was paid.
create or replace function authz.kitchen_list(b public.branches, p_station_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
set jit = off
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
           'status', i.status, 'sent_at', coalesce(o.paid_at, i.created_at), 'status_changed_at', i.status_changed_at)
         order by coalesce(o.paid_at, i.created_at), o.order_no, i.line_no), '[]')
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

create or replace function public.guest_prep_times(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, false);
  return (
    select coalesce(jsonb_object_agg(d.product_id, d.minutes), '{}')
    from (
      select i.product_id,
             greatest(5, ceil(percentile_cont(0.5) within group (order by extract(epoch from r.ready_at - coalesce(o.paid_at, i.created_at))) / 300) * 5)::int as minutes
      from (
        select e.order_item_id, max(e.created_at) as ready_at   -- the last time, if it was undone
        from public.order_events e
        where e.branch_id = (x.b).id and e.event = 'item_moved' and e.details ->> 'to' = 'ready'
          and e.created_at > now() - interval '14 days'
        group by e.order_item_id
      ) r
      join public.order_items i on i.id = r.order_item_id and i.status in ('ready', 'served')
      join public.orders o on o.id = i.order_id
      group by i.product_id
      having count(*) >= 20
    ) d);
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Staff: taking an order, Paid, and the list of the counter
-- -----------------------------------------------------------------------------
create function public.place_pager_order(
  p_branch_id       uuid,
  p_counter_id      uuid,
  p_items           jsonb,
  p_submission_id   uuid,
  p_guest_name      text default null,
  p_expected_total  numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b       public.branches := authz.open_branch_for_orders(p_branch_id, 'orders.take');
  v_sent  jsonb;
begin
  if not exists (select 1 from public.pager_counters where id = p_counter_id and branch_id = b.id and archived_at is null) then
    raise exception 'Counter not found' using errcode = 'no_data_found';
  end if;
  v_sent := authz.save_batch(b, 'pager', null, null, p_items, p_submission_id, p_guest_name, p_expected_total,
                             false, 'waiting_payment', null, p_counter_id);
  return v_sent || (select jsonb_build_object('pickup_code', o.pickup_code)
                    from public.orders o where o.id = (v_sent ->> 'order_id')::uuid);
end;
$$;

-- p_expected_total: the amount the cashier saw and took (rule 2).
create function public.mark_order_paid(p_order_id uuid, p_expected_total numeric)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  o      public.orders%rowtype;
  b      public.branches;
  v_due  numeric;
begin
  select * into o from public.orders where id = p_order_id and source = 'pager';
  begin
    b := authz.open_branch_for_orders(o.branch_id, 'orders.mark_paid');
  exception when no_data_found then
    raise exception 'Order not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);
  select * into o from public.orders where id = p_order_id;
  if o.paid_at is not null then
    return;   -- pressed twice
  end if;
  if not exists (select 1 from public.order_items where order_id = o.id and status = 'waiting_payment') then
    raise exception 'This order was cancelled' using errcode = 'check_violation';
  end if;
  v_due := authz.pager_due(o.id);
  if p_expected_total is distinct from v_due then
    raise exception 'The amount has changed. Check the new amount' using errcode = 'check_violation';
  end if;

  update public.orders set paid_at = now(), paid_by = auth.uid(), paid_total = v_due where id = o.id;
  update public.order_items set status = 'sent', status_changed_at = now()
  where order_id = o.id and status = 'waiting_payment';
  perform authz.log_order_event(b, 'order_paid', null, o.id, null, jsonb_build_object('total', v_due));
  perform authz.log_branch_change(b, 'order.paid', 'orders', o.id, null,
    jsonb_build_object('order_no', o.order_no, 'total', v_due, 'currency', o.currency));
end;
$$;

-- Today's counter orders that still need something, and those finished in the
-- last 10 minutes (so that a wrong tap can be undone).
create function public.pager_orders(p_branch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set jit = off
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'orders.view');
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', o.id, 'order_no', o.order_no, 'guest_name', o.guest_name, 'currency', o.currency,
             'counter_id', o.counter_id, 'counter_name', c.name, 'created_at', o.created_at, 'paid_at', o.paid_at,
             'due', coalesce(o.paid_total, authz.pager_due(o.id)),
             -- Only until a phone follows the order.
             'pickup_code', case when o.guest_session_id is null then o.pickup_code end,
             'items', (
               select jsonb_agg(jsonb_build_object(
                        'id', i.id, 'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', i.quantity,
                        'line_total', i.line_total, 'note', i.note, 'status', i.status,
                        'options', (select coalesce(jsonb_agg(jsonb_build_object('name_en', x.name_en, 'name_ar', x.name_ar)
                                                              order by x.line_no), '[]')
                                    from public.order_item_options x where x.order_item_id = i.id)) order by i.line_no)
               from public.order_items i where i.order_id = o.id))
           order by coalesce(o.paid_at, o.created_at), o.order_no), '[]')
    from public.orders o
    join public.pager_counters c on c.id = o.counter_id
    where o.branch_id = b.id and o.source = 'pager'
      and o.business_date >= authz.business_date(b.time_zone, now())
      and exists (select 1 from public.order_items i where i.order_id = o.id
                  and (i.status in ('waiting_payment', 'sent', 'preparing', 'ready')
                       or (i.status = 'served' and i.status_changed_at > now() - interval '10 minutes'))));
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. The guest door, now also for counters
-- -----------------------------------------------------------------------------
create or replace function public.guest_scan(p_code text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code     text := left(p_code, 100);
  v_key      text := left(p_key, 100);
  q          public.table_qr_codes%rowtype;
  t          public.dining_tables%rowtype;
  cc         public.pager_counter_codes%rowtype;
  c          public.pager_counters%rowtype;
  b          public.branches%rowtype;
  v_session  uuid;
begin
  select * into q from public.table_qr_codes where code = v_code and replaced_at is null;
  if found then
    select * into t from public.dining_tables where id = q.table_id and archived_at is null;
  else
    select * into cc from public.pager_counter_codes where code = v_code and replaced_at is null;
    select * into c from public.pager_counters where id = cc.counter_id and archived_at is null;
  end if;
  select * into b from public.branches where id = coalesce(t.branch_id, c.branch_id);
  if b.id is null or authz.place_is_archived(b.customer_id, b.brand_id, b.id) then
    raise exception 'This code does not work. Please ask our staff' using errcode = 'no_data_found';
  end if;
  if not coalesce(t.is_in_use, c.is_in_use) then
    if t.id is not null then
      raise exception 'This table is out of use' using errcode = 'check_violation';
    end if;
    raise exception 'This counter is closed' using errcode = 'check_violation';
  end if;

  perform authz.lock_branch_orders(b.id);
  if t.id is not null then
    v_session := authz.table_session(b, t.id, false);   -- also ends yesterday's
  end if;

  update public.guest_sessions
  set qr_code_id = q.id, counter_code_id = cc.id, table_session_id = v_session, last_seen_at = now()
  where key_hash = authz.scramble(v_key) and ended_at is null
    and table_id is not distinct from t.id and counter_id is not distinct from c.id
    and (table_session_id is null or table_session_id = v_session);
  if not found then
    if (select count(*) from public.guest_sessions
        where (qr_code_id = q.id and table_id = t.id or counter_code_id = cc.id and counter_id = c.id)
          and created_at > now() - interval '1 hour') >= (case when t.id is not null then 60 else 300 end) then
      raise exception 'Too many phones have scanned this table. Please ask our staff'
        using errcode = 'check_violation', detail = 'too_many';
    end if;
    v_key := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
    insert into public.guest_sessions
      (customer_id, brand_id, branch_id, table_id, qr_code_id, table_session_id, counter_id, counter_code_id, key_hash)
    values (b.customer_id, b.brand_id, b.id, t.id, q.id, v_session, c.id, cc.id, authz.scramble(v_key));
  end if;
  return jsonb_build_object('key', v_key, 'table_name', t.name, 'counter_name', c.name);
end;
$$;

create or replace function authz.open_guest(p_key text, p_to_change boolean, out g public.guest_sessions, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash  text := authz.scramble(left(p_key, 100));
begin
  select x.* into b from public.branches x
  where x.id = (select y.branch_id from public.guest_sessions y where y.key_hash = v_hash);
  if p_to_change and b.id is not null then
    perform authz.lock_branch_orders(b.id);
  end if;
  update public.guest_sessions x set last_seen_at = now()
  where x.key_hash = v_hash and x.ended_at is null
    and x.last_seen_at < now() - interval '1 minute' and x.last_seen_at > now() - interval '3 hours';
  select x.* into g from public.guest_sessions x
  left join public.table_qr_codes q on q.id = x.qr_code_id
  left join public.table_sessions s on s.id = x.table_session_id
  left join public.pager_counter_codes cc on cc.id = x.counter_code_id
  left join public.pager_counters c on c.id = x.counter_id
  where x.key_hash = v_hash and x.ended_at is null
    and case
          when s.id is not null then s.business_date >= authz.business_date(b.time_zone, now())
          when x.last_seen_at <= now() - interval '3 hours' then false
          when x.table_id is not null then q.replaced_at is null
          -- Whoever waits for food keeps following it, even with a replaced code.
          else c.archived_at is null
               and (cc.replaced_at is null or exists (select 1 from public.orders o where o.guest_session_id = x.id))
        end;
  if not found or authz.place_is_archived(g.customer_id, g.brand_id, g.branch_id) then
    raise exception 'Please scan the code on your table again' using errcode = 'insufficient_privilege';
  end if;
end;
$$;

-- A counter that is closed takes no orders; otherwise the branch decides.
create function authz.guest_place_status(g public.guest_sessions, b public.branches)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (select 1 from public.pager_counters c where c.id = g.counter_id and not c.is_in_use)
              then 'off' else authz.guest_ordering_status(b) end;
$$;

create or replace function public.guest_menu(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, false);
  return (
    select jsonb_build_object(
      'brand_name_en', br.name_en, 'brand_name_ar', br.name_ar,
      'branch_name_en', (x.b).name_en, 'branch_name_ar', (x.b).name_ar,
      'table_name', t.name, 'counter_name', c.name, 'currency', (x.b).currency,
      'ordering', authz.guest_place_status(x.g, x.b),
      -- Only what a guest needs: no internal numbers or product codes.
      'menus', (
        select coalesce(jsonb_agg((m.x - '{menu_version_id,active_now}'::text[]) || jsonb_build_object('sections', (
                 select coalesce(jsonb_agg((s.x - 'items') || jsonb_build_object('items', (
                          select coalesce(jsonb_agg(i.x - 'sku' order by i.n), '[]')
                          from jsonb_array_elements(s.x -> 'items') with ordinality as i (x, n))) order by s.n), '[]')
                 from jsonb_array_elements(m.x -> 'sections') with ordinality as s (x, n))) order by m.n), '[]')
        from jsonb_array_elements(authz.branch_menu(x.b, now())) with ordinality as m (x, n)
        where (m.x ->> 'active_now')::boolean))
    from public.brands br
    left join public.dining_tables t on t.id = (x.g).table_id
    left join public.pager_counters c on c.id = (x.g).counter_id
    where br.id = (x.b).brand_id);
end;
$$;

create or replace function public.guest_send(
  p_key             text,
  p_items           jsonb,
  p_submission_id   uuid,
  p_guest_name      text default null,
  p_expected_total  numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_status  text;
  v_sent    jsonb;
  v_again   boolean;
  v_pager   boolean;
begin
  select * into x from authz.open_guest(p_key, true);
  v_pager := (x.g).counter_id is not null;

  -- The same press of Send again only gets its answer, whatever the time is.
  v_again := exists (select 1 from public.order_batches
                     where submission_id = p_submission_id and guest_session_id = (x.g).id);
  if not v_again then
    v_status := authz.guest_place_status(x.g, x.b);
    if v_status <> 'open' then
      raise exception 'Ordering is not possible right now' using errcode = 'check_violation', detail = v_status;
    end if;
    if jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > 20 then
      raise exception 'This order is too large' using errcode = 'invalid_parameter_value';
    end if;
    if v_pager and (select count(*) from public.orders o where o.guest_session_id = (x.g).id and o.paid_at is null
                    and exists (select 1 from public.order_items i where i.order_id = o.id and i.status = 'waiting_payment')) >= 2 then
      raise exception 'Please pay for your orders at the counter first' using errcode = 'check_violation', detail = 'unpaid';
    end if;
    if (select count(*) from public.order_batches
        where guest_session_id = (x.g).id and created_at > now() - interval '10 minutes') >= 5
       or (select count(*) from public.order_batches ob join public.orders o on o.id = ob.order_id
           where (o.table_session_id = (x.g).table_session_id or o.counter_id = (x.g).counter_id)
             and ob.guest_session_id is not null
             and ob.created_at > now() - interval '10 minutes') >= (case when v_pager then 60 else 30 end) then
      raise exception 'Too many orders in a short time. Please ask our staff'
        using errcode = 'check_violation', detail = 'too_many';
    end if;
  end if;

  if v_pager then
    v_sent := authz.save_batch(x.b, 'pager', null, null, p_items, p_submission_id, p_guest_name, p_expected_total,
                               true, 'waiting_payment', (x.g).id, (x.g).counter_id);
  else
    v_sent := authz.save_batch(x.b, 'qr', (x.g).table_id,
      (select o.id from public.orders o where o.guest_session_id = (x.g).id),
      p_items, p_submission_id, p_guest_name, p_expected_total, true, 'sent', (x.g).id);
  end if;

  if not v_again and (select sum(quantity) from public.order_items
                      where batch_id = (v_sent ->> 'batch_id')::uuid) > 40 then
    raise exception 'This order is too large' using errcode = 'invalid_parameter_value';   -- undoes everything
  end if;
  return jsonb_build_object('order_no', v_sent -> 'order_no', 'total', v_sent -> 'total', 'currency', v_sent -> 'currency');
end;
$$;

create or replace function public.guest_orders(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  x        record;
  v_pager  boolean;
begin
  select * into x from authz.open_guest(p_key, false);
  v_pager := (x.g).counter_id is not null;
  return jsonb_build_object(
    'table_name', (select t.name from public.dining_tables t where t.id = (x.g).table_id),
    'counter_name', (select c.name from public.pager_counters c where c.id = (x.g).counter_id),
    'announce_each_item', (select c.announce_each_item from public.pager_counters c where c.id = (x.g).counter_id),
    'ordering', authz.guest_place_status(x.g, x.b),
    'orders', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'order_no', o.order_no, 'mine', o.guest_session_id is not distinct from (x.g).id,
               'guest_name', o.guest_name, 'currency', o.currency, 'paid', o.paid_at is not null,
               'total', case when v_pager then coalesce(o.paid_total, authz.pager_due(o.id))
                             else (select sum(ob.total) from public.order_batches ob where ob.order_id = o.id) end,
               'items', (
                 select jsonb_agg(jsonb_build_object(
                          'item_id', i.id, 'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', i.quantity,
                          'line_total', i.line_total, 'note', i.note, 'status', i.status, 'sent_at', i.created_at,
                          'can_cancel', i.status = case when v_pager then 'waiting_payment' else 'sent' end
                                        and ob.guest_session_id is not distinct from (x.g).id,
                          'options', (select coalesce(jsonb_agg(jsonb_build_object('name_en', op.name_en, 'name_ar', op.name_ar)
                                                                order by op.line_no), '[]')
                                      from public.order_item_options op where op.order_item_id = i.id))
                        order by ob.batch_no, i.line_no)
                 from public.order_items i join public.order_batches ob on ob.id = i.batch_id
                 where i.order_id = o.id))
             order by o.order_no), '[]')
      from public.orders o
      where case when v_pager   -- rule 3: only this phone's
              then o.guest_session_id = (x.g).id and o.created_at > now() - interval '12 hours'
              else o.table_session_id = (x.g).table_session_id end));
end;
$$;

create or replace function public.guest_cancel_items(p_key text, p_item_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
  i  record;
begin
  select * into x from authz.open_guest(p_key, true);
  for i in select * from authz.lock_items(x.b, p_item_ids, null) loop
    -- Rule 7. Another phone's item is "not found".
    if not exists (select 1 from public.order_items oi join public.order_batches ob on ob.id = oi.batch_id
                   where oi.id = i.id and ob.guest_session_id = (x.g).id) then
      raise exception 'Item not found' using errcode = 'no_data_found';
    end if;
    continue when i.status = 'cancelled';
    -- Once it is paid, cancelling means giving money back: staff do that.
    if (x.g).counter_id is not null and i.status <> 'waiting_payment' then
      raise exception 'This order is already paid. Please ask our staff' using errcode = 'check_violation';
    end if;
    if i.status not in ('waiting_payment', 'sent') then
      raise exception 'The kitchen has already started this item. Please ask our staff'
        using errcode = 'check_violation', detail = i.id::text;
    end if;
    perform authz.cancel_one_item(x.b, i.id, null, (x.g).id);
  end loop;
end;
$$;

-- Rule 5. Answers true or false; a wrong try is counted, so it is no error.
create function public.guest_follow_order(p_key text, p_order_no int, p_pickup_code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  x           record;
  v_order_id  uuid;
begin
  select * into x from authz.open_guest(p_key, true);
  if (x.g).counter_id is null then
    raise exception 'Only for counter orders' using errcode = 'invalid_parameter_value';
  end if;
  if (x.g).claim_tries >= 10 then
    raise exception 'Too many tries. Please ask our staff' using errcode = 'check_violation', detail = 'too_many';
  end if;
  update public.orders
  set guest_session_id = (x.g).id
  where branch_id = (x.b).id and source = 'pager' and order_no = p_order_no
    and business_date = authz.business_date((x.b).time_zone, now())
    and guest_session_id is null
    and pickup_code = upper(regexp_replace(left(p_pickup_code, 20), '\s', '', 'g'))
  returning id into v_order_id;
  if v_order_id is null then
    update public.guest_sessions set claim_tries = claim_tries + 1 where id = (x.g).id;
    return false;
  end if;
  perform authz.log_order_event(x.b, 'phone_follows', null, v_order_id, null, null, null, (x.g).id);
  return true;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.short_code(int),
  authz.save_batch(public.branches, text, uuid, uuid, jsonb, uuid, text, numeric, boolean, text, uuid, uuid),
  authz.pager_due(uuid),
  authz.guest_place_status(public.guest_sessions, public.branches)
  from public, anon, authenticated;
revoke all on function
  public.replace_counter_qr_code(uuid),
  public.place_pager_order(uuid, uuid, jsonb, uuid, text, numeric),
  public.mark_order_paid(uuid, numeric),
  public.pager_orders(uuid),
  public.guest_follow_order(text, int, text)
  from public, anon;
grant execute on function
  public.replace_counter_qr_code(uuid),
  public.place_pager_order(uuid, uuid, jsonb, uuid, text, numeric),
  public.mark_order_paid(uuid, numeric),
  public.pager_orders(uuid)
  to authenticated;
grant execute on function public.guest_follow_order(text, int, text) to anon, authenticated;

alter table public.pager_counters      enable row level security;
alter table public.pager_counter_codes enable row level security;
revoke all on table public.pager_counters, public.pager_counter_codes from anon, authenticated;
grant select on table public.pager_counters, public.pager_counter_codes to authenticated;
grant insert (customer_id, brand_id, branch_id, name, is_in_use, announce_each_item) on public.pager_counters to authenticated;
grant update (name, is_in_use, announce_each_item, archived_at) on public.pager_counters to authenticated;

create policy pager_counters_select on public.pager_counters
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
create policy pager_counters_insert on public.pager_counters
  for insert to authenticated with check (authz.has_permission('order_setup.manage', customer_id, brand_id, branch_id));
create policy pager_counters_update on public.pager_counters
  for update to authenticated
  using (authz.has_permission('order_setup.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('order_setup.manage', customer_id, brand_id, branch_id));
-- pager_counter_codes: the trigger and replace_counter_qr_code() write it.
create policy pager_counter_codes_select on public.pager_counter_codes
  for select to authenticated using (authz.has_permission('order_setup.manage', customer_id, brand_id, branch_id));
