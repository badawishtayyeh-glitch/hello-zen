-- =============================================================================
-- Migration: bills, splitting and discounts (Phase 5, step 1)
-- =============================================================================
-- A bill says what one table, or some of its guests, owe.
--
--   bills             one bill, with its number and totals
--   bill_orders       an order that was put on a bill
--   bill_items        one dish line of a bill, once its amounts are fixed
--   bill_discounts    one discount, with its reason and who gave it
--   bill_counters     the last bill number of a branch
--   billing_settings  a brand's discount limits and cash rounding
--
-- Spec: docs/phase-5/bills-and-payments-spec.md
--
-- NOT in this step: payments, tips, cash sessions, refunds and Pager bills
-- (step 2), screens (3), guests (4), tax invoices (5), online payment (6).
--
-- The life of a bill:
--   open         follows its orders: new dishes join, cancelled ones leave
--   paying       fixed by the first payment (step 2). It has its number now.
--   paid         closed (step 2)
--   uncollected  closed without the money, by a manager, with a reason
--   cancelled    taken apart while still open; its orders are free again
--
-- Rules enforced by the database itself:
--   1. All amounts are worked out here, from the prices and rates copied when
--      the guests ordered. Without a discount a bill is exactly the sum of
--      the totals the guests saw.
--   2. Once a bill is fixed, its amounts never change, and dishes on it can no
--      longer be cancelled. What is ordered later goes on a new bill.
--   3. A dish is on one bill at most.
--   4. A closed bill is never changed or deleted.
--   5. Bill numbers have no gaps: a bill gets its number when it is fixed.
--   6. Discounts lower the price before service charge and tax. Nobody can
--      take a dish below their own limit, not even with two discounts.
--   7. Every part of a bill adds up to its total, to the last fils.
--
-- Error codes the app can show:
--   42501 not allowed   P0002 not found   22023 invalid input   23514 broken rule
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('bills.view',              'See bills within your scope'),
  ('bills.manage',            'Make, change and split bills'),
  ('bills.discount',          'Give discounts up to the cashier limit'),
  ('bills.discount_more',     'Give discounts up to the Branch Manager limit'),
  ('bills.discount_any',      'Give any discount'),
  ('bills.write_off',         'Close a bill that was not collected'),
  ('billing_settings.manage', 'Change discount limits and cash rounding');

insert into public.role_permissions (role_id, permission_id)
select r, 'bills.view'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'customer_group_manager',
                  'customer_authorized_person', 'brand_manager', 'brand_supervisor',
                  'branch_manager', 'cashier', 'waiter']) as r;
insert into public.role_permissions (role_id, permission_id)
select r, 'bills.manage'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'brand_manager',
                  'branch_manager', 'cashier', 'waiter']) as r;
insert into public.role_permissions (role_id, permission_id)
select r, p
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'brand_manager']) as r
cross join unnest(array['bills.discount', 'bills.discount_more', 'bills.discount_any', 'bills.write_off']) as p;
insert into public.role_permissions (role_id, permission_id) values
  ('branch_manager',       'bills.discount'),
  ('branch_manager',       'bills.discount_more'),
  ('branch_manager',       'bills.write_off'),
  ('cashier',              'bills.discount'),
  ('platform_super_admin', 'billing_settings.manage'),
  ('customer_owner',       'billing_settings.manage'),
  ('customer_admin',       'billing_settings.manage');

-- -----------------------------------------------------------------------------
-- 2. Tables
-- -----------------------------------------------------------------------------
-- No row = the defaults below.
create table public.billing_settings (
  brand_id                  uuid primary key,
  customer_id               uuid not null references public.customers (id) on delete restrict,
  cashier_discount_percent  numeric not null default 10 check (public.is_valid_percent(cashier_discount_percent)),
  manager_discount_percent  numeric not null default 25 check (public.is_valid_percent(manager_discount_percent)),
  -- Cash is rounded to the nearest multiple of this. 0 = no rounding.
  cash_rounding             numeric not null default 0.010 check (cash_rounding in (0, 0.005, 0.010, 0.050, 0.100, 0.250)),
  updated_at                timestamptz not null default now(),
  updated_by                uuid references auth.users (id) on delete set null,

  constraint billing_settings_brand_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint billing_settings_manager_not_less check (manager_discount_percent >= cashier_discount_percent)
);
create index billing_settings_customer_id_idx on public.billing_settings (customer_id);

create table public.bills (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  table_session_id  uuid,                    -- empty for a Pager order (step 2)
  whole_table       boolean not null,        -- true = also what the table orders later
  currency          char(3) not null check (currency ~ '^[A-Z]{3}$'),
  status            text not null default 'open'
                      check (status in ('open', 'paying', 'paid', 'uncollected', 'cancelled')),
  -- Empty until the bill is fixed (rules 2 and 5).
  bill_no           int check (bill_no >= 1),
  business_date     date,
  subtotal          numeric check (subtotal >= 0),   -- after discounts
  discount          numeric check (discount >= 0),
  service_charge    numeric check (service_charge >= 0),
  tax               numeric check (tax >= 0),
  total             numeric check (total = subtotal + service_charge + tax),
  fixed_at          timestamptz,
  closed_at         timestamptz,
  closed_by         uuid references auth.users (id) on delete set null,
  close_reason      text check (length(btrim(close_reason)) between 1 and 200),
  created_at        timestamptz not null default now(),
  created_by        uuid default auth.uid() references auth.users (id) on delete set null,

  constraint bills_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint bills_session_fkey
    foreign key (table_session_id, branch_id, brand_id, customer_id)
    references public.table_sessions (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint bills_number_once unique (branch_id, bill_no),
  constraint bills_whole_table_has_table check (not whole_table or table_session_id is not null),
  constraint bills_fixed_together check (
    num_nulls(bill_no, business_date, subtotal, discount, service_charge, tax, total, fixed_at)
      = case when status in ('open', 'cancelled') then 8 else 0 end),
  constraint bills_closed_when_done check ((closed_at is null) = (status in ('open', 'paying'))),
  constraint bills_uncollected_has_reason check (status <> 'uncollected' or close_reason is not null),
  constraint bills_id_place_key unique (id, branch_id, brand_id, customer_id)
);
create index bills_session_idx on public.bills (table_session_id);
create index bills_unfinished_idx on public.bills (branch_id) where status in ('open', 'paying');
create index bills_customer_id_idx on public.bills (customer_id);
create unique index bills_one_open_whole_table on public.bills (table_session_id) where whole_table and status = 'open';

create table public.bill_orders (
  bill_id      uuid not null,
  order_id     uuid not null,
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  primary key (bill_id, order_id),
  constraint bill_orders_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint bill_orders_order_fkey
    foreign key (order_id, branch_id, brand_id, customer_id)
    references public.orders (id, branch_id, brand_id, customer_id) on delete restrict
);
create index bill_orders_order_idx on public.bill_orders (order_id);
create index bill_orders_customer_id_idx on public.bill_orders (customer_id);

create table public.bill_items (
  order_item_id    uuid primary key,          -- rule 3
  bill_id          uuid not null,
  order_id         uuid not null,
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  line_no          int not null check (line_no >= 1),
  quantity         int not null check (quantity >= 1),
  gross            numeric not null check (gross >= 0),          -- as ordered
  item_discount    numeric not null check (item_discount >= 0),  -- on this dish
  bill_discount    numeric not null check (bill_discount >= 0),  -- its share of the bill's discount
  net              numeric not null check (net >= 0 and net = gross - item_discount - bill_discount),
  service_percent  numeric not null,
  tax_percent      numeric not null,
  service_charge   numeric not null check (service_charge >= 0),
  tax              numeric not null check (tax >= 0),
  total            numeric not null check (total = net + service_charge + tax),

  constraint bill_items_bill_fkey
    foreign key (bill_id, order_id) references public.bill_orders (bill_id, order_id) on delete restrict,
  constraint bill_items_item_fkey
    foreign key (order_item_id, order_id, branch_id, brand_id, customer_id)
    references public.order_items (id, order_id, branch_id, brand_id, customer_id) on delete restrict,
  constraint bill_items_line_once unique (bill_id, line_no)
);
create index bill_items_customer_id_idx on public.bill_items (customer_id);

create table public.bill_discounts (
  id             uuid primary key default gen_random_uuid(),
  customer_id    uuid not null references public.customers (id) on delete restrict,
  brand_id       uuid not null,
  branch_id      uuid not null,
  bill_id        uuid not null,
  order_item_id  uuid references public.order_items (id) on delete restrict,   -- empty = the whole bill
  kind           text not null check (kind in ('percent', 'amount')),
  value          numeric not null check (value > 0 and (kind = 'amount' or value <= 100)),
  -- The limit of whoever gave it. If dishes leave the bill later, an amount
  -- shrinks with them and stays inside this limit. Empty = no limit.
  limit_percent  numeric,
  reason         text not null check (length(btrim(reason)) between 1 and 200),
  created_at     timestamptz not null default now(),
  created_by     uuid default auth.uid() references auth.users (id) on delete set null,
  removed_at     timestamptz,
  removed_by     uuid references auth.users (id) on delete set null,

  constraint bill_discounts_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict
);
create unique index bill_discounts_one_each
  on public.bill_discounts (bill_id, order_item_id) nulls not distinct where removed_at is null;
create index bill_discounts_customer_id_idx on public.bill_discounts (customer_id);

-- Internal: the app never sees this one.
create table public.bill_counters (
  branch_id  uuid primary key references public.branches (id) on delete restrict,
  last_no    int not null
);

comment on table public.billing_settings is 'Discount limits and cash rounding of a brand. No row = the defaults.';
comment on table public.bills is 'What a table, or some of its guests, owe. Fixed at the first payment, never changed once closed.';
comment on table public.bill_orders is 'An order that was put on a bill. A whole-table bill lists its orders once it is fixed.';
comment on table public.bill_items is 'One dish line of a fixed bill, with its share of discount, service charge and tax.';
comment on table public.bill_discounts is 'One discount on a dish or a whole bill. Taken back, never deleted.';
comment on table public.bill_counters is 'The last bill number given out per branch.';

-- -----------------------------------------------------------------------------
-- 3. Rules 2 to 4: what never changes
-- -----------------------------------------------------------------------------
create function authz.protect_bill()
returns trigger
language plpgsql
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
  if to_jsonb(new) - v_free <> to_jsonb(old) - v_free or (old.status = 'paying' and new.status in ('open', 'cancelled')) then
    raise exception 'This bill can no longer be changed' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;
revoke all on function authz.protect_bill() from public, anon, authenticated;
create trigger bills_protect before update or delete on public.bills
  for each row execute function authz.protect_bill();
create trigger bill_items_protect before update or delete on public.bill_items
  for each row execute function authz.protect_sent_order('-');
create trigger bill_discounts_protect before update or delete on public.bill_discounts
  for each row execute function authz.protect_sent_order('created_by', 'removed_at', 'removed_by');

-- The orders of a bill can change only while it is open.
create function authz.protect_bill_orders()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' or not exists (select 1 from public.bills where id = old.bill_id and status = 'open') then
    raise exception 'This bill can no longer be changed' using errcode = 'insufficient_privilege';
  end if;
  return old;
end;
$$;
revoke all on function authz.protect_bill_orders() from public, anon, authenticated;
create trigger bill_orders_protect before update or delete on public.bill_orders
  for each row execute function authz.protect_bill_orders();

-- Rule 2, whoever cancels: staff, a guest or the system.
create function authz.check_item_not_billed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.bill_items where order_item_id = new.id) then
    raise exception 'This item is on a bill that is being paid or closed'
      using errcode = 'check_violation', detail = new.id::text;
  end if;
  return new;
end;
$$;
revoke all on function authz.check_item_not_billed() from public, anon, authenticated;
create trigger order_items_check_not_billed before update of status on public.order_items
  for each row when (new.status = 'cancelled' and old.status <> 'cancelled')
  execute function authz.check_item_not_billed();

-- -----------------------------------------------------------------------------
-- 4. Working out a bill
-- -----------------------------------------------------------------------------
create function authz.billing_settings_of(p_brand_id uuid)
returns table (cashier_discount_percent numeric, manager_discount_percent numeric, cash_rounding numeric)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(s.cashier_discount_percent, 10), coalesce(s.manager_discount_percent, 25), coalesce(s.cash_rounding, 0.010)
  from (select 1) as one left join public.billing_settings s on s.brand_id = p_brand_id;
$$;

create function authz.round_up(p_amount numeric, p_decimals int)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select ceil(p_amount * power(10::numeric, p_decimals)) / power(10::numeric, p_decimals);
$$;

-- Rule 7. Part number p_from+1 to p_to of an amount cut into p_of pieces.
-- Rounding the running total, not each piece, makes the pieces add up exactly.
create function authz.part_of_amount(p_amount numeric, p_from numeric, p_to numeric, p_of numeric, p_decimals int)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case when p_of = 0 then 0
              else round(p_amount * p_to / p_of, p_decimals) - round(p_amount * p_from / p_of, p_decimals) end;
$$;

-- The orders of a bill. A whole-table bill leaves out those that some guests
-- took onto their own open bill.
create function authz.bill_order_ids(bl public.bills)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select o.order_id from public.bill_orders o where o.bill_id = bl.id
  union
  select o.id from public.orders o
  where bl.whole_table and bl.status = 'open' and o.table_session_id = bl.table_session_id
    and not exists (select 1 from public.bill_orders x join public.bills y on y.id = x.bill_id
                    where x.order_id = o.id and y.status = 'open' and y.id <> bl.id);
$$;

-- The lines of a bill: as fixed, or worked out now while it is open.
create function authz.bill_lines(bl public.bills)
returns table (order_item_id uuid, order_id uuid, line_no int, quantity int, gross numeric,
               item_discount numeric, bill_discount numeric, net numeric, service_percent numeric,
               tax_percent numeric, service_charge numeric, tax numeric, total numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d  int := public.currency_decimals(bl.currency);
begin
  if bl.status <> 'open' then
    return query
      select i.order_item_id, i.order_id, i.line_no, i.quantity, i.gross, i.item_discount, i.bill_discount, i.net,
             i.service_percent, i.tax_percent, i.service_charge, i.tax, i.total
      from public.bill_items i where i.bill_id = bl.id order by i.line_no;
    return;
  end if;
  return query
    with items as (
      select i.id, i.order_id, i.batch_id, i.quantity, i.line_total, ob.service_percent as sp, ob.tax_percent as tp,
             row_number() over (order by o.order_no, ob.batch_no, i.line_no)::int as n,
             case when x.kind = 'percent' then round(i.line_total * x.value / 100, d)
                  when x.kind = 'amount' then least(x.value, i.line_total, authz.round_up(i.line_total * coalesce(x.limit_percent, 100) / 100, d))
                  else 0 end as off
      from authz.bill_order_ids(bl) as b (id)
      join public.orders o on o.id = b.id
      join public.order_batches ob on ob.order_id = o.id
      join public.order_items i on i.batch_id = ob.id and i.status <> 'cancelled'
      left join public.bill_discounts x on x.bill_id = bl.id and x.order_item_id = i.id and x.removed_at is null
      where not exists (select 1 from public.bill_items y where y.order_item_id = i.id)
    ), running as (
      select t.*, t.line_total - t.off as left_over,
             sum(t.line_total - t.off) over (order by t.n) as upto,
             sum(t.line_total - t.off) over () as everything
      from items t
    ), spread as (   -- the whole bill's discount over its dishes
      select r.*, authz.part_of_amount(coalesce(w.off, 0), r.upto - r.left_over, r.upto, r.everything, d) as share
      from running r
      left join lateral (
        select case when x.kind = 'percent' then round(r.everything * x.value / 100, d)
                    else least(x.value, r.everything, authz.round_up(r.everything * coalesce(x.limit_percent, 100) / 100, d)) end as off
        from public.bill_discounts x where x.bill_id = bl.id and x.order_item_id is null and x.removed_at is null) w on true
    ), nets as (
      select s.*, s.left_over - s.share as net_amount,
             sum(s.left_over - s.share) over (partition by s.batch_id order by s.n) as batch_upto,
             sum(s.left_over - s.share) over (partition by s.batch_id) as batch_net
      from spread s
    ), charged as (   -- service charge and tax per Send, as the guests saw them
      select n.*, authz.part_of_amount(c.service_charge, n.batch_upto - n.net_amount, n.batch_upto, n.batch_net, d) as svc,
             authz.part_of_amount(c.tax, n.batch_upto - n.net_amount, n.batch_upto, n.batch_net, d) as vat
      from nets n cross join lateral public.calculate_charges(n.batch_net, n.sp, n.tp, d) c
    )
    select c.id, c.order_id, c.n, c.quantity, c.line_total, c.off, c.share, c.net_amount, c.sp, c.tp, c.svc, c.vat,
           c.net_amount + c.svc + c.vat
    from charged c order by c.n;
end;
$$;

-- Everything a screen needs to show one bill.
create function authz.bill_as_json(bl public.bills)
returns jsonb
language sql
stable
security definer
set search_path = ''
set jit = off
as $$
  select jsonb_build_object(
    'id', bl.id, 'status', bl.status, 'bill_no', bl.bill_no, 'whole_table', bl.whole_table, 'currency', bl.currency,
    'table_session_id', bl.table_session_id, 'created_at', bl.created_at, 'closed_at', bl.closed_at, 'close_reason', bl.close_reason,
    'table_name', (select t.name from public.table_sessions s join public.dining_tables t on t.id = s.table_id
                   where s.id = bl.table_session_id),
    'order_ids', (select coalesce(jsonb_agg(o.id order by o.order_no), '[]')
                  from authz.bill_order_ids(bl) as b (id) join public.orders o on o.id = b.id),
    'discounts', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'order_item_id', x.order_item_id, 'kind', x.kind,
                                            'value', x.value, 'reason', x.reason) order by x.created_at), '[]')
                  from public.bill_discounts x where x.bill_id = bl.id and x.removed_at is null)
  ) || (
    select jsonb_build_object(
      'gross', coalesce(sum(l.gross), 0), 'discount', coalesce(sum(l.item_discount + l.bill_discount), 0),
      'subtotal', coalesce(sum(l.net), 0), 'service_charge', coalesce(sum(l.service_charge), 0),
      'tax', coalesce(sum(l.tax), 0), 'total', coalesce(sum(l.total), 0),
      'lines', coalesce(jsonb_agg(jsonb_build_object(
        'order_item_id', l.order_item_id, 'order_id', l.order_id, 'order_no', o.order_no, 'guest_name', o.guest_name,
        'name_en', i.name_en, 'name_ar', i.name_ar, 'quantity', l.quantity, 'gross', l.gross,
        'item_discount', l.item_discount, 'bill_discount', l.bill_discount, 'net', l.net,
        'service_percent', l.service_percent, 'tax_percent', l.tax_percent,
        'service_charge', l.service_charge, 'tax', l.tax, 'total', l.total,
        'options', (select coalesce(jsonb_agg(jsonb_build_object('name_en', p.name_en, 'name_ar', p.name_ar) order by p.line_no), '[]')
                    from public.order_item_options p where p.order_item_id = i.id)) order by l.line_no), '[]'))
    from authz.bill_lines(bl) l
    join public.order_items i on i.id = l.order_item_id
    join public.orders o on o.id = l.order_id);
$$;

-- Rules 2 and 5: number the bill and keep its amounts. Call only after
-- lock_branch_orders().
create function authz.fix_bill(b public.branches, p_bill_id uuid)
returns public.bills
language plpgsql
security definer
set search_path = ''
as $$
declare
  bl    public.bills%rowtype;
  v_no  int;
begin
  select * into bl from public.bills where id = p_bill_id;
  if bl.status <> 'open' then
    return bl;
  end if;
  if not exists (select 1 from authz.bill_lines(bl)) then
    raise exception 'There is nothing on this bill' using errcode = 'check_violation';
  end if;

  insert into public.bill_counters as c (branch_id, last_no) values (b.id, 1)
  on conflict (branch_id) do update set last_no = c.last_no + 1 returning last_no into v_no;
  insert into public.bill_orders (bill_id, order_id, customer_id, brand_id, branch_id)
  select distinct bl.id, l.order_id, b.customer_id, b.brand_id, b.id from authz.bill_lines(bl) l
  on conflict do nothing;
  insert into public.bill_items
    (order_item_id, bill_id, order_id, customer_id, brand_id, branch_id, line_no, quantity, gross, item_discount,
     bill_discount, net, service_percent, tax_percent, service_charge, tax, total)
  select l.order_item_id, bl.id, l.order_id, b.customer_id, b.brand_id, b.id, l.line_no, l.quantity, l.gross, l.item_discount,
         l.bill_discount, l.net, l.service_percent, l.tax_percent, l.service_charge, l.tax, l.total
  from authz.bill_lines(bl) l;
  update public.bills x
  set status = 'paying', bill_no = v_no, business_date = authz.business_date(b.time_zone, now()), fixed_at = now(),
      subtotal = s.net, discount = s.off, service_charge = s.svc, tax = s.tax, total = s.net + s.svc + s.tax
  from (select sum(i.net) as net, sum(i.item_discount + i.bill_discount) as off, sum(i.service_charge) as svc, sum(i.tax) as tax
        from public.bill_items i where i.bill_id = bl.id) s
  where x.id = bl.id
  returning x.* into bl;
  return bl;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Staff: making and changing bills
-- -----------------------------------------------------------------------------
-- Checks the caller, takes the branch's turn and returns the bill.
create function authz.open_bill(p_bill_id uuid, p_permission text, out bl public.bills, out b public.branches)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branch_id  uuid;
begin
  select x.branch_id into v_branch_id from public.bills x where x.id = p_bill_id;
  begin
    b := authz.open_branch_for_orders(v_branch_id, 'bills.view');
  exception when no_data_found or insufficient_privilege then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end;
  if not authz.has_permission(p_permission, b.customer_id, b.brand_id, b.id) then
    raise exception 'You are not allowed to do this at this branch' using errcode = 'insufficient_privilege';
  end if;
  perform authz.lock_branch_orders(b.id);
  select x.* into bl from public.bills x where x.id = p_bill_id;
end;
$$;

create function authz.check_bill_is_open(bl public.bills)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if bl.status <> 'open' then
    raise exception 'This bill can no longer be changed' using errcode = 'check_violation';
  end if;
end;
$$;

-- Puts exactly these orders on an open bill.
create function authz.set_bill_orders(b public.branches, bl public.bills, p_order_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  o  record;
begin
  if coalesce(cardinality(p_order_ids), 0) not between 1 and 50 then
    raise exception 'Choose 1 to 50 orders' using errcode = 'invalid_parameter_value';
  end if;
  delete from public.bill_orders where bill_id = bl.id and order_id <> all (p_order_ids);
  for o in
    select x.id as asked, r.*
    from (select distinct unnest(p_order_ids) as id) x
    left join public.orders r on r.id = x.id and r.table_session_id = bl.table_session_id
  loop
    if o.id is null then
      raise exception 'Order not found at this table' using errcode = 'no_data_found';
    end if;
    if o.currency <> bl.currency then
      raise exception 'This order is in another currency' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.bill_orders y join public.bills z on z.id = y.bill_id
               where y.order_id = o.id and z.status = 'open' and z.id <> bl.id) then
      raise exception 'This order is already on another bill'
        using errcode = 'check_violation', detail = o.order_no::text;
    end if;
    insert into public.bill_orders (bill_id, order_id, customer_id, brand_id, branch_id)
    values (bl.id, o.id, b.customer_id, b.brand_id, b.id) on conflict do nothing;
  end loop;
end;
$$;

-- p_order_ids empty = the whole table, also what it orders later. Asking again
-- for the whole table returns the bill that is already open.
create function public.make_table_bill(p_session_id uuid, p_order_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  s   public.table_sessions%rowtype;
  b   public.branches;
  bl  public.bills%rowtype;
begin
  select * into s from public.table_sessions where id = p_session_id;
  begin
    b := authz.open_branch_for_orders(s.branch_id, 'bills.manage');
  exception when no_data_found then
    raise exception 'Table session not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);

  if p_order_ids is null then
    select * into bl from public.bills where table_session_id = s.id and whole_table and status = 'open';
    if found then
      return authz.bill_as_json(bl);
    end if;
    if exists (select 1 from public.orders where table_session_id = s.id and currency <> b.currency) then
      raise exception 'This order is in another currency' using errcode = 'check_violation';
    end if;
  end if;
  insert into public.bills (customer_id, brand_id, branch_id, table_session_id, whole_table, currency)
  values (b.customer_id, b.brand_id, b.id, s.id, p_order_ids is null, b.currency)
  returning * into bl;
  if p_order_ids is not null then
    perform authz.set_bill_orders(b, bl, p_order_ids);
  end if;
  if not exists (select 1 from authz.bill_lines(bl)) then
    raise exception 'There is nothing left to put on a bill' using errcode = 'check_violation';
  end if;
  perform authz.log_order_event(b, 'bill_opened', s.id, null, null, jsonb_build_object('bill_id', bl.id));
  return authz.bill_as_json(bl);
end;
$$;

-- Moves orders on or off a bill that was made for chosen orders.
create function public.change_bill_orders(p_bill_id uuid, p_order_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_bill(p_bill_id, 'bills.manage');
  perform authz.check_bill_is_open(x.bl);
  if (x.bl).whole_table or (x.bl).table_session_id is null then
    raise exception 'The orders of this bill cannot be chosen' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.set_bill_orders(x.b, x.bl, p_order_ids);
  if not exists (select 1 from authz.bill_lines(x.bl)) then
    raise exception 'There is nothing left to put on a bill' using errcode = 'check_violation';
  end if;
  perform authz.log_order_event(x.b, 'bill_changed', (x.bl).table_session_id, null, null, jsonb_build_object('bill_id', p_bill_id));
  return authz.bill_as_json(x.bl);
end;
$$;

create function public.cancel_bill(p_bill_id uuid)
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
  perform authz.check_bill_is_open(x.bl);
  update public.bills set status = 'cancelled', closed_at = now(), closed_by = auth.uid() where id = p_bill_id;
  perform authz.log_order_event(x.b, 'bill_cancelled', (x.bl).table_session_id,
    (select y.order_id from public.bill_orders y where y.bill_id = p_bill_id and (x.bl).table_session_id is null limit 1),
    null, jsonb_build_object('bill_id', p_bill_id));
end;
$$;

-- The guests left without paying, for example.
create function public.close_uncollected_bill(p_bill_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_reason  text := nullif(btrim(p_reason), '');
  bl        public.bills%rowtype;
begin
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  select * into x from authz.open_bill(p_bill_id, 'bills.write_off');
  if (x.bl).status not in ('open', 'paying') then
    raise exception 'This bill is already closed' using errcode = 'check_violation';
  end if;
  bl := authz.fix_bill(x.b, p_bill_id);
  update public.bills set status = 'uncollected', closed_at = now(), closed_by = auth.uid(), close_reason = v_reason
  where id = p_bill_id returning * into bl;
  perform authz.log_order_event(x.b, 'bill_closed', bl.table_session_id,
    (select y.order_id from public.bill_orders y where y.bill_id = bl.id and bl.table_session_id is null limit 1),
    null, jsonb_build_object('bill_id', bl.id, 'status', bl.status));
  perform authz.log_branch_change(x.b, 'bill.uncollected', 'bills', bl.id, null,
    jsonb_build_object('bill_no', bl.bill_no, 'total', bl.total, 'currency', bl.currency, 'reason', v_reason));
  return authz.bill_as_json(bl);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Discounts
-- -----------------------------------------------------------------------------
-- The highest discount the caller may give here, in percent. Empty = any.
create function authz.my_discount_limit(b public.branches)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when authz.has_permission('bills.discount_any', b.customer_id, b.brand_id, b.id) then null
    when authz.has_permission('bills.discount_more', b.customer_id, b.brand_id, b.id) then s.manager_discount_percent
    when authz.has_permission('bills.discount', b.customer_id, b.brand_id, b.id) then s.cashier_discount_percent
    else 0 end
  from authz.billing_settings_of(b.brand_id) s;
$$;

-- One discount per dish and one for the whole bill. Giving another one in the
-- same place replaces it. p_order_item_id empty = the whole bill.
create function public.give_bill_discount(
  p_bill_id        uuid,
  p_kind           text,
  p_value          numeric,
  p_reason         text,
  p_order_item_id  uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_reason  text := nullif(btrim(p_reason), '');
  v_limit   numeric;
  v_unit    numeric;
  v_id      uuid;
begin
  select * into x from authz.open_bill(p_bill_id, 'bills.discount');
  perform authz.check_bill_is_open(x.bl);
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if p_kind is null or p_kind not in ('percent', 'amount') or p_value is null or p_value <= 0
     or (p_kind = 'percent' and not public.is_valid_percent(p_value))
     or (p_kind = 'amount' and p_value <> round(p_value, public.currency_decimals((x.bl).currency))) then
    raise exception 'This is not a valid discount' using errcode = 'invalid_parameter_value';
  end if;
  if p_order_item_id is not null and not exists (
       select 1 from authz.bill_lines(x.bl) l where l.order_item_id = p_order_item_id) then
    raise exception 'This dish is not on the bill' using errcode = 'no_data_found';
  end if;
  if p_kind = 'amount' and p_value > (select coalesce(sum(l.gross), 0) from authz.bill_lines(x.bl) l
                                      where p_order_item_id is null or l.order_item_id = p_order_item_id) then
    raise exception 'The discount is more than the price' using errcode = 'invalid_parameter_value';
  end if;

  v_limit := authz.my_discount_limit(x.b);
  -- Checked before saving: later the amount would just shrink to the limit.
  if v_limit is not null and p_value > (
       case when p_kind = 'percent' then v_limit
            else (select authz.round_up(sum(l.gross) * v_limit / 100, public.currency_decimals((x.bl).currency))
                  from authz.bill_lines(x.bl) l where p_order_item_id is null or l.order_item_id = p_order_item_id) end) then
    raise exception 'This discount is above your limit' using errcode = 'insufficient_privilege', detail = v_limit::text;
  end if;

  update public.bill_discounts set removed_at = now(), removed_by = auth.uid()
  where bill_id = p_bill_id and order_item_id is not distinct from p_order_item_id and removed_at is null;
  insert into public.bill_discounts (customer_id, brand_id, branch_id, bill_id, order_item_id, kind, value, limit_percent, reason)
  values ((x.b).customer_id, (x.b).brand_id, (x.b).id, p_bill_id, p_order_item_id, p_kind, p_value, v_limit, v_reason)
  returning id into v_id;

  -- Rule 6: together with the other discounts. One smallest coin of rounding is fine.
  v_unit := power(10::numeric, -public.currency_decimals((x.bl).currency));
  if v_limit is not null and exists (
       select 1 from authz.bill_lines(x.bl) l
       where (p_order_item_id is null or l.order_item_id = p_order_item_id)
         and l.item_discount + l.bill_discount > l.gross * v_limit / 100 + v_unit) then
    raise exception 'This discount is above your limit' using errcode = 'insufficient_privilege', detail = v_limit::text;
  end if;

  perform authz.log_order_event(x.b, 'bill_changed', (x.bl).table_session_id,
    (select y.order_id from public.bill_orders y where y.bill_id = p_bill_id and (x.bl).table_session_id is null limit 1),
    null, jsonb_build_object('bill_id', p_bill_id));
  perform authz.log_branch_change(x.b, 'bill.discount_given', 'bill_discounts', v_id, null,
    jsonb_build_object('bill_id', p_bill_id, 'kind', p_kind, 'value', p_value, 'currency', (x.bl).currency, 'reason', v_reason)
    || coalesce((select jsonb_build_object('name_en', i.name_en, 'name_ar', i.name_ar)
                 from public.order_items i where i.id = p_order_item_id), '{}'));
  return authz.bill_as_json(x.bl);
end;
$$;

create function public.remove_bill_discount(p_discount_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
  v  public.bill_discounts%rowtype;
begin
  select * into v from public.bill_discounts where id = p_discount_id;
  begin
    select * into x from authz.open_bill(v.bill_id, 'bills.discount');
  exception when no_data_found then
    raise exception 'Discount not found' using errcode = 'no_data_found';
  end;
  perform authz.check_bill_is_open(x.bl);
  update public.bill_discounts set removed_at = now(), removed_by = auth.uid()
  where id = p_discount_id and removed_at is null;
  if found then
    perform authz.log_order_event(x.b, 'bill_changed', (x.bl).table_session_id,
      (select y.order_id from public.bill_orders y where y.bill_id = v.bill_id and (x.bl).table_session_id is null limit 1),
      null, jsonb_build_object('bill_id', v.bill_id));
    perform authz.log_branch_change(x.b, 'bill.discount_removed', 'bill_discounts', v.id,
      jsonb_build_object('kind', v.kind, 'value', v.value, 'currency', (x.bl).currency), null);
  end if;
  return authz.bill_as_json(x.bl);
end;
$$;

create function public.set_billing_settings(
  p_brand_id                  uuid,
  p_cashier_discount_percent  numeric,
  p_manager_discount_percent  numeric,
  p_cash_rounding             numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  br     public.brands%rowtype;
  v_old  jsonb;
  v_new  jsonb;
begin
  perform authz.require_login();
  select * into br from public.brands where id = p_brand_id;
  if not found or not authz.has_permission('bills.view', br.customer_id, br.id, null) then
    raise exception 'Brand not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('billing_settings.manage', br.customer_id, br.id, null) then
    raise exception 'You are not allowed to change this' using errcode = 'insufficient_privilege';
  end if;
  if br.archived_at is not null then
    raise exception 'This brand is archived' using errcode = 'invalid_parameter_value';
  end if;
  v_new := jsonb_build_object('cashier_discount_percent', p_cashier_discount_percent,
                              'manager_discount_percent', p_manager_discount_percent, 'cash_rounding', p_cash_rounding);
  select to_jsonb(s) into v_old from authz.billing_settings_of(br.id) s;
  insert into public.billing_settings as s
    (brand_id, customer_id, cashier_discount_percent, manager_discount_percent, cash_rounding, updated_by)
  values (br.id, br.customer_id, p_cashier_discount_percent, p_manager_discount_percent, p_cash_rounding, auth.uid())
  on conflict (brand_id) do update
  set cashier_discount_percent = excluded.cashier_discount_percent,
      manager_discount_percent = excluded.manager_discount_percent,
      cash_rounding = excluded.cash_rounding, updated_at = now(), updated_by = excluded.updated_by;
  if v_old <> v_new then
    insert into public.audit_log (actor_user_id, action, customer_id, brand_id, table_name, row_id, old_values, new_values)
    values (auth.uid(), 'billing_settings.updated', br.customer_id, br.id, 'billing_settings', br.id::text, v_old, v_new);
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Reading and splitting
-- -----------------------------------------------------------------------------
create function public.bill_details(p_bill_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
  b   public.branches%rowtype;
begin
  perform authz.require_login();
  select * into bl from public.bills where id = p_bill_id;
  select * into b from public.branches where id = bl.branch_id;
  if bl.id is null or not authz.has_permission('bills.view', b.customer_id, b.brand_id, b.id) then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end if;
  return authz.bill_as_json(bl) || jsonb_build_object(
    'discount_limit', authz.my_discount_limit(b),
    'cash_rounding', (select s.cash_rounding from authz.billing_settings_of(b.brand_id) s));
end;
$$;

-- { bills, unbilled_order_ids }: orders with dishes that are on no bill yet.
create function public.table_bills(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  s  public.table_sessions%rowtype;
begin
  perform authz.require_login();
  select * into s from public.table_sessions where id = p_session_id;
  if s.id is null or not authz.has_permission('bills.view', s.customer_id, s.brand_id, s.branch_id) then
    raise exception 'Table session not found' using errcode = 'no_data_found';
  end if;
  return jsonb_build_object(
    'bills', (select coalesce(jsonb_agg(authz.bill_as_json(x) order by x.created_at), '[]')
              from public.bills x where x.table_session_id = s.id and x.status <> 'cancelled'),
    'unbilled_order_ids', (
      select coalesce(jsonb_agg(o.id order by o.order_no), '[]') from public.orders o
      where o.table_session_id = s.id
        and exists (select 1 from public.order_items i where i.order_id = o.id and i.status <> 'cancelled'
                    and not exists (select 1 from public.bill_items y where y.order_item_id = i.id))
        and not exists (select 1 from public.bills x cross join lateral authz.bill_order_ids(x) as z (id)
                        where x.table_session_id = s.id and x.status = 'open' and z.id = o.id)));
end;
$$;

-- Works out shares and saves nothing. The rest is what they leave open.
--   { "way": "equal", "people": 3 }
--   { "way": "percent", "percents": [40, 60] }
--   { "way": "items", "shares": [ [ { "order_item_id": ..., "quantity": 2 } ], ... ] }
-- Returns { total, shares: [amount, ...], rest }.
create function authz.split_bill(bl public.bills, p_split jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d         int := public.currency_decimals(bl.currency);
  v_total   numeric;
  v_shares  numeric[] := '{}';
  v_upto    numeric := 0;
  v_percent numeric;
  v_people  int;
  v_share   jsonb;
  v_piece   record;
  v_line    record;
  v_taken   jsonb := '{}';
  v_before  int;
  v_sum     numeric;
begin
  select coalesce(sum(l.total), 0) into v_total from authz.bill_lines(bl) l;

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
    for v_share in select x from jsonb_array_elements(p_split -> 'shares') with ordinality as e (x, n) order by n loop
      if jsonb_typeof(v_share) <> 'array' or jsonb_array_length(v_share) not between 1 and 200 then
        raise exception 'Choose at least one dish for each person' using errcode = 'invalid_parameter_value';
      end if;
      v_sum := 0;
      for v_piece in select r.* from jsonb_array_elements(v_share) as e (x)
                     cross join lateral jsonb_to_record(e.x) as r (order_item_id uuid, quantity int) loop
        select l.quantity, l.total into v_line from authz.bill_lines(bl) l where l.order_item_id = v_piece.order_item_id;
        if not found then
          raise exception 'This dish is not on the bill' using errcode = 'no_data_found';
        end if;
        v_before := coalesce((v_taken ->> v_piece.order_item_id::text)::int, 0);
        if v_piece.quantity is null or v_piece.quantity < 1 or v_before + v_piece.quantity > v_line.quantity then
          raise exception 'That is more than what is left of this dish'
            using errcode = 'check_violation', detail = v_piece.order_item_id::text;
        end if;
        v_sum := v_sum + authz.part_of_amount(v_line.total, v_before, v_before + v_piece.quantity, v_line.quantity, d);
        v_taken := v_taken || jsonb_build_object(v_piece.order_item_id::text, v_before + v_piece.quantity);
      end loop;
      v_shares := v_shares || v_sum;
    end loop;

  else
    raise exception 'Choose how to split the bill' using errcode = 'invalid_parameter_value';
  end if;

  return jsonb_build_object('total', v_total, 'shares', to_jsonb(v_shares),
                            'rest', v_total - (select sum(x) from unnest(v_shares) as x));
end;
$$;

create function public.split_bill(p_bill_id uuid, p_split jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
begin
  select * into bl from public.bills where id = p_bill_id;
  begin
    perform authz.open_branch_for_orders(bl.branch_id, 'bills.manage');
  exception when no_data_found then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end;
  return authz.split_bill(bl, p_split);
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. A table with an unfinished bill cannot be freed
-- -----------------------------------------------------------------------------
-- As before, with this one check added. Orders that are on no bill at all are
-- stopped too once the billing screens exist (step 3).
create or replace function public.free_table(p_session_id uuid, p_even_if_not_served boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_session_for_change(p_session_id);
  if exists (select 1 from public.bills where table_session_id = p_session_id and status in ('open', 'paying')) then
    raise exception 'This table still has a bill to pay' using errcode = 'check_violation', detail = 'unpaid_bill';
  end if;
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

-- -----------------------------------------------------------------------------
-- 9. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.billing_settings_of(uuid),
  authz.round_up(numeric, int),
  authz.part_of_amount(numeric, numeric, numeric, numeric, int),
  authz.bill_order_ids(public.bills),
  authz.bill_lines(public.bills),
  authz.bill_as_json(public.bills),
  authz.fix_bill(public.branches, uuid),
  authz.open_bill(uuid, text),
  authz.check_bill_is_open(public.bills),
  authz.set_bill_orders(public.branches, public.bills, uuid[]),
  authz.my_discount_limit(public.branches),
  authz.split_bill(public.bills, jsonb)
  from public, anon, authenticated;

revoke all on function
  public.make_table_bill(uuid, uuid[]),
  public.change_bill_orders(uuid, uuid[]),
  public.cancel_bill(uuid),
  public.close_uncollected_bill(uuid, text),
  public.give_bill_discount(uuid, text, numeric, text, uuid),
  public.remove_bill_discount(uuid),
  public.set_billing_settings(uuid, numeric, numeric, numeric),
  public.bill_details(uuid),
  public.table_bills(uuid),
  public.split_bill(uuid, jsonb)
  from public, anon;
grant execute on function
  public.make_table_bill(uuid, uuid[]),
  public.change_bill_orders(uuid, uuid[]),
  public.cancel_bill(uuid),
  public.close_uncollected_bill(uuid, text),
  public.give_bill_discount(uuid, text, numeric, text, uuid),
  public.remove_bill_discount(uuid),
  public.set_billing_settings(uuid, numeric, numeric, numeric),
  public.bill_details(uuid),
  public.table_bills(uuid),
  public.split_bill(uuid, jsonb)
  to authenticated;

alter table public.billing_settings enable row level security;
alter table public.bills            enable row level security;
alter table public.bill_orders      enable row level security;
alter table public.bill_items       enable row level security;
alter table public.bill_discounts   enable row level security;
alter table public.bill_counters    enable row level security;

revoke all on table public.billing_settings, public.bills, public.bill_orders, public.bill_items,
                    public.bill_discounts, public.bill_counters
  from anon, authenticated;
grant select on table public.billing_settings, public.bills, public.bill_orders, public.bill_items, public.bill_discounts
  to authenticated;

create policy billing_settings_select on public.billing_settings
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, null));
create policy bills_select on public.bills
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy bill_orders_select on public.bill_orders
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy bill_items_select on public.bill_items
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
create policy bill_discounts_select on public.bill_discounts
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
