-- =============================================================================
-- Migration: the guest's bill on their phone (Phase 5, step 4)
-- =============================================================================
--   bill_requests       "we would like to pay": how much, a tip and how
--   guest_bill          the bills of the guest's own table
--   guest_split_bill    works out a share of what is left
--   guest_ask_to_pay    tells staff
--
-- Rules enforced by the database itself:
--   1. A phone sees only the table it is at, and only while it is there. Like
--      the orders, the bill is shared by everyone at the table.
--   2. Guests never see who took a payment, slip numbers or staff's reasons.
--   3. A request is only a wish. It takes no money and changes no bill; staff
--      still take the payment. Paying online comes in step 6.
--   4. The database works out the amount of a request.
--   5. One open request per phone, and at most ten in ten minutes.
-- =============================================================================

create table public.bill_requests (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  table_session_id  uuid not null,
  guest_session_id  uuid not null references public.guest_sessions (id) on delete cascade,
  bill_id           uuid references public.bills (id) on delete restrict,   -- empty = staff have not made it yet
  method            text not null check (method in ('cash', 'card', 'cliq')),
  amount            numeric not null check (amount > 0),
  tip               numeric not null default 0 check (tip >= 0),
  items             jsonb,                                                  -- the dishes, if chosen by dish
  created_at        timestamptz not null default now(),
  closed_at         timestamptz,
  closed_by         uuid references auth.users (id) on delete set null,     -- empty = the guest

  constraint bill_requests_session_fkey
    foreign key (table_session_id, branch_id, brand_id, customer_id)
    references public.table_sessions (id, branch_id, brand_id, customer_id) on delete restrict
);
create unique index bill_requests_one_open on public.bill_requests (guest_session_id) where closed_at is null;
create index bill_requests_guest_idx on public.bill_requests (guest_session_id, created_at);
create index bill_requests_session_idx on public.bill_requests (table_session_id);
create index bill_requests_customer_id_idx on public.bill_requests (customer_id);
comment on table public.bill_requests is 'A guest asked to pay. Only a message to staff; it takes no money.';

-- -----------------------------------------------------------------------------
-- 1. The bills of a table, as its guests see them
-- -----------------------------------------------------------------------------
-- The bill staff would make now for what is on no bill yet. It is not saved.
create function authz.bill_to_come(s public.table_sessions, b public.branches)
returns public.bills
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
begin
  bl.id := gen_random_uuid();
  bl.customer_id := s.customer_id; bl.brand_id := s.brand_id; bl.branch_id := s.branch_id;
  bl.table_session_id := s.id; bl.whole_table := true; bl.currency := b.currency; bl.status := 'open'; bl.created_at := now();
  return bl;
end;
$$;

-- p_bill_id empty = the bill to come.
create function authz.guest_bill_row(g public.guest_sessions, b public.branches, p_bill_id uuid)
returns public.bills
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
begin
  if p_bill_id is null then
    if not exists (select 1 from authz.unbilled_orders(g.table_session_id)) then
      raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
    end if;
    return authz.bill_to_come((select s from public.table_sessions s where s.id = g.table_session_id), b);
  end if;
  select * into bl from public.bills x
  where x.id = p_bill_id and x.table_session_id = g.table_session_id and x.status in ('open', 'paying', 'paid');
  if not found then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end if;
  return bl;
end;
$$;

-- Rule 2: only what is named here.
create function authz.guest_bill_as_json(bl public.bills, p_guest_session_id uuid, p_saved boolean)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', case when p_saved then bl.id end, 'status', x -> 'status', 'bill_no', x -> 'bill_no', 'currency', x -> 'currency',
    'gross', x -> 'gross', 'discount', x -> 'discount', 'subtotal', x -> 'subtotal', 'service_charge', x -> 'service_charge',
    'tax', x -> 'tax', 'total', x -> 'total', 'paid', x -> 'paid', 'left', x -> 'left', 'paid_items', x -> 'paid_items',
    'refunded', x -> 'refunded',
    'lines', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'order_item_id', l -> 'order_item_id', 'order_no', l -> 'order_no', 'guest_name', l -> 'guest_name',
               'name_en', l -> 'name_en', 'name_ar', l -> 'name_ar', 'quantity', l -> 'quantity', 'gross', l -> 'gross',
               'options', l -> 'options',
               'mine', ob.guest_session_id is not distinct from p_guest_session_id) order by n), '[]')
      from jsonb_array_elements(x -> 'lines') with ordinality as e (l, n)
      join public.order_items i on i.id = (l ->> 'order_item_id')::uuid
      join public.order_batches ob on ob.id = i.batch_id))
  from (select authz.bill_as_json(bl) as x) j;
$$;

create function public.guest_bill(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  x       record;
  s       public.table_sessions%rowtype;
  bl      public.bills%rowtype;
  v_all   jsonb := '[]';
begin
  select * into x from authz.open_guest(p_key, false);
  select * into s from public.table_sessions where id = (x.g).table_session_id;
  if found then
    for bl in select * from public.bills where table_session_id = s.id and status in ('open', 'paying', 'paid') order by created_at loop
      if bl.status <> 'open' or exists (select 1 from authz.bill_lines(bl)) then
        v_all := v_all || authz.guest_bill_as_json(bl, (x.g).id, true);
      end if;
    end loop;
    if exists (select 1 from authz.unbilled_orders(s.id)) then
      v_all := v_all || authz.guest_bill_as_json(authz.bill_to_come(s, x.b), (x.g).id, false);
    end if;
  end if;
  return jsonb_build_object(
    'bills', v_all,
    'cash_rounding', (select z.cash_rounding from authz.billing_settings_of((x.b).brand_id) z),
    'request', (select jsonb_build_object('bill_id', r.bill_id, 'method', r.method, 'amount', r.amount, 'tip', r.tip, 'created_at', r.created_at)
                from public.bill_requests r
                where r.guest_session_id = (x.g).id and r.table_session_id = s.id and r.closed_at is null));
end;
$$;

-- Of what is left to pay. p_split: as in split_bill().
create function public.guest_split_bill(p_key text, p_bill_id uuid, p_split jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, false);
  return authz.split_bill(authz.guest_bill_row(x.g, x.b, p_bill_id), p_split);
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. Asking to pay
-- -----------------------------------------------------------------------------
-- p_split empty = p_amount, or everything left when that is empty too.
create function public.guest_ask_to_pay(p_key text, p_bill_id uuid, p_method text, p_split jsonb default null, p_amount numeric default null, p_tip numeric default 0)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  bl        public.bills%rowtype;
  v_left    numeric;
  v_amount  numeric;
begin
  select * into x from authz.open_guest(p_key, true);
  if p_method is null or p_method not in ('cash', 'card', 'cliq') then
    raise exception 'Choose how the guest pays' using errcode = 'invalid_parameter_value';
  end if;
  bl := authz.guest_bill_row(x.g, x.b, p_bill_id);
  perform authz.check_amount(coalesce(p_tip, 0), bl.currency);
  if bl.status = 'paid' then
    raise exception 'This bill is already closed' using errcode = 'check_violation';
  end if;
  if (select count(*) from public.bill_requests where guest_session_id = (x.g).id and created_at > now() - interval '10 minutes') >= 10 then
    raise exception 'Too many tries. Please wait a few minutes' using errcode = 'check_violation', detail = 'too_many';
  end if;

  v_left := authz.bill_total(bl) - authz.bill_paid(bl.id);
  if p_split is not null then
    v_amount := (authz.split_bill(bl, p_split) -> 'shares' ->> 0)::numeric;
  else
    v_amount := coalesce(p_amount, v_left);
    perform authz.check_amount(v_amount, bl.currency);
  end if;
  if v_amount > v_left then
    raise exception 'Less than this is left to pay' using errcode = 'check_violation', detail = v_left::text;
  end if;
  if v_amount = 0 then
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;

  update public.bill_requests set closed_at = now() where guest_session_id = (x.g).id and closed_at is null;
  insert into public.bill_requests
    (customer_id, brand_id, branch_id, table_session_id, guest_session_id, bill_id, method, amount, tip, items)
  values (bl.customer_id, bl.brand_id, bl.branch_id, bl.table_session_id, (x.g).id, p_bill_id, p_method, v_amount, coalesce(p_tip, 0),
          case when p_split ->> 'way' = 'items' then p_split -> 'shares' -> 0 end);
  perform authz.log_order_event(x.b, 'bill_requested', bl.table_session_id, null, null, null, null, (x.g).id);
end;
$$;

create function public.guest_take_back_request(p_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, true);
  update public.bill_requests set closed_at = now() where guest_session_id = (x.g).id and closed_at is null;
end;
$$;

-- Staff: done, or nothing to do. Pressing twice is harmless.
create function public.close_bill_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r  public.bill_requests%rowtype;
  b  public.branches;
begin
  select * into r from public.bill_requests where id = p_request_id;
  begin
    b := authz.open_branch_for_orders(r.branch_id, 'bills.manage');
  exception when no_data_found then
    raise exception 'Request not found' using errcode = 'no_data_found';
  end;
  update public.bill_requests set closed_at = now(), closed_by = auth.uid() where id = r.id and closed_at is null;
end;
$$;

-- When nothing is left to pay at the table, nobody waits for staff any more.
-- A request outlives a cancelled bill.
create function authz.close_requests_of_paid_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'cancelled' then   -- its dishes go on the next bill
    update public.bill_requests set bill_id = null where bill_id = new.id and closed_at is null;
    return null;
  end if;
  update public.bill_requests set closed_at = now(), closed_by = auth.uid()
  where table_session_id = new.table_session_id and closed_at is null
    and (bill_id = new.id or not exists (select 1 from authz.unbilled_orders(new.table_session_id))
                         and not exists (select 1 from public.bills x where x.table_session_id = new.table_session_id and x.status in ('open', 'paying')));
  return null;
end;
$$;
create trigger bills_close_requests after update of status on public.bills
  for each row when (new.status in ('paid', 'uncollected', 'cancelled') and new.table_session_id is not null)
  execute function authz.close_requests_of_paid_bill();

-- -----------------------------------------------------------------------------
-- 3. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.bill_to_come(public.table_sessions, public.branches),
  authz.guest_bill_row(public.guest_sessions, public.branches, uuid),
  authz.guest_bill_as_json(public.bills, uuid, boolean),
  authz.close_requests_of_paid_bill()
  from public, anon, authenticated;
revoke all on function
  public.guest_bill(text),
  public.guest_split_bill(text, uuid, jsonb),
  public.guest_ask_to_pay(text, uuid, text, jsonb, numeric, numeric),
  public.guest_take_back_request(text),
  public.close_bill_request(uuid)
  from public;
revoke all on function public.close_bill_request(uuid) from anon;
grant execute on function
  public.guest_bill(text),
  public.guest_split_bill(text, uuid, jsonb),
  public.guest_ask_to_pay(text, uuid, text, jsonb, numeric, numeric),
  public.guest_take_back_request(text)
  to anon, authenticated;
grant execute on function public.close_bill_request(uuid) to authenticated;

alter table public.bill_requests enable row level security;
revoke all on table public.bill_requests from anon, authenticated;
grant select on table public.bill_requests to authenticated;
create policy bill_requests_select on public.bill_requests
  for select to authenticated using (authz.has_permission('bills.view', customer_id, brand_id, branch_id));
