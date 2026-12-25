-- =============================================================================
-- Migration: the guest door (Phase 4, step 4)
-- =============================================================================
-- Guests scan a table's QR code and order from their own phone, without an
-- account. This is the first part of the system that anyone on the internet
-- can reach, so it is kept as small as possible.
--
-- New table: guest_sessions, one guest's phone at one table.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
--
-- What a phone can call (nothing else, and never a table directly):
--   guest_scan(code, key)      the table's code > the phone's own key
--   guest_menu(key)            the menu that is active now, and if ordering is on
--   guest_quote(key, items)    prices, service charge, tax and total
--   guest_send(key, items, ..) one press of Send
--   guest_orders(key)          every order at the table, with its steps
--   guest_cancel_items(key, items)
--
-- New for staff (orders.take):
--   confirm_table_guests(session)  "yes, somebody is sitting there"
--   reject_guest_order(order)      nobody is: cancel it, disconnect the phone
--
-- Rules enforced by the database itself:
--   1. A wrong, replaced or invented code always gets the same answer. So does
--      a wrong or ended key.
--   2. The database keeps only a scrambled form (SHA-256) of a phone's key.
--   3. A key works at one table for one stay. Freeing the table, or the end of
--      the working day, ends it. A phone that scanned but did not order yet
--      joins when the table's session starts, if it was active in the last 15
--      minutes; otherwise it must scan again. So a phone from earlier guests
--      never sees later guests' orders.
--   4. Replacing a QR code ends the phones that scanned it and have not
--      joined a table session yet.
--   5. Guests order only while QR ordering is open, only from menus active
--      now, and only at a table in use. Staff rules (step 1) do not change.
--   6. Limits against misuse, chosen generously for real tables:
--        one Send     at most 20 lines and 40 dishes
--        one phone    at most 5 Sends in 10 minutes
--        one table    at most 30 Sends in 10 minutes, 60 new phones an hour
--                     (counted per code, so replacing an abused code helps at once)
--   7. Every phone sees all orders of the current table session (owner's
--      decision), but cancels only what it sent itself, and only until the
--      kitchen starts.
--   8. A guest is never recorded as a staff member, even when staff are signed
--      in on the same phone.
--
-- NOT in this step: the guest pages, dish photos for guests, the notice on the
-- staff screens and preparation times (step 5); the Pager (step 6).
--
-- Error codes the page can show:
--   P0002 code does not work   42501 scan again   22023 invalid input
--   23514 not possible now (for ordering, DETAIL is the reason:
--         off, paused, closed, last_order_passed or too_many)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Phones
-- -----------------------------------------------------------------------------
create table public.guest_sessions (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  table_id          uuid not null,
  qr_code_id        uuid not null references public.table_qr_codes (id) on delete restrict,
  table_session_id  uuid,                -- empty = scanned, but nobody ordered at the table yet
  key_hash          text not null unique,
  created_at        timestamptz not null default now(),
  last_seen_at      timestamptz not null default now(),
  ended_at          timestamptz,

  constraint guest_sessions_table_fkey
    foreign key (table_id, branch_id, brand_id, customer_id)
    references public.dining_tables (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint guest_sessions_session_fkey
    foreign key (table_session_id, branch_id, brand_id, customer_id)
    references public.table_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint guest_sessions_id_branch_key unique (id, branch_id)
);

create index guest_sessions_table_idx on public.guest_sessions (table_id, created_at);
create index guest_sessions_session_idx on public.guest_sessions (table_session_id);
create index guest_sessions_customer_id_idx on public.guest_sessions (customer_id);

comment on table public.guest_sessions is
  'One guest''s phone at one table for one stay. No name, number or email is kept here.';

-- Did a guest start this session, and did staff look?
alter table public.table_sessions
  add column opened_by_guest    boolean not null default false,
  add column guests_checked_at  timestamptz,
  add column guests_checked_by  uuid references auth.users (id) on delete set null;

-- Which phone. Empty for staff.
alter table public.orders        add column guest_session_id uuid;
alter table public.order_batches add column guest_session_id uuid;
alter table public.order_events  add column guest_session_id uuid;
alter table public.orders        add constraint orders_guest_fkey
  foreign key (guest_session_id, branch_id) references public.guest_sessions (id, branch_id) on delete restrict;
alter table public.order_batches add constraint order_batches_guest_fkey
  foreign key (guest_session_id, branch_id) references public.guest_sessions (id, branch_id) on delete restrict;
alter table public.order_events  add constraint order_events_guest_fkey
  foreign key (guest_session_id, branch_id) references public.guest_sessions (id, branch_id) on delete restrict;

-- One order per phone; ordering again adds a batch.
create unique index orders_one_per_phone on public.orders (guest_session_id) where guest_session_id is not null;
create index order_batches_guest_idx on public.order_batches (guest_session_id, created_at) where guest_session_id is not null;

-- Rule 3: phones follow the table session.
create function authz.phones_follow_session()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.closed_at is not null then
    update public.guest_sessions set ended_at = now() where table_session_id = new.id and ended_at is null;
    return null;
  end if;
  if tg_op = 'UPDATE' then   -- the guests moved
    update public.guest_sessions set table_id = new.table_id where table_session_id = new.id;
  end if;
  update public.guest_sessions
  set table_session_id = case when last_seen_at > now() - interval '15 minutes' then new.id end,
      ended_at         = case when last_seen_at > now() - interval '15 minutes' then null else now() end
  where table_id = new.table_id and table_session_id is null and ended_at is null;
  return null;
end;
$$;

revoke all on function authz.phones_follow_session() from public, anon, authenticated;
create trigger table_sessions_phones_join after insert on public.table_sessions
  for each row execute function authz.phones_follow_session();
create trigger table_sessions_phones_follow after update of table_id, closed_at on public.table_sessions
  for each row when (old.table_id <> new.table_id or (old.closed_at is null and new.closed_at is not null))
  execute function authz.phones_follow_session();

-- -----------------------------------------------------------------------------
-- 2. The ordering engine learns about guests
-- -----------------------------------------------------------------------------
-- Same as before, with the phone added. Nothing changes for staff.
drop function authz.log_order_event(public.branches, text, uuid, uuid, uuid, jsonb, uuid);
create function authz.log_order_event(
  b public.branches, p_event text, p_session_id uuid, p_order_id uuid, p_item_id uuid, p_details jsonb,
  p_device_id uuid default null, p_guest_session_id uuid default null
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.order_events
    (customer_id, brand_id, branch_id, table_session_id, order_id, order_item_id, event, details,
     actor_user_id, device_id, guest_session_id)
  values (b.customer_id, b.brand_id, b.id, p_session_id, p_order_id, p_item_id, p_event, p_details,
          case when p_device_id is null and p_guest_session_id is null then auth.uid() end,
          p_device_id, p_guest_session_id);
$$;

drop function authz.table_session(public.branches, uuid, boolean);
create function authz.table_session(b public.branches, p_table_id uuid, p_create boolean, p_guest_session_id uuid default null)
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
    insert into public.table_sessions (customer_id, brand_id, branch_id, table_id, business_date, created_by, opened_by_guest)
    values (b.customer_id, b.brand_id, b.id, p_table_id, v_today,
            case when p_guest_session_id is null then auth.uid() end, p_guest_session_id is not null)
    returning id into v_id;
    perform authz.log_order_event(b, 'session_opened', v_id, null, null, null, null, p_guest_session_id);
  end if;
  return v_id;
end;
$$;

drop function authz.save_batch(public.branches, text, uuid, uuid, jsonb, uuid, text, numeric, boolean, text);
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
  p_guest_session_id  uuid default null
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
         created_by, guest_session_id)
      values (b.customer_id, b.brand_id, b.id, p_source, v_session, v_today, o.order_no, b.currency, v_name,
              me, p_guest_session_id)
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

-- Cancels one item that the caller has already checked. Goes to the order's
-- history and to the audit log.
create function authz.cancel_one_item(b public.branches, p_item_id uuid, p_reason text, p_guest_session_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  i  public.order_items%rowtype;
  o  public.orders%rowtype;
begin
  select * into i from public.order_items where id = p_item_id;
  select * into o from public.orders where id = i.order_id;
  update public.order_items set status = 'cancelled', status_changed_at = now() where id = i.id;
  perform authz.log_order_event(b, 'item_cancelled', o.table_session_id, o.id, i.id,
    jsonb_strip_nulls(jsonb_build_object('from', i.status, 'reason', p_reason)), null, p_guest_session_id);
  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (case when p_guest_session_id is null then auth.uid() end, 'order_item.cancelled',
          b.customer_id, b.brand_id, b.id, 'order_items', i.id::text,
          jsonb_build_object('status', i.status),
          jsonb_strip_nulls(jsonb_build_object(
            'status', 'cancelled', 'reason', p_reason, 'order_no', o.order_no, 'name_en', i.name_en,
            'name_ar', i.name_ar, 'quantity', i.quantity, 'by_guest', nullif(p_guest_session_id is not null, false))));
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Scanning
-- -----------------------------------------------------------------------------
-- p_key: the key this phone already has, if any. Scanning again at the same
-- table keeps the same key, so its order stays its own.
create function public.guest_scan(p_code text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q          public.table_qr_codes%rowtype;
  t          public.dining_tables%rowtype;
  b          public.branches%rowtype;
  v_key      text := left(p_key, 100);
  v_session  uuid;
begin
  select * into q from public.table_qr_codes where code = left(p_code, 100) and replaced_at is null;
  if found then
    select * into t from public.dining_tables where id = q.table_id and archived_at is null;
  end if;
  if t.id is null or authz.place_is_archived(q.customer_id, q.brand_id, q.branch_id) then   -- rule 1
    raise exception 'This code does not work. Please ask our staff' using errcode = 'no_data_found';
  end if;
  if not t.is_in_use then
    raise exception 'This table is out of use' using errcode = 'check_violation';
  end if;
  select * into b from public.branches where id = q.branch_id;

  perform authz.lock_branch_orders(b.id);
  v_session := authz.table_session(b, t.id, false);   -- also ends yesterday's

  update public.guest_sessions
  set qr_code_id = q.id, table_session_id = v_session, last_seen_at = now()
  where key_hash = authz.scramble(v_key) and ended_at is null and table_id = t.id
    and (table_session_id is null or table_session_id = v_session);
  if not found then
    if (select count(*) from public.guest_sessions
        where table_id = t.id and qr_code_id = q.id and created_at > now() - interval '1 hour') >= 60 then
      raise exception 'Too many phones have scanned this table. Please ask our staff'
        using errcode = 'check_violation', detail = 'too_many';
    end if;
    v_key := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
    insert into public.guest_sessions (customer_id, brand_id, branch_id, table_id, qr_code_id, table_session_id, key_hash)
    values (b.customer_id, b.brand_id, b.id, t.id, q.id, v_session, authz.scramble(v_key));
  end if;
  return jsonb_build_object('key', v_key, 'table_name', t.name);
end;
$$;

-- The phone that belongs to a key, or always the same error (rules 1, 3, 4).
-- p_to_change: also take the branch's turn, so nothing moves meanwhile.
create function authz.open_guest(p_key text, p_to_change boolean, out g public.guest_sessions, out b public.branches)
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
  join public.table_qr_codes q on q.id = x.qr_code_id
  left join public.table_sessions s on s.id = x.table_session_id
  where x.key_hash = v_hash and x.ended_at is null
    and case when s.id is null
          then q.replaced_at is null and x.last_seen_at > now() - interval '3 hours'
          else s.business_date >= authz.business_date(b.time_zone, now())
        end;
  if not found or authz.place_is_archived(g.customer_id, g.brand_id, g.branch_id) then
    raise exception 'Please scan the code on your table again' using errcode = 'insufficient_privilege';
  end if;
end;
$$;

-- off | paused | closed | last_order_passed | open
create function authz.guest_ordering_status(b public.branches)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.customers c where c.id = b.customer_id and c.status = 'suspended')
      or not exists (select 1 from public.branch_rates_on(b.id)) then 'off'
    else coalesce(public.qr_ordering_status(b.id), 'off')
  end;
$$;

-- -----------------------------------------------------------------------------
-- 4. The menu, prices and sending
-- -----------------------------------------------------------------------------
create function public.guest_menu(p_key text)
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
      'table_name', t.name, 'currency', (x.b).currency,
      'ordering', authz.guest_ordering_status(x.b),
      -- Only what a guest needs: no internal numbers or product codes.
      'menus', (
        select coalesce(jsonb_agg((m.x - '{menu_version_id,active_now}'::text[]) || jsonb_build_object('sections', (
                 select coalesce(jsonb_agg((s.x - 'items') || jsonb_build_object('items', (
                          select coalesce(jsonb_agg(i.x - 'sku' order by i.n), '[]')
                          from jsonb_array_elements(s.x -> 'items') with ordinality as i (x, n))) order by s.n), '[]')
                 from jsonb_array_elements(m.x -> 'sections') with ordinality as s (x, n))) order by m.n), '[]')
        from jsonb_array_elements(authz.branch_menu(x.b, now())) with ordinality as m (x, n)
        where (m.x ->> 'active_now')::boolean))
    from public.brands br, public.dining_tables t
    where br.id = (x.b).brand_id and t.id = (x.g).table_id);
end;
$$;

create function public.guest_quote(p_key text, p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, false);
  if jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > 20 then
    raise exception 'This order is too large' using errcode = 'invalid_parameter_value';
  end if;
  return authz.price_order(x.b, p_items, true);
end;
$$;

create function public.guest_send(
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
begin
  select * into x from authz.open_guest(p_key, true);

  -- The same press of Send again only gets its answer, whatever the time is.
  v_again := exists (select 1 from public.order_batches
                     where submission_id = p_submission_id and guest_session_id = (x.g).id);
  if not v_again then
    v_status := authz.guest_ordering_status(x.b);   -- rule 5
    if v_status <> 'open' then
      raise exception 'Ordering is not possible right now' using errcode = 'check_violation', detail = v_status;
    end if;
    -- Rule 6.
    if jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > 20 then
      raise exception 'This order is too large' using errcode = 'invalid_parameter_value';
    end if;
    if (select count(*) from public.order_batches
        where guest_session_id = (x.g).id and created_at > now() - interval '10 minutes') >= 5
       or (select count(*) from public.order_batches ob join public.orders o on o.id = ob.order_id
           where o.table_session_id = (x.g).table_session_id and ob.guest_session_id is not null
             and ob.created_at > now() - interval '10 minutes') >= 30 then
      raise exception 'Too many orders in a short time. Please ask our staff'
        using errcode = 'check_violation', detail = 'too_many';
    end if;
  end if;

  v_sent := authz.save_batch(x.b, 'qr', (x.g).table_id,
    (select o.id from public.orders o where o.guest_session_id = (x.g).id),
    p_items, p_submission_id, p_guest_name, p_expected_total, true, 'sent', (x.g).id);

  if not v_again and (select sum(quantity) from public.order_items
                      where batch_id = (v_sent ->> 'batch_id')::uuid) > 40 then
    raise exception 'This order is too large' using errcode = 'invalid_parameter_value';   -- undoes everything
  end if;
  return jsonb_build_object('order_no', v_sent -> 'order_no', 'total', v_sent -> 'total', 'currency', v_sent -> 'currency');
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Following and cancelling
-- -----------------------------------------------------------------------------
-- The page asks this every few seconds.
create function public.guest_orders(p_key text)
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
  return jsonb_build_object(
    'table_name', (select t.name from public.dining_tables t where t.id = (x.g).table_id),
    'ordering', authz.guest_ordering_status(x.b),
    'orders', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'order_no', o.order_no, 'mine', o.guest_session_id is not distinct from (x.g).id,
               'guest_name', o.guest_name, 'currency', o.currency,
               'total', (select sum(ob.total) from public.order_batches ob where ob.order_id = o.id),
               'items', (
                 select jsonb_agg(jsonb_build_object(
                          'item_id', i.id, 'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', i.quantity,
                          'line_total', i.line_total, 'note', i.note, 'status', i.status, 'sent_at', i.created_at,
                          'can_cancel', i.status = 'sent' and ob.guest_session_id is not distinct from (x.g).id,
                          'options', (select coalesce(jsonb_agg(jsonb_build_object('name_en', op.name_en, 'name_ar', op.name_ar)
                                                                order by op.line_no), '[]')
                                      from public.order_item_options op where op.order_item_id = i.id))
                        order by ob.batch_no, i.line_no)
                 from public.order_items i join public.order_batches ob on ob.id = i.batch_id
                 where i.order_id = o.id))
             order by o.order_no), '[]')
      from public.orders o
      where o.table_session_id = (x.g).table_session_id));
end;
$$;

create function public.guest_cancel_items(p_key text, p_item_ids uuid[])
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
    if i.status <> 'sent' then
      raise exception 'The kitchen has already started this item. Please ask our staff'
        using errcode = 'check_violation', detail = i.id::text;
    end if;
    perform authz.cancel_one_item(x.b, i.id, null, (x.g).id);
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Staff: is somebody really sitting there?
-- -----------------------------------------------------------------------------
create function public.confirm_table_guests(p_session_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_session_for_change(p_session_id);
  if (x.s).opened_by_guest and (x.s).guests_checked_at is null then
    update public.table_sessions set guests_checked_at = now(), guests_checked_by = auth.uid() where id = p_session_id;
    perform authz.log_order_event(x.b, 'guests_confirmed', p_session_id, null, null, null);
  end if;
end;
$$;

-- One tap: cancel what the kitchen has not started and disconnect the phone.
-- If nothing else is left at the table, it is free again. Items already
-- started stay for a manager to decide (step 2, rule 2); their number is
-- returned: { started, table_freed }.
create function public.reject_guest_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  o          public.orders%rowtype;
  x          record;
  i          record;
  v_started  int;
  v_freed    boolean := false;
begin
  select * into o from public.orders where id = p_order_id and guest_session_id is not null;
  begin
    select * into x from authz.open_session_for_change(o.table_session_id);
  exception when no_data_found then
    raise exception 'Order not found' using errcode = 'no_data_found';
  end;

  for i in select id from public.order_items where order_id = o.id and status = 'sent' order by created_at, line_no loop
    perform authz.cancel_one_item(x.b, i.id, 'No guests at the table', null);
  end loop;
  update public.guest_sessions set ended_at = now() where id = o.guest_session_id and ended_at is null;
  perform authz.log_order_event(x.b, 'phone_disconnected', o.table_session_id, o.id, null, null);

  select count(*) into v_started from public.order_items where order_id = o.id and status in ('preparing', 'ready');
  if (x.s).opened_by_guest and not exists (
       select 1 from public.orders a join public.order_items b on b.order_id = a.id
       where a.table_session_id = o.table_session_id and b.status <> 'cancelled') then
    perform public.free_table(o.table_session_id);
    v_freed := true;
  end if;
  return jsonb_build_object('started', v_started, 'table_freed', v_freed);
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.log_order_event(public.branches, text, uuid, uuid, uuid, jsonb, uuid, uuid),
  authz.table_session(public.branches, uuid, boolean, uuid),
  authz.save_batch(public.branches, text, uuid, uuid, jsonb, uuid, text, numeric, boolean, text, uuid),
  authz.cancel_one_item(public.branches, uuid, text, uuid),
  authz.open_guest(text, boolean),
  authz.guest_ordering_status(public.branches)
  from public, anon, authenticated;

revoke all on function
  public.guest_scan(text, text),
  public.guest_menu(text),
  public.guest_quote(text, jsonb),
  public.guest_send(text, jsonb, uuid, text, numeric),
  public.guest_orders(text),
  public.guest_cancel_items(text, uuid[]),
  public.confirm_table_guests(uuid),
  public.reject_guest_order(uuid)
  from public, anon;
grant execute on function
  public.confirm_table_guests(uuid),
  public.reject_guest_order(uuid)
  to authenticated;

-- Open to everyone: each asks for a table's code or a phone's key.
grant execute on function
  public.guest_scan(text, text),
  public.guest_menu(text),
  public.guest_quote(text, jsonb),
  public.guest_send(text, jsonb, uuid, text, numeric),
  public.guest_orders(text),
  public.guest_cancel_items(text, uuid[])
  to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 8. Row Level Security
-- -----------------------------------------------------------------------------
alter table public.guest_sessions enable row level security;
revoke all on table public.guest_sessions from anon, authenticated;
-- Staff see that phones are connected, never the scrambled key.
grant select (id, customer_id, brand_id, branch_id, table_id, table_session_id, created_at, last_seen_at, ended_at)
  on public.guest_sessions to authenticated;

create policy guest_sessions_select on public.guest_sessions
  for select to authenticated using (authz.has_permission('orders.view', customer_id, brand_id, branch_id));
