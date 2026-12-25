-- =============================================================================
-- Migration: payments, tips, cash sessions and refunds (Phase 5, step 2)
-- =============================================================================
--   cash_sessions    one cashier's time with a cash drawer
--   cash_movements   money put in or taken out of a drawer, with a reason
--   payments         one amount from one person, by one method, with its tip
--   payment_items    the dishes and quantities a payment covers
--   refunds          money given back after a bill was paid
--   refund_items     the dishes and quantities given back
--
-- Spec: docs/phase-5/bills-and-payments-spec.md
--
-- NOT in this step: screens (3), guests paying (4), tax invoices (5), online
-- payment (6). The old Paid button (mark_order_paid) keeps working until the
-- new screens replace it in step 3; it makes no bill.
--
-- Rules enforced by the database itself:
--   1. The first payment fixes the bill. It is refused if the total is no
--      longer the one the cashier saw.
--   2. Payments never add up to more than the bill, also when two people pay
--      at the same moment. When nothing is left, the bill closes as paid.
--   3. Pressing Pay twice (the same submission) records one payment.
--   4. A dish somebody paid for cannot be paid for again.
--   5. Cash needs the cashier's own open cash session. Only cash is rounded,
--      and the difference is kept with the payment.
--   6. A tip is kept apart and is never part of the bill.
--   7. A payment typed by mistake can be undone until its bill is closed.
--      Afterwards only a refund is possible. Nothing is ever deleted.
--   8. A refund is for dishes, never more than was paid, and each way of
--      paying gives back at most what it brought in. Cash can also replace a
--      card machine or CliQ, but never an online payment.
--   9. A dish that was refunded completely and not served yet is cancelled,
--      so the kitchen stops.
--  10. A Pager order reaches the kitchen when its bill is paid.
--  11. The cashier's count is saved before anyone tells them what the drawer
--      should hold. The difference is kept.
--
-- Error codes the app can show:
--   42501 not allowed   P0002 not found   22023 invalid input   23514 broken rule
--   DETAIL "no_cash_session" = open a cash session first.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('payments.take',        'Take payments and keep a cash session'),
  ('payments.refund',      'Refund paid bills and undo payments of others'),
  ('cash_sessions.view',   'See every cash session within your scope'),
  ('cash_sessions.manage', 'Close the cash session of someone else');

insert into public.role_permissions (role_id, permission_id)
select r, p
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'brand_manager', 'branch_manager']) as r
cross join unnest(array['payments.take', 'payments.refund', 'cash_sessions.view', 'cash_sessions.manage']) as p;
insert into public.role_permissions (role_id, permission_id) values
  ('cashier',                    'payments.take'),
  ('customer_group_manager',     'cash_sessions.view'),
  ('customer_authorized_person', 'cash_sessions.view'),
  ('brand_supervisor',           'cash_sessions.view');

-- -----------------------------------------------------------------------------
-- 2. Tables
-- -----------------------------------------------------------------------------
create table public.cash_sessions (
  id             uuid primary key default gen_random_uuid(),
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  cashier_id     uuid references auth.users (id) on delete set null,
  currency       char(3) not null check (currency ~ '^[A-Z]{3}$'),
  opening_float  numeric not null check (public.is_valid_money(opening_float)),   -- in the drawer at the start
  opened_at      timestamptz not null default now(),
  -- Filled in together at the end (rule 11).
  counted        numeric check (public.is_valid_money(counted)),
  expected       numeric,
  note           text check (length(btrim(note)) between 1 and 200),
  closed_at      timestamptz,
  closed_by      uuid references auth.users (id) on delete set null,

  constraint cash_sessions_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint cash_sessions_closed_together check (num_nulls(counted, expected, closed_at) in (0, 3)),
  constraint cash_sessions_id_place_key unique (id, branch_id, brand_id, customer_id)
);
create unique index cash_sessions_one_open on public.cash_sessions (branch_id, cashier_id) where closed_at is null;
create index cash_sessions_branch_idx on public.cash_sessions (branch_id, opened_at);
create index cash_sessions_customer_id_idx on public.cash_sessions (customer_id);

create table public.cash_movements (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  cash_session_id  uuid not null,
  kind             text not null check (kind in ('in', 'out')),
  amount           numeric not null check (amount > 0 and public.is_valid_money(amount)),
  reason           text not null check (length(btrim(reason)) between 1 and 200),
  created_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,

  constraint cash_movements_session_fkey
    foreign key (cash_session_id, branch_id, brand_id, customer_id)
    references public.cash_sessions (id, branch_id, brand_id, customer_id) on delete restrict
);
create index cash_movements_session_idx on public.cash_movements (cash_session_id);
create index cash_movements_customer_id_idx on public.cash_movements (customer_id);

create table public.payments (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  bill_id          uuid not null,
  method           text not null check (method in ('cash', 'card', 'cliq', 'online')),
  amount           numeric not null check (amount > 0),            -- towards the bill
  tip              numeric not null default 0 check (tip >= 0),
  rounding         numeric not null default 0,                     -- cash only, can be below zero
  cash_given       numeric check (cash_given >= amount + tip + rounding),
  reference        text check (length(btrim(reference)) between 1 and 60),   -- slip or transfer number
  cash_session_id  uuid,
  submission_id    uuid not null unique,
  status           text not null default 'succeeded' check (status in ('succeeded', 'undone')),
  created_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,
  undone_at        timestamptz,
  undone_by        uuid references auth.users (id) on delete set null,
  undone_reason    text check (length(btrim(undone_reason)) between 1 and 200),

  constraint payments_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint payments_session_fkey
    foreign key (cash_session_id, branch_id, brand_id, customer_id)
    references public.cash_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint payments_cash_has_session check ((method = 'cash') = (cash_session_id is not null)),
  constraint payments_only_cash_rounded check (method = 'cash' or (rounding = 0 and cash_given is null)),
  constraint payments_undone_with_reason check (
    num_nulls(undone_at, undone_reason) = case when status = 'undone' then 0 else 2 end),
  constraint payments_id_bill_key unique (id, bill_id)
);
create index payments_bill_idx on public.payments (bill_id);
create index payments_session_idx on public.payments (cash_session_id) where cash_session_id is not null;
create index payments_customer_id_idx on public.payments (customer_id);

create table public.payment_items (
  payment_id     uuid not null,
  bill_id        uuid not null,
  order_item_id  uuid not null references public.bill_items (order_item_id) on delete restrict,
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  quantity       int not null check (quantity >= 1),
  primary key (payment_id, order_item_id),
  constraint payment_items_payment_fkey
    foreign key (payment_id, bill_id) references public.payments (id, bill_id) on delete restrict
);
create index payment_items_item_idx on public.payment_items (order_item_id);
create index payment_items_customer_id_idx on public.payment_items (customer_id);

create table public.refunds (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  bill_id          uuid not null,
  method           text not null check (method in ('cash', 'card', 'cliq', 'online')),
  amount           numeric not null check (amount >= 0),
  tip              numeric not null default 0 check (tip >= 0),
  rounding         numeric not null default 0,
  reference        text check (length(btrim(reference)) between 1 and 60),
  cash_session_id  uuid,
  reason           text not null check (length(btrim(reason)) between 1 and 200),
  submission_id    uuid not null unique,
  created_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,

  constraint refunds_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint refunds_session_fkey
    foreign key (cash_session_id, branch_id, brand_id, customer_id)
    references public.cash_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint refunds_cash_has_session check ((method = 'cash') = (cash_session_id is not null)),
  constraint refunds_only_cash_rounded check (method = 'cash' or rounding = 0),
  constraint refunds_something check (amount + tip > 0),
  constraint refunds_id_bill_key unique (id, bill_id)
);
create index refunds_bill_idx on public.refunds (bill_id);
create index refunds_session_idx on public.refunds (cash_session_id) where cash_session_id is not null;
create index refunds_customer_id_idx on public.refunds (customer_id);

create table public.refund_items (
  refund_id      uuid not null,
  bill_id        uuid not null,
  order_item_id  uuid not null references public.bill_items (order_item_id) on delete restrict,
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  quantity       int not null check (quantity >= 1),
  amount         numeric not null check (amount >= 0),
  primary key (refund_id, order_item_id),
  constraint refund_items_refund_fkey
    foreign key (refund_id, bill_id) references public.refunds (id, bill_id) on delete restrict
);
create index refund_items_item_idx on public.refund_items (order_item_id);
create index refund_items_customer_id_idx on public.refund_items (customer_id);

comment on table public.cash_sessions is 'One cashier''s time with a cash drawer. Counted first, compared afterwards.';
comment on table public.cash_movements is 'Money put in or taken out of a drawer that is not a payment or a refund.';
comment on table public.payments is 'One amount from one person towards a bill. The tip is on top of the amount. Undone, never deleted.';
comment on table public.payment_items is 'The dishes and quantities a payment by dish covers.';
comment on table public.refunds is 'Money given back after a bill was paid. The bill itself stays as it was.';
comment on table public.refund_items is 'The dishes and quantities of a refund.';

-- -----------------------------------------------------------------------------
-- 3. What never changes
-- -----------------------------------------------------------------------------
create trigger cash_movements_protect before update or delete on public.cash_movements
  for each row execute function authz.protect_sent_order('created_by');
create trigger payment_items_protect before update or delete on public.payment_items
  for each row execute function authz.protect_sent_order('-');
create trigger refunds_protect before update or delete on public.refunds
  for each row execute function authz.protect_sent_order('created_by');
create trigger refund_items_protect before update or delete on public.refund_items
  for each row execute function authz.protect_sent_order('-');

-- A payment can only be undone, once. A session can only be closed, once.
create function authz.protect_until_done()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_done  boolean := (to_jsonb(old) ->> tg_argv[0]) is not null;
  -- Logins that were deleted may always disappear.
  v_free  text[] := array['created_by', 'cashier_id', 'undone_by', 'closed_by'];
begin
  if not v_done then
    v_free := v_free || tg_argv[1:];
  end if;
  if tg_op = 'DELETE' or to_jsonb(new) - v_free <> to_jsonb(old) - v_free then
    raise exception 'This record cannot be changed or deleted' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;
revoke all on function authz.protect_until_done() from public, anon, authenticated;
create trigger payments_protect before update or delete on public.payments
  for each row execute function authz.protect_until_done('undone_at', 'undone_at', 'undone_reason', 'status');
create trigger cash_sessions_protect before update or delete on public.cash_sessions
  for each row execute function authz.protect_until_done('closed_at', 'closed_at', 'counted', 'expected', 'note');

-- A fixed bill whose payments were all undone can be taken apart, for example
-- because a dish on it was wrong. It keeps its number and totals, so that no
-- number is missing, and its dishes can go on a new bill.
alter table public.bills drop constraint bills_fixed_together;
alter table public.bills add constraint bills_fixed_together check (
  num_nulls(bill_no, business_date, subtotal, discount, service_charge, tax, total, fixed_at)
    = case when status = 'open' or (status = 'cancelled' and bill_no is null) then 8 else 0 end);

create or replace function authz.protect_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- A deleted login may always disappear from the record.
  v_free  text[] := array['created_by', 'closed_by'];
begin
  if tg_op = 'DELETE' then
    raise exception 'A bill cannot be deleted' using errcode = 'insufficient_privilege';
  end if;
  if old.status = 'paying' then
    v_free := v_free || array['status', 'closed_at', 'close_reason'];
  elsif old.status = 'open' then
    v_free := v_free || array['status', 'closed_at', 'close_reason', 'bill_no', 'business_date', 'subtotal',
                              'discount', 'service_charge', 'tax', 'total', 'fixed_at'];
  end if;
  if to_jsonb(new) - v_free <> to_jsonb(old) - v_free
     or (old.status = 'paying' and new.status = 'open')
     or (old.status = 'paying' and new.status = 'cancelled'
         and exists (select 1 from public.payments where bill_id = old.id and status = 'succeeded')) then
    raise exception 'This bill can no longer be changed' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

create function authz.protect_bill_items()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' or not exists (select 1 from public.bills where id = old.bill_id and status = 'cancelled') then
    raise exception 'A sent order cannot be changed or deleted' using errcode = 'insufficient_privilege';
  end if;
  return old;
end;
$$;
revoke all on function authz.protect_bill_items() from public, anon, authenticated;
drop trigger bill_items_protect on public.bill_items;
create trigger bill_items_protect before update or delete on public.bill_items
  for each row execute function authz.protect_bill_items();

-- What an undone payment covered goes with it when its bill is taken apart.
alter table public.payment_items drop constraint payment_items_order_item_id_fkey;
alter table public.payment_items add constraint payment_items_order_item_id_fkey
  foreign key (order_item_id) references public.order_items (id) on delete restrict;

-- Rule 9: once refunded completely, a dish can be cancelled after all.
create or replace function authz.check_item_not_billed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.bill_items y where y.order_item_id = new.id
             and y.quantity > (select coalesce(sum(r.quantity), 0) from public.refund_items r where r.order_item_id = new.id)) then
    raise exception 'This item is on a bill that is being paid or closed'
      using errcode = 'check_violation', detail = new.id::text;
  end if;
  return new;
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. What is paid and what is left
-- -----------------------------------------------------------------------------
create function authz.bill_total(bl public.bills)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case when bl.status = 'open' then (select coalesce(sum(l.total), 0) from authz.bill_lines(bl) l) else bl.total end;
$$;

create function authz.bill_paid(p_bill_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(amount), 0) from public.payments where bill_id = p_bill_id and status = 'succeeded';
$$;

create function authz.paid_quantity(p_order_item_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(i.quantity), 0)::int
  from public.payment_items i join public.payments p on p.id = i.payment_id
  where i.order_item_id = p_order_item_id and p.status = 'succeeded';
$$;

create function authz.refunded_quantity(p_order_item_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(quantity), 0)::int from public.refund_items where order_item_id = p_order_item_id;
$$;

-- Cash to the nearest coin of the brand.
create function authz.round_cash(p_amount numeric, p_brand_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case when s.cash_rounding = 0 then p_amount else round(p_amount / s.cash_rounding) * s.cash_rounding end
  from authz.billing_settings_of(p_brand_id) s;
$$;

-- What chosen dishes cost: [ { order_item_id, quantity } ], after p_taken
-- pieces of each were already counted ({ order_item_id: quantity }).
-- Returns the sum and the new p_taken.
create function authz.price_of_pieces(bl public.bills, p_items jsonb, p_taken jsonb, out amount numeric, out taken jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_piece   record;
  v_line    record;
  v_before  int;
begin
  amount := 0;
  taken := p_taken;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 200 then
    raise exception 'Choose at least one dish for each person' using errcode = 'invalid_parameter_value';
  end if;
  for v_piece in select r.* from jsonb_array_elements(p_items) as e (x)
                 cross join lateral jsonb_to_record(e.x) as r (order_item_id uuid, quantity int) loop
    select l.quantity, l.total into v_line from authz.bill_lines(bl) l where l.order_item_id = v_piece.order_item_id;
    if not found then
      raise exception 'This dish is not on the bill' using errcode = 'no_data_found';
    end if;
    v_before := coalesce((taken ->> v_piece.order_item_id::text)::int, 0);
    if v_piece.quantity is null or v_piece.quantity < 1 or v_before + v_piece.quantity > v_line.quantity then
      raise exception 'That is more than what is left of this dish'
        using errcode = 'check_violation', detail = v_piece.order_item_id::text;
    end if;
    amount := amount + authz.part_of_amount(v_line.total, v_before, v_before + v_piece.quantity, v_line.quantity,
                                            public.currency_decimals(bl.currency));
    taken := taken || jsonb_build_object(v_piece.order_item_id::text, v_before + v_piece.quantity);
  end loop;
end;
$$;

create function authz.paid_pieces(bl public.bills)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(l.order_item_id, authz.paid_quantity(l.order_item_id)), '{}') from authz.bill_lines(bl) l;
$$;

-- As in step 1, but now of what is LEFT to pay.
create or replace function authz.split_bill(bl public.bills, p_split jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d          int := public.currency_decimals(bl.currency);
  v_total    numeric := authz.bill_total(bl) - authz.bill_paid(bl.id);
  v_shares   numeric[] := '{}';
  v_upto     numeric := 0;
  v_percent  numeric;
  v_people   int;
  v_share    jsonb;
  v_pieces   record;
  v_taken    jsonb;
begin
  if p_split ->> 'way' = 'equal' then
    v_people := (p_split ->> 'people')::int;
    if v_people is null or v_people not between 1 and 50 then
      raise exception 'Choose 1 to 50 people' using errcode = 'invalid_parameter_value';
    end if;
    -- Everyone pays the same, and the last one takes the tiny difference.
    v_shares := array_fill(trunc(v_total / v_people, d), array[v_people - 1]);
    v_shares := v_shares || (v_total - (v_people - 1) * trunc(v_total / v_people, d));

  elsif p_split ->> 'way' = 'percent' and jsonb_typeof(p_split -> 'percents') = 'array'
        and jsonb_array_length(p_split -> 'percents') between 1 and 50 then
    for v_percent in select x::numeric from jsonb_array_elements_text(p_split -> 'percents') with ordinality as e (x, n) order by n loop
      if v_percent is null or v_percent <= 0 or v_upto + v_percent > 100 then
        raise exception 'The percentages must be above 0 and at most 100 together' using errcode = 'invalid_parameter_value';
      end if;
      v_shares := v_shares || authz.part_of_amount(v_total, v_upto, v_upto + v_percent, 100, d);
      v_upto := v_upto + v_percent;
    end loop;

  elsif p_split ->> 'way' = 'items' and jsonb_typeof(p_split -> 'shares') = 'array'
        and jsonb_array_length(p_split -> 'shares') between 1 and 50 then
    v_taken := authz.paid_pieces(bl);
    for v_share in select x from jsonb_array_elements(p_split -> 'shares') with ordinality as e (x, n) order by n loop
      select * into v_pieces from authz.price_of_pieces(bl, v_share, v_taken);
      v_taken := v_pieces.taken;
      v_shares := v_shares || authz.payment_for_pieces(bl, v_pieces.amount, v_taken, v_total - v_upto);
      v_upto := v_upto + v_shares[cardinality(v_shares)];
    end loop;

  else
    raise exception 'Choose how to split the bill' using errcode = 'invalid_parameter_value';
  end if;

  return jsonb_build_object('total', v_total, 'shares', to_jsonb(v_shares),
                            'rest', v_total - (select sum(x) from unnest(v_shares) as x));
end;
$$;

-- Never more than what is left. Whoever takes the last dishes pays the rest,
-- so nothing small stays open after someone paid by amount or was undone.
create function authz.payment_for_pieces(bl public.bills, p_amount numeric, p_taken jsonb, p_left numeric)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case when not exists (select 1 from authz.bill_lines(bl) l
                               where l.quantity > coalesce((p_taken ->> l.order_item_id::text)::int, 0)) then p_left
              else least(p_amount, p_left) end;
$$;

-- The same bill as before, now with its money.
alter function authz.bill_as_json(public.bills) rename to bill_content_as_json;
create function authz.bill_as_json(bl public.bills)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select c.x || jsonb_build_object(
    'paid', m.paid, 'left', case when bl.status in ('open', 'paying') then (c.x ->> 'total')::numeric - m.paid else 0 end,
    'paid_items', authz.paid_pieces(bl),
    'refunded', (select coalesce(sum(r.amount), 0) from public.refunds r where r.bill_id = bl.id),
    'refunded_items', (select coalesce(jsonb_object_agg(z.order_item_id, z.q), '{}')
                       from (select i.order_item_id, sum(i.quantity) as q from public.refund_items i
                             where i.bill_id = bl.id group by i.order_item_id) z),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object(
                          'id', p.id, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'rounding', p.rounding,
                          'cash_given', p.cash_given, 'change', p.cash_given - p.amount - p.tip - p.rounding,
                          'reference', p.reference, 'status', p.status, 'created_at', p.created_at,
                          'mine', p.created_by = auth.uid()) order by p.created_at, p.id), '[]')
                 from public.payments p where p.bill_id = bl.id),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', r.id, 'method', r.method, 'amount', r.amount, 'tip', r.tip, 'rounding', r.rounding,
                         'reference', r.reference, 'reason', r.reason, 'created_at', r.created_at) order by r.created_at), '[]')
                from public.refunds r where r.bill_id = bl.id))
  from (select authz.bill_content_as_json(bl) as x) c, (select authz.bill_paid(bl.id) as paid) m;
$$;

-- A Pager order on a bill owes what the bill says, for example after a discount.
create or replace function authz.pager_due(p_order_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select authz.bill_total(x) - authz.bill_paid(x.id)
     from public.bills x join public.bill_orders y on y.bill_id = x.id
     where y.order_id = p_order_id and x.status in ('open', 'paying') and x.table_session_id is null),
    (select sum(s.subtotal + c.service_charge + c.tax)
     from public.orders o
     join public.order_batches ob on ob.order_id = o.id
     cross join lateral (select coalesce(sum(i.line_total), 0) as subtotal from public.order_items i
                         where i.batch_id = ob.id and i.status <> 'cancelled') s
     cross join lateral public.calculate_charges(s.subtotal, ob.service_percent, ob.tax_percent, public.currency_decimals(o.currency)) c
     where o.id = p_order_id),
    0);
$$;

-- -----------------------------------------------------------------------------
-- 5. Cash sessions
-- -----------------------------------------------------------------------------
create function authz.cash_expected(p_session_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select s.opening_float
    + (select coalesce(sum(p.amount + p.tip + p.rounding), 0) from public.payments p
       where p.cash_session_id = s.id and p.status = 'succeeded')
    - (select coalesce(sum(r.amount + r.tip + r.rounding), 0) from public.refunds r where r.cash_session_id = s.id)
    + (select coalesce(sum(case m.kind when 'in' then m.amount else -m.amount end), 0) from public.cash_movements m
       where m.cash_session_id = s.id)
  from public.cash_sessions s where s.id = p_session_id;
$$;

-- Without the expected amount (rule 11).
create function authz.cash_session_as_json(s public.cash_sessions)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id, 'currency', s.currency, 'opening_float', s.opening_float, 'opened_at', s.opened_at,
    'cashier_id', s.cashier_id, 'closed_at', s.closed_at, 'counted', s.counted, 'expected', s.expected,
    'difference', s.counted - s.expected, 'note', s.note,
    'movements', (select coalesce(jsonb_agg(jsonb_build_object('kind', m.kind, 'amount', m.amount, 'reason', m.reason,
                                            'created_at', m.created_at) order by m.created_at), '[]')
                  from public.cash_movements m where m.cash_session_id = s.id));
$$;

create function authz.check_amount(p_amount numeric, p_currency text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_amount is null or p_amount < 0 or p_amount >= 1000000
     or p_amount <> round(p_amount, public.currency_decimals(p_currency)) then
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Empty when the caller has no open session here.
create function public.my_cash_session(p_branch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'payments.take');
begin
  return (select authz.cash_session_as_json(s) from public.cash_sessions s
          where s.branch_id = b.id and s.cashier_id = auth.uid() and s.closed_at is null);
end;
$$;

create function public.open_cash_session(p_branch_id uuid, p_opening_float numeric)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'payments.take');
  s  public.cash_sessions%rowtype;
begin
  perform authz.check_amount(p_opening_float, b.currency);
  perform authz.lock_branch_orders(b.id);
  if exists (select 1 from public.cash_sessions where branch_id = b.id and cashier_id = auth.uid() and closed_at is null) then
    raise exception 'Your cash session is already open' using errcode = 'check_violation';
  end if;
  insert into public.cash_sessions (customer_id, brand_id, branch_id, cashier_id, currency, opening_float)
  values (b.customer_id, b.brand_id, b.id, auth.uid(), b.currency, p_opening_float) returning * into s;
  perform authz.log_branch_change(b, 'cash_session.opened', 'cash_sessions', s.id, null,
    jsonb_build_object('opening_float', p_opening_float, 'currency', b.currency));
  return authz.cash_session_as_json(s);
end;
$$;

-- Checks the caller, takes the branch's turn and returns the open session.
create function authz.open_cash_session_for_change(p_session_id uuid, p_others text, out s public.cash_sessions, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branch_id  uuid;
begin
  select x.branch_id into v_branch_id from public.cash_sessions x where x.id = p_session_id;
  begin
    b := authz.open_branch_for_orders(v_branch_id, 'payments.take');
  exception when no_data_found or insufficient_privilege then
    raise exception 'Cash session not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);
  select x.* into s from public.cash_sessions x where x.id = p_session_id;
  if s.cashier_id is distinct from auth.uid() and not authz.has_permission(p_others, b.customer_id, b.brand_id, b.id) then
    raise exception 'Cash session not found' using errcode = 'no_data_found';
  end if;
  if s.closed_at is not null then
    raise exception 'This cash session is already closed' using errcode = 'check_violation';
  end if;
end;
$$;

create function public.add_cash_movement(p_session_id uuid, p_kind text, p_amount numeric, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_reason  text := nullif(btrim(p_reason), '');
  v_id      uuid;
begin
  select * into x from authz.open_cash_session_for_change(p_session_id, 'cash_sessions.manage');
  perform authz.check_amount(p_amount, (x.s).currency);
  if p_kind is null or p_kind not in ('in', 'out') or p_amount = 0 then
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.cash_movements (customer_id, brand_id, branch_id, cash_session_id, kind, amount, reason)
  values ((x.b).customer_id, (x.b).brand_id, (x.b).id, p_session_id, p_kind, p_amount, v_reason) returning id into v_id;
  perform authz.log_branch_change(x.b, 'cash_session.money_' || p_kind, 'cash_movements', v_id, null,
    jsonb_build_object('amount', p_amount, 'currency', (x.s).currency, 'reason', v_reason));
  return authz.cash_session_as_json(x.s);
end;
$$;

-- Returns the closed session with what was expected and the difference.
create function public.close_cash_session(p_session_id uuid, p_counted numeric, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x       record;
  s       public.cash_sessions%rowtype;
  v_note  text := nullif(btrim(p_note), '');
begin
  select * into x from authz.open_cash_session_for_change(p_session_id, 'cash_sessions.manage');
  perform authz.check_amount(p_counted, (x.s).currency);
  if length(v_note) > 200 then
    raise exception 'A note can be at most 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  update public.cash_sessions
  set counted = p_counted, expected = authz.cash_expected(p_session_id), note = v_note, closed_at = now(), closed_by = auth.uid()
  where id = p_session_id returning * into s;
  perform authz.log_branch_change(x.b, 'cash_session.closed', 'cash_sessions', s.id, null, jsonb_strip_nulls(
    jsonb_build_object('counted', s.counted, 'expected', s.expected, 'difference', s.counted - s.expected,
                       'currency', s.currency, 'note', v_note)));
  return authz.cash_session_as_json(s);
end;
$$;

-- For managers: open sessions, and those closed in the last p_days days.
create function public.branch_cash_sessions(p_branch_id uuid, p_days int default 7)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'cash_sessions.view');
begin
  return (
    select coalesce(jsonb_agg(authz.cash_session_as_json(s) || jsonb_build_object(
             'expected', coalesce(s.expected, authz.cash_expected(s.id)),
             'cashier_email', p.email, 'cashier_name_en', p.name_en, 'cashier_name_ar', p.name_ar)
           order by s.closed_at desc nulls first, s.opened_at desc), '[]')
    from public.cash_sessions s left join public.user_profiles p on p.id = s.cashier_id
    where s.branch_id = b.id
      and (s.closed_at is null or s.closed_at > now() - make_interval(days => least(greatest(coalesce(p_days, 7), 1), 92))));
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Payments
-- -----------------------------------------------------------------------------
create function authz.log_bill_event(b public.branches, bl public.bills, p_event text, p_details jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  select authz.log_order_event(b, p_event, bl.table_session_id,
    case when bl.table_session_id is null then (select y.order_id from public.bill_orders y where y.bill_id = bl.id limit 1) end,
    null, jsonb_build_object('bill_id', bl.id) || coalesce(p_details, '{}'));
$$;

-- Rule 2: closes a bill on which nothing is left to pay. Rule 10.
create function authz.close_bill_if_paid(b public.branches, p_bill_id uuid)
returns public.bills
language plpgsql
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
  o   public.orders%rowtype;
begin
  select * into bl from public.bills where id = p_bill_id;
  if bl.status <> 'paying' or authz.bill_paid(bl.id) <> bl.total then
    return bl;
  end if;
  update public.bills set status = 'paid', closed_at = now(), closed_by = auth.uid() where id = bl.id returning * into bl;
  perform authz.log_bill_event(b, bl, 'bill_closed', jsonb_build_object('status', 'paid'));
  if bl.table_session_id is null then
    select x.* into o from public.orders x join public.bill_orders y on y.order_id = x.id
    where y.bill_id = bl.id and x.paid_at is null;
    if found then
      update public.orders set paid_at = now(), paid_by = auth.uid(), paid_total = bl.total where id = o.id;
      update public.order_items set status = 'sent', status_changed_at = now()
      where order_id = o.id and status = 'waiting_payment';
      perform authz.log_order_event(b, 'order_paid', null, o.id, null, jsonb_build_object('total', bl.total));
    end if;
  end if;
  return bl;
end;
$$;

-- p_payment: { "method": "cash" | "card" | "cliq",
--              "amount": 12.5          towards the bill
--              "items": [ { "order_item_id", "quantity" } ]   if paid by dish;
--                       "amount" is then what split_bill() answered
--              "tip": 1, "cash_given": 20, "reference": "slip 123" }
-- p_expected_total: the bill's total on the cashier's screen (rule 1).
create function authz.take_payment(b public.branches, p_bill_id uuid, p_payment jsonb, p_expected_total numeric, p_submission_id uuid)
returns public.bills
language plpgsql
security definer
set search_path = ''
as $$
declare
  bl          public.bills%rowtype;
  p           record;
  v_old       public.payments%rowtype;
  v_left      numeric;
  v_pieces    record;
  v_session   uuid;
  v_rounding  numeric := 0;
  v_id        uuid;
begin
  if p_submission_id is null or p_payment is null or jsonb_typeof(p_payment) <> 'object' then
    raise exception 'A payment and a submission id are needed' using errcode = 'invalid_parameter_value';
  end if;
  select * into bl from public.bills where id = p_bill_id;
  -- Rule 3: the same press again gets the same answer.
  select * into v_old from public.payments where submission_id = p_submission_id;
  if found then
    if v_old.bill_id <> bl.id or v_old.created_by is distinct from auth.uid() then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return bl;
  end if;

  select * into p from jsonb_to_record(p_payment)
    as x (method text, amount numeric, items jsonb, tip numeric, cash_given numeric, reference text);
  p.tip := coalesce(p.tip, 0);
  p.reference := nullif(btrim(p.reference), '');
  if p.method is null or p.method not in ('cash', 'card', 'cliq') then
    raise exception 'Choose how the guest pays' using errcode = 'invalid_parameter_value';
  end if;
  if length(p.reference) > 60 then
    raise exception 'The number of the slip can be at most 60 characters' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.check_amount(p.amount, bl.currency);
  perform authz.check_amount(p.tip, bl.currency);

  if bl.status not in ('open', 'paying') then
    raise exception 'This bill is already closed' using errcode = 'check_violation';
  end if;
  if p_expected_total is distinct from authz.bill_total(bl) then
    raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
  end if;
  bl := authz.fix_bill(b, bl.id);

  v_left := bl.total - authz.bill_paid(bl.id);
  if p.items is not null and jsonb_typeof(p.items) <> 'null' then
    select * into v_pieces from authz.price_of_pieces(bl, p.items, authz.paid_pieces(bl));
    if p.amount is distinct from authz.payment_for_pieces(bl, v_pieces.amount, v_pieces.taken, v_left) then
      raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
    end if;
  end if;
  if p.amount > v_left then
    raise exception 'Less than this is left to pay' using errcode = 'check_violation', detail = v_left::text;
  end if;
  if p.amount = 0 then
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;

  if p.method = 'cash' then
    select s.id into v_session from public.cash_sessions s
    where s.branch_id = b.id and s.cashier_id = auth.uid() and s.closed_at is null;
    if v_session is null then
      raise exception 'Open your cash session first' using errcode = 'check_violation', detail = 'no_cash_session';
    end if;
    v_rounding := authz.round_cash(p.amount + p.tip, b.brand_id) - (p.amount + p.tip);
    if p.cash_given is not null then
      perform authz.check_amount(p.cash_given, bl.currency);
      if p.cash_given < p.amount + p.tip + v_rounding then
        raise exception 'The guest gave less than the amount' using errcode = 'invalid_parameter_value';
      end if;
    end if;
  elsif p.cash_given is not null then
    raise exception 'Choose how the guest pays' using errcode = 'invalid_parameter_value';
  end if;

  insert into public.payments
    (customer_id, brand_id, branch_id, bill_id, method, amount, tip, rounding, cash_given, reference, cash_session_id, submission_id)
  values (b.customer_id, b.brand_id, b.id, bl.id, p.method, p.amount, p.tip, v_rounding, p.cash_given, p.reference, v_session, p_submission_id)
  returning id into v_id;
  if p.items is not null and jsonb_typeof(p.items) <> 'null' then
    insert into public.payment_items (payment_id, bill_id, order_item_id, customer_id, brand_id, branch_id, quantity)
    select v_id, bl.id, r.order_item_id, b.customer_id, b.brand_id, b.id, sum(r.quantity)
    from jsonb_array_elements(p.items) as e (x) cross join lateral jsonb_to_record(e.x) as r (order_item_id uuid, quantity int)
    group by r.order_item_id;
  end if;

  perform authz.log_bill_event(b, bl, 'payment_taken', null);
  perform authz.log_branch_change(b, 'payment.taken', 'payments', v_id, null, jsonb_build_object(
    'bill_no', bl.bill_no, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'currency', bl.currency));
  return authz.close_bill_if_paid(b, bl.id);
end;
$$;

create function public.take_payment(p_bill_id uuid, p_payment jsonb, p_expected_total numeric, p_submission_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x   record;
  bl  public.bills%rowtype;
begin
  select * into x from authz.open_bill(p_bill_id, 'payments.take');
  -- Two steps, so that the answer already contains the new payment.
  bl := authz.take_payment(x.b, p_bill_id, p_payment, p_expected_total, p_submission_id);
  return authz.bill_as_json(bl);
end;
$$;

-- A bill of 0.000, for example after a full discount, needs no payment.
create function public.close_free_bill(p_bill_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x   record;
  bl  public.bills%rowtype;
begin
  select * into x from authz.open_bill(p_bill_id, 'payments.take');
  if (x.bl).status not in ('open', 'paying') then
    return authz.bill_as_json(x.bl);
  end if;
  if authz.bill_total(x.bl) <> 0 then
    raise exception 'This bill still has something to pay' using errcode = 'check_violation';
  end if;
  bl := authz.fix_bill(x.b, p_bill_id);
  bl := authz.close_bill_if_paid(x.b, p_bill_id);
  return authz.bill_as_json(bl);
end;
$$;

-- Rule 7.
create function public.undo_payment(p_payment_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  p         public.payments%rowtype;
  v_reason  text := nullif(btrim(p_reason), '');
begin
  select * into p from public.payments where id = p_payment_id;
  begin
    select * into x from authz.open_bill(p.bill_id, 'payments.take');
  exception when no_data_found then
    raise exception 'Payment not found' using errcode = 'no_data_found';
  end;
  select * into p from public.payments where id = p_payment_id;   -- again, now that it is our turn
  if p.status = 'undone' then
    return authz.bill_as_json(x.bl);
  end if;
  if p.created_by is distinct from auth.uid()
     and not authz.has_permission('payments.refund', p.customer_id, p.brand_id, p.branch_id) then
    raise exception 'Only a manager can undo the payment of someone else' using errcode = 'insufficient_privilege';
  end if;
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if (x.bl).status <> 'paying' then
    raise exception 'This bill is closed. Make a refund instead' using errcode = 'check_violation';
  end if;
  if p.method = 'online' then
    raise exception 'An online payment can only be refunded' using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.cash_sessions where id = p.cash_session_id and closed_at is not null) then
    raise exception 'The cash session of this payment is closed' using errcode = 'check_violation';
  end if;
  update public.payments set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason where id = p.id;
  perform authz.log_bill_event(x.b, x.bl, 'payment_undone', null);
  perform authz.log_branch_change(x.b, 'payment.undone', 'payments', p.id, null, jsonb_build_object(
    'bill_no', (x.bl).bill_no, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'currency', (x.bl).currency, 'reason', v_reason));
  return authz.bill_as_json(x.bl);
end;
$$;

-- As in step 1, and now also a fixed bill without any payment left.
create or replace function public.cancel_bill(p_bill_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_bill(p_bill_id, 'bills.manage');
  if (x.bl).status = 'cancelled' then
    return;   -- pressed twice
  end if;
  if (x.bl).status = 'paying' then
    if not authz.has_permission('payments.take', (x.b).customer_id, (x.b).brand_id, (x.b).id) then
      raise exception 'You are not allowed to do this at this branch' using errcode = 'insufficient_privilege';
    end if;
    if authz.bill_paid(p_bill_id) > 0 then
      raise exception 'Undo the payments of this bill first' using errcode = 'check_violation';
    end if;
  else
    perform authz.check_bill_is_open(x.bl);
  end if;
  update public.bills set status = 'cancelled', closed_at = now(), closed_by = auth.uid() where id = p_bill_id;
  delete from public.bill_items where bill_id = p_bill_id;
  perform authz.log_bill_event(x.b, x.bl, 'bill_cancelled', null);
  if (x.bl).bill_no is not null then
    perform authz.log_branch_change(x.b, 'bill.cancelled', 'bills', p_bill_id, null,
      jsonb_build_object('bill_no', (x.bl).bill_no, 'total', (x.bl).total, 'currency', (x.bl).currency));
  end if;
end;
$$;

-- A Pager order is paid before it is made: it can be cancelled, not written off.
create function authz.check_uncollected_has_table()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Cancel an unpaid counter order instead' using errcode = 'check_violation';
end;
$$;
revoke all on function authz.check_uncollected_has_table() from public, anon, authenticated;
create trigger bills_uncollected_has_table before update of status on public.bills
  for each row when (new.status = 'uncollected' and new.table_session_id is null)
  execute function authz.check_uncollected_has_table();

-- -----------------------------------------------------------------------------
-- 7. The Pager
-- -----------------------------------------------------------------------------
-- The bill of an unpaid counter order: the one it has, or a new one.
create function authz.pager_bill(p_order_id uuid, p_permission text, out bl public.bills, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
declare
  o  public.orders%rowtype;
begin
  select * into o from public.orders where id = p_order_id and source = 'pager';
  begin
    b := authz.open_branch_for_orders(o.branch_id, p_permission);
  exception when no_data_found then
    raise exception 'Order not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);
  select x.* into bl from public.bills x join public.bill_orders y on y.bill_id = x.id
  where y.order_id = o.id and x.status <> 'cancelled';
  if found then
    return;
  end if;
  select * into o from public.orders where id = p_order_id;
  if o.paid_at is not null then
    raise exception 'This order is already paid' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.order_items where order_id = o.id and status = 'waiting_payment') then
    raise exception 'This order was cancelled' using errcode = 'check_violation';
  end if;
  insert into public.bills (customer_id, brand_id, branch_id, whole_table, currency)
  values (b.customer_id, b.brand_id, b.id, false, o.currency) returning * into bl;
  insert into public.bill_orders (bill_id, order_id, customer_id, brand_id, branch_id)
  values (bl.id, o.id, b.customer_id, b.brand_id, b.id);
end;
$$;

-- An order with a bill is paid through that bill, not with the old Paid button.
create function authz.check_paid_through_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.bills x join public.bill_orders y on y.bill_id = x.id
             where y.order_id = new.id and x.status in ('open', 'paying')) then
    raise exception 'This order has a bill. Take the payment on the bill' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function authz.check_paid_through_bill() from public, anon, authenticated;
create trigger orders_paid_through_bill before update of paid_at on public.orders
  for each row when (old.paid_at is null and new.paid_at is not null) execute function authz.check_paid_through_bill();

-- To give a discount or split it first.
create function public.make_pager_bill(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.pager_bill(p_order_id, 'bills.manage');
  return authz.bill_as_json(x.bl);
end;
$$;

-- One tap at the counter: bill and payment together.
create function public.pay_pager_order(p_order_id uuid, p_payment jsonb, p_expected_total numeric, p_submission_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x   record;
  bl  public.bills%rowtype;
begin
  select * into x from authz.pager_bill(p_order_id, 'payments.take');
  -- Two steps, so that the answer already contains the new payment.
  bl := authz.take_payment(x.b, (x.bl).id, p_payment, p_expected_total, p_submission_id);
  return authz.bill_as_json(bl);
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Refunds
-- -----------------------------------------------------------------------------
-- p_items: [ { "order_item_id", "quantity" } ], or empty to give back only a tip.
-- p_cash_session_id: the drawer the cash comes from; empty = the caller's own.
create function public.refund_bill(
  p_bill_id          uuid,
  p_items            jsonb,
  p_method           text,
  p_reason           text,
  p_submission_id    uuid,
  p_expected_amount  numeric,
  p_tip              numeric default 0,
  p_reference        text default null,
  p_cash_session_id  uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x            record;
  v_old        public.refunds%rowtype;
  v_reason     text := nullif(btrim(p_reason), '');
  v_reference  text := nullif(btrim(p_reference), '');
  v_tip        numeric := coalesce(p_tip, 0);
  v_has_items  boolean := p_items is not null and jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > 0;
  v_before     jsonb;
  v_pieces     record;
  v_amount     numeric := 0;
  v_session    uuid;
  v_rounding   numeric := 0;
  v_id         uuid;
  m            record;
  i            record;
begin
  select * into x from authz.open_bill(p_bill_id, 'payments.refund');
  if p_submission_id is null then
    raise exception 'A submission id is needed' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_old from public.refunds where submission_id = p_submission_id;
  if found then
    if v_old.bill_id <> p_bill_id or v_old.created_by is distinct from auth.uid() then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return authz.bill_as_json(x.bl);
  end if;
  if (x.bl).status <> 'paid' then
    raise exception 'Only a paid bill can be refunded' using errcode = 'check_violation';
  end if;
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if p_method is null or p_method not in ('cash', 'card', 'cliq') then
    raise exception 'Choose how the money goes back' using errcode = 'invalid_parameter_value';
  end if;
  if length(v_reference) > 60 then
    raise exception 'The number of the slip can be at most 60 characters' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.check_amount(v_tip, (x.bl).currency);

  if v_has_items then
    select coalesce(jsonb_object_agg(l.order_item_id, authz.refunded_quantity(l.order_item_id)), '{}')
    into v_before from public.bill_items l where l.bill_id = p_bill_id;
    select * into v_pieces from authz.price_of_pieces(x.bl, p_items, v_before);
    v_amount := v_pieces.amount;
  end if;
  if v_amount + v_tip = 0 then
    raise exception 'There is nothing to give back' using errcode = 'invalid_parameter_value';
  end if;
  if p_expected_amount is distinct from v_amount then
    raise exception 'The amount has changed. Check the new amount' using errcode = 'check_violation';
  end if;

  -- Rule 8, per way of paying.
  select
    coalesce(sum(t.amount + t.tip) filter (where t.method = p_method), 0) as this_way,
    coalesce(sum(t.amount + t.tip) filter (where t.method <> 'online'), 0) as not_online,
    coalesce(sum(t.tip), 0) as tips
  into m
  from (select p.method, p.amount, p.tip from public.payments p where p.bill_id = p_bill_id and p.status = 'succeeded'
        union all
        select r.method, -r.amount, -r.tip from public.refunds r where r.bill_id = p_bill_id) t;
  if v_tip > m.tips then
    raise exception 'That is more than the tip' using errcode = 'check_violation', detail = m.tips::text;
  end if;
  if v_amount + v_tip > least(m.not_online, case when p_method = 'cash' then m.not_online else m.this_way end) then
    raise exception 'That is more than was paid this way' using errcode = 'check_violation';
  end if;

  if p_method = 'cash' then
    select s.id into v_session from public.cash_sessions s
    where s.branch_id = (x.b).id and s.closed_at is null
      and case when p_cash_session_id is null then s.cashier_id = auth.uid() else s.id = p_cash_session_id end;
    if v_session is null then
      raise exception 'Open your cash session first' using errcode = 'check_violation', detail = 'no_cash_session';
    end if;
    v_rounding := authz.round_cash(v_amount + v_tip, (x.b).brand_id) - (v_amount + v_tip);
  end if;

  insert into public.refunds
    (customer_id, brand_id, branch_id, bill_id, method, amount, tip, rounding, reference, cash_session_id, reason, submission_id)
  values ((x.b).customer_id, (x.b).brand_id, (x.b).id, p_bill_id, p_method, v_amount, v_tip, v_rounding, v_reference, v_session,
          v_reason, p_submission_id)
  returning id into v_id;
  if v_has_items then
    insert into public.refund_items (refund_id, bill_id, order_item_id, customer_id, brand_id, branch_id, quantity, amount)
    select v_id, p_bill_id, l.order_item_id, l.customer_id, l.brand_id, l.branch_id, r.q,
           authz.part_of_amount(l.total, (v_before ->> l.order_item_id::text)::int, (v_before ->> l.order_item_id::text)::int + r.q,
                                l.quantity, public.currency_decimals((x.bl).currency))
    from (select y.order_item_id, sum(y.quantity)::int as q from jsonb_array_elements(p_items) as e (x)
          cross join lateral jsonb_to_record(e.x) as y (order_item_id uuid, quantity int) group by y.order_item_id) r
    join public.bill_items l on l.order_item_id = r.order_item_id;

    -- Rule 9.
    for i in
      select oi.id from public.refund_items r join public.order_items oi on oi.id = r.order_item_id
      where r.refund_id = v_id and oi.status in ('sent', 'preparing', 'ready')
        and authz.refunded_quantity(oi.id) = oi.quantity
    loop
      perform authz.cancel_one_item(x.b, i.id, v_reason, null);
    end loop;
  end if;

  perform authz.log_bill_event(x.b, x.bl, 'refund_made', null);
  perform authz.log_branch_change(x.b, 'refund.made', 'refunds', v_id, null, jsonb_build_object(
    'bill_no', (x.bl).bill_no, 'method', p_method, 'amount', v_amount, 'tip', v_tip, 'currency', (x.bl).currency, 'reason', v_reason));
  return authz.bill_as_json(x.bl);
end;
$$;

-- -----------------------------------------------------------------------------
-- 9. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.bill_total(public.bills),
  authz.bill_paid(uuid),
  authz.paid_quantity(uuid),
  authz.refunded_quantity(uuid),
  authz.round_cash(numeric, uuid),
  authz.price_of_pieces(public.bills, jsonb, jsonb),
  authz.paid_pieces(public.bills),
  authz.payment_for_pieces(public.bills, numeric, jsonb, numeric),
  authz.bill_as_json(public.bills),
  authz.cash_expected(uuid),
  authz.cash_session_as_json(public.cash_sessions),
  authz.check_amount(numeric, text),
  authz.open_cash_session_for_change(uuid, text),
  authz.log_bill_event(public.branches, public.bills, text, jsonb),
  authz.close_bill_if_paid(public.branches, uuid),
  authz.take_payment(public.branches, uuid, jsonb, numeric, uuid),
  authz.pager_bill(uuid, text)
  from public, anon, authenticated;

revoke all on function
  public.my_cash_session(uuid),
  public.open_cash_session(uuid, numeric),
  public.add_cash_movement(uuid, text, numeric, text),
  public.close_cash_session(uuid, numeric, text),
  public.branch_cash_sessions(uuid, int),
  public.take_payment(uuid, jsonb, numeric, uuid),
  public.close_free_bill(uuid),
  public.undo_payment(uuid, text),
  public.make_pager_bill(uuid),
  public.pay_pager_order(uuid, jsonb, numeric, uuid),
  public.refund_bill(uuid, jsonb, text, text, uuid, numeric, numeric, text, uuid)
  from public, anon;
grant execute on function
  public.my_cash_session(uuid),
  public.open_cash_session(uuid, numeric),
  public.add_cash_movement(uuid, text, numeric, text),
  public.close_cash_session(uuid, numeric, text),
  public.branch_cash_sessions(uuid, int),
  public.take_payment(uuid, jsonb, numeric, uuid),
  public.close_free_bill(uuid),
  public.undo_payment(uuid, text),
  public.make_pager_bill(uuid),
  public.pay_pager_order(uuid, jsonb, numeric, uuid),
  public.refund_bill(uuid, jsonb, text, text, uuid, numeric, numeric, text, uuid)
  to authenticated;

alter table public.cash_sessions  enable row level security;
alter table public.cash_movements enable row level security;
alter table public.payments       enable row level security;
alter table public.payment_items  enable row level security;
alter table public.refunds        enable row level security;
alter table public.refund_items   enable row level security;

revoke all on table public.cash_sessions, public.cash_movements, public.payments, public.payment_items,
                    public.refunds, public.refund_items
  from anon, authenticated;
grant select on table public.cash_sessions, public.cash_movements, public.payments, public.payment_items,
                      public.refunds, public.refund_items
  to authenticated;

create policy cash_sessions_select on public.cash_sessions
  for select to authenticated using (cashier_id = (select auth.uid())
    or authz.has_permission('cash_sessions.view', customer_id, brand_id, branch_id));
create policy cash_movements_select on public.cash_movements
  for select to authenticated using (exists (select 1 from public.cash_sessions s where s.id = cash_session_id));
create policy payments_select on public.payments
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy payment_items_select on public.payment_items
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy refunds_select on public.refunds
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy refund_items_select on public.refund_items
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
