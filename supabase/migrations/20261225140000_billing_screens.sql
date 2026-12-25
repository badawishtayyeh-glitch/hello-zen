-- =============================================================================
-- Migration: what the cashier and waiter screens need (Phase 5, step 3)
-- =============================================================================
--   branch_bills        the bills still to be paid, and those of one working day
--   branch_day_money    a day's money by way of paying, and its shared tips
--   quote_refund        what chosen dishes would give back
--
-- Changed rules:
--   1. Counter orders are only paid through a bill. The old Paid button
--      (mark_order_paid) and its permission are gone.
--   2. A table can only be freed when everything on it is on a closed bill.
--      Guests who left without paying: a manager closes the bill as not
--      collected. A bill with nothing left on it disappears by itself.
--   3. Tables that were forgotten until the next working day can still be
--      billed: branch_bills lists them for a week.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. The old Paid button
-- -----------------------------------------------------------------------------
drop function public.mark_order_paid(uuid, numeric);
drop trigger orders_paid_through_bill on public.orders;
drop function authz.check_paid_through_bill();
delete from public.role_permissions where permission_id = 'orders.mark_paid';
delete from public.permissions where id = 'orders.mark_paid';

-- -----------------------------------------------------------------------------
-- 2. Freeing a table
-- -----------------------------------------------------------------------------
-- Orders of a table with something on no bill at all.
create function authz.unbilled_orders(p_session_id uuid)
returns setof public.orders
language sql
stable
security definer
set search_path = ''
as $$
  select o.* from public.orders o
  where o.table_session_id = p_session_id
    and exists (select 1 from public.order_items i where i.order_id = o.id and i.status <> 'cancelled'
                and not exists (select 1 from public.bill_items y where y.order_item_id = i.id))
    and not exists (select 1 from public.bills x cross join lateral authz.bill_order_ids(x) as z (id)
                    where x.table_session_id = p_session_id and x.status = 'open' and z.id = o.id);
$$;

create or replace function public.free_table(p_session_id uuid, p_even_if_not_served boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x   record;
  bl  public.bills%rowtype;
begin
  select * into x from authz.open_session_for_change(p_session_id);
  if p_even_if_not_served is not true and exists (
       select 1 from public.orders o join public.order_items i on i.order_id = o.id
       where o.table_session_id = p_session_id and i.status in ('sent', 'preparing', 'ready')) then
    raise exception 'Some items at this table are not served yet' using errcode = 'check_violation';
  end if;
  for bl in select * from public.bills where table_session_id = p_session_id and status in ('open', 'paying') loop
    if bl.status = 'paying' or exists (select 1 from authz.bill_lines(bl)) then
      raise exception 'This table still has a bill to pay' using errcode = 'check_violation', detail = 'unpaid_bill';
    end if;
    update public.bills set status = 'cancelled', closed_at = now(), closed_by = auth.uid() where id = bl.id;
  end loop;
  if exists (select 1 from authz.unbilled_orders(p_session_id)) then
    raise exception 'Some orders at this table are not on a bill yet' using errcode = 'check_violation', detail = 'no_bill';
  end if;
  update public.table_sessions
  set closed_at = now(), closed_by = auth.uid(), close_reason = 'freed'
  where id = p_session_id;
  perform authz.log_order_event(x.b, 'table_freed', p_session_id, null, null, null);
end;
$$;

create or replace function public.table_bills(p_session_id uuid)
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
    'unbilled_order_ids', (select coalesce(jsonb_agg(o.id order by o.order_no), '[]') from authz.unbilled_orders(s.id) o));
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. The bills of a branch
-- -----------------------------------------------------------------------------
-- p_date: a working day; empty = today.
create function public.branch_bills(p_branch_id uuid, p_date date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set jit = off
as $$
declare
  b        public.branches := authz.open_branch_for_orders(p_branch_id, 'bills.view');
  v_today  date := authz.business_date(b.time_zone, now());
  v_date   date := coalesce(p_date, v_today);
begin
  return jsonb_build_object(
    'date', v_date, 'today', v_today,
    'bills', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', z.id, 'bill_no', z.bill_no, 'status', z.status, 'currency', z.currency, 'created_at', z.created_at, 'closed_at', z.closed_at,
        'table_name', z.table_name, 'total', z.sum_total, 'left', case when z.status in ('open', 'paying') then z.sum_total - z.paid else 0 end,
        'refunded', z.refunded, 'order_nos', z.order_nos) order by z.closed_at desc nulls first, z.created_at desc), '[]')
      from (
        select x.*, authz.bill_total(x) as sum_total, authz.bill_paid(x.id) as paid,
          (select t.name from public.table_sessions s join public.dining_tables t on t.id = s.table_id where s.id = x.table_session_id) as table_name,
          (select coalesce(sum(r.amount), 0) from public.refunds r where r.bill_id = x.id) as refunded,
          (select jsonb_agg(o.order_no order by o.order_no) from authz.bill_order_ids(x) as y (id) join public.orders o on o.id = y.id) as order_nos
        from public.bills x
        where x.branch_id = b.id
          and (x.status = 'paying' or (x.status in ('paid', 'uncollected') and x.business_date = v_date)
               or (x.status = 'open' and exists (select 1 from authz.bill_lines(x))))
      ) z),
    'unbilled', (
      select coalesce(jsonb_agg(jsonb_build_object('session_id', s.id, 'table_name', t.name, 'business_date', s.business_date,
               'order_nos', u.order_nos) order by s.business_date, t.name), '[]')
      from public.table_sessions s join public.dining_tables t on t.id = s.table_id
      cross join lateral (select jsonb_agg(o.order_no order by o.order_no) as order_nos from authz.unbilled_orders(s.id) o) u
      where s.branch_id = b.id and s.business_date between v_today - 7 and v_today
        and (s.closed_at is not null or s.business_date < v_today) and u.order_nos is not null));
end;
$$;

create index payments_branch_day_idx on public.payments (branch_id, created_at);
create index refunds_branch_day_idx on public.refunds (branch_id, created_at);

-- For managers. Tips are one shared total per branch and day.
create function public.branch_day_money(p_branch_id uuid, p_date date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b       public.branches := authz.open_branch_for_orders(p_branch_id, 'cash_sessions.view');
  v_date  date := coalesce(p_date, authz.business_date(b.time_zone, now()));
  -- The working day starts at 05:00 (see authz.business_date).
  v_from  timestamptz := (v_date + time '05:00') at time zone b.time_zone;
  v_to    timestamptz := (v_date + 1 + time '05:00') at time zone b.time_zone;
begin
  return (
    select jsonb_build_object(
      'date', v_date, 'currency', b.currency,
      'tips', coalesce(sum(m.tips), 0),
      'methods', coalesce(jsonb_agg(jsonb_build_object('method', m.method, 'paid', m.paid, 'refunded', m.refunded, 'tips', m.tips)
                                    order by m.method), '[]'))
    from (
      select z.method, sum(z.paid) as paid, sum(z.refunded) as refunded, sum(z.tip) as tips
      from (select p.method, p.amount + p.rounding as paid, 0 as refunded, p.tip from public.payments p
            where p.branch_id = b.id and p.status = 'succeeded' and p.created_at >= v_from and p.created_at < v_to
            union all
            select r.method, 0, r.amount + r.rounding, -r.tip from public.refunds r
            where r.branch_id = b.id and r.created_at >= v_from and r.created_at < v_to) z
      group by z.method) m);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Before a refund
-- -----------------------------------------------------------------------------
-- The amount refund_bill() expects for these dishes.
create function public.quote_refund(p_bill_id uuid, p_items jsonb)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
begin
  perform authz.require_login();
  select * into bl from public.bills where id = p_bill_id;
  if bl.id is null or not authz.has_permission('bills.view', bl.customer_id, bl.brand_id, bl.branch_id) then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end if;
  if bl.status <> 'paid' then
    raise exception 'Only a paid bill can be refunded' using errcode = 'check_violation';
  end if;
  return (authz.price_of_pieces(bl, p_items, (
    select jsonb_object_agg(l.order_item_id, authz.refunded_quantity(l.order_item_id)) from public.bill_items l where l.bill_id = bl.id))).amount;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function authz.unbilled_orders(uuid) from public, anon, authenticated;
revoke all on function
  public.branch_bills(uuid, date),
  public.branch_day_money(uuid, date),
  public.quote_refund(uuid, jsonb)
  from public, anon;
grant execute on function
  public.branch_bills(uuid, date),
  public.branch_day_money(uuid, date),
  public.quote_refund(uuid, jsonb)
  to authenticated;
