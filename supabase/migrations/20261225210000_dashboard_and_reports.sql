-- =============================================================================
-- Migration: dashboard and reports (Phase 6, step 2)
-- =============================================================================
-- No new tables. Everything is worked out from the bills, payments, refunds,
-- orders and reviews that are already there.
--
-- Spec: docs/phase-6/management-and-customer-experience-spec.md
--
--   business_report(customer, brand, branch, from, to)
--       all numbers of the dashboard, next to the same days a week earlier
--   report_rows(list, customer, brand, branch, from, to, after)
--       bills, payments (with refunds) or reviews, one by one, for downloads
--
-- How the numbers are counted:
--   1. A bill counts on the working day (05:00 to 05:00 at its branch) on which
--      it was fully paid. It never changes afterwards, so neither does the day.
--   2. Sales = dishes on paid bills after discounts. Service charge, tax and
--      tips are never part of sales.
--   3. Payments, tips and refunds count on the day the money moved. A refund
--      never changes the sales of an old day.
--   4. Every currency has its own numbers. They are never added together.
--   5. Only branches that the caller may see are read. When Hello-Zen staff
--      look at a restaurant's numbers, that is written to its history.
--   6. While a day is still going, it is compared with the same part of the
--      day a week earlier, not with a whole day.
--   7. Archived branches still count: their past sales happened.
-- =============================================================================

insert into public.permissions (id, description_en) values
  ('reports.view', 'See the dashboard, reports and downloads within your scope');
insert into public.role_permissions (role_id, permission_id)
select r, 'reports.view'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'customer_group_manager',
                  'customer_authorized_person', 'brand_manager', 'brand_supervisor', 'branch_manager']) as r;

create index bills_closed_idx on public.bills (branch_id, closed_at) where status in ('paid', 'uncollected');
create index cash_sessions_closed_idx on public.cash_sessions (branch_id, closed_at) where closed_at is not null;

-- -----------------------------------------------------------------------------
-- 1. Which branches, and from when to when
-- -----------------------------------------------------------------------------
-- The branches the caller may see (rule 5). An error if there are none.
create function authz.open_report(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid, p_from date, p_to date)
returns uuid[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branches  uuid[];
begin
  perform authz.require_login();
  if p_to < p_from or p_to - p_from > 366 then
    raise exception 'A report covers 1 day to 1 year' using errcode = 'invalid_parameter_value';
  end if;
  select array_agg(b.id) into v_branches from public.branches b
  where b.customer_id = p_customer_id and (p_brand_id is null or b.brand_id = p_brand_id) and (p_branch_id is null or b.id = p_branch_id)
    and authz.has_permission('reports.view', b.customer_id, b.brand_id, b.id);
  if v_branches is null then
    raise exception 'Branch not found' using errcode = 'no_data_found';
  end if;
  if not exists (select 1 from authz.my_active_assignments() m where m.customer_id = p_customer_id) then
    insert into public.audit_log (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id)
    values (auth.uid(), 'reports.viewed_by_platform', p_customer_id,
            coalesce(p_brand_id, (select b.brand_id from public.branches b where b.id = p_branch_id)), p_branch_id, 'customers', p_customer_id::text);
  end if;
  return v_branches;
end;
$$;

-- The same days in each branch's own time zone. p_until cuts off the end.
-- The queries below also say "after the day before, and before 3 days later".
-- That changes no result: it tells Postgres early that only few rows are
-- needed, so that it uses the index instead of reading a whole table.
create function authz.report_times(p_branches uuid[], p_from date, p_to date, p_until timestamptz)
returns table (branch_id uuid, brand_id uuid, time_zone text, from_at timestamptz, to_at timestamptz)
language sql
stable
rows 5   -- so that the indexes by branch and time are used
security definer
set search_path = ''
as $$
  select b.id, b.brand_id, b.time_zone, (p_from + time '05:00') at time zone b.time_zone,
         least((p_to + 1 + time '05:00') at time zone b.time_zone, p_until)
  from public.branches b where b.id = any (p_branches);
$$;

-- -----------------------------------------------------------------------------
-- 2. The money, per currency
-- -----------------------------------------------------------------------------
create function authz.report_money(p_branches uuid[], p_from date, p_to date, p_until timestamptz)
returns table (currency text, numbers jsonb)
language sql
stable
security definer
set search_path = ''
set jit = off
as $$
  with t as materialized (select * from authz.report_times(p_branches, p_from, p_to, p_until)),
  paid as (
    select b.currency::text as currency, count(*) as bills, sum(b.subtotal) as sales, sum(b.discount) as discount,
           count(*) filter (where b.discount > 0) as discount_count, sum(b.service_charge) as service_charge, sum(b.tax) as tax
    from t join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > p_from - 1 and b.closed_at < p_to + 3
    where b.status = 'paid' group by 1
  ),
  lost as (   -- what was never collected
    select b.currency::text as currency, count(*) as bills,
           sum(b.total - coalesce((select sum(p.amount) from public.payments p where p.bill_id = b.id and p.status = 'succeeded'), 0)) as amount
    from t join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > p_from - 1 and b.closed_at < p_to + 3
    where b.status = 'uncollected' group by 1
  ),
  moved as (
    select b.currency::text as currency, m.method, sum(m.paid) as paid, sum(m.refunded) as refunded, sum(m.tip) as tips, sum(m.is_refund) as refund_count
    from (
      select p.bill_id, p.method, p.amount + p.rounding as paid, 0 as refunded, p.tip, 0 as is_refund
      from t join public.payments p on p.branch_id = t.branch_id and p.created_at >= t.from_at and p.created_at < t.to_at and p.created_at > p_from - 1 and p.created_at < p_to + 3
      where p.status = 'succeeded'
      union all
      select r.bill_id, r.method, 0, r.amount + r.rounding, -r.tip, 1
      from t join public.refunds r on r.branch_id = t.branch_id and r.created_at >= t.from_at and r.created_at < t.to_at and r.created_at > p_from - 1 and r.created_at < p_to + 3
    ) m join public.bills b on b.id = m.bill_id
    group by 1, 2
  ),
  methods as (
    select m.currency, sum(m.tips) as tips, sum(m.refunded) as refunds, sum(m.refund_count) as refund_count,
           jsonb_agg(jsonb_build_object('method', m.method, 'paid', m.paid, 'refunded', m.refunded) order by m.method) as list
    from moved m group by 1
  ),
  -- Not the counter orders that nobody paid for: nothing was made.
  cancelled as (
    select o.currency::text as currency, sum(i.quantity) as dishes, sum(i.line_total) as amount
    from t join public.order_items i on i.branch_id = t.branch_id and i.status = 'cancelled' and i.status_changed_at >= t.from_at and i.status_changed_at < t.to_at and i.status_changed_at > p_from - 1 and i.status_changed_at < p_to + 3
    join public.orders o on o.id = i.order_id
    where o.source <> 'pager' or o.paid_at is not null group by 1
  ),
  drawers as (
    select s.currency::text as currency, sum(greatest(s.expected - s.counted, 0)) as short, sum(greatest(s.counted - s.expected, 0)) as over
    from t join public.cash_sessions s on s.branch_id = t.branch_id and s.closed_at >= t.from_at and s.closed_at < t.to_at and s.closed_at > p_from - 1 and s.closed_at < p_to + 3
    group by 1
  )
  select c.currency, jsonb_build_object(
    'sales', coalesce(p.sales, 0), 'bills', coalesce(p.bills, 0), 'average', round(p.sales / p.bills, 3),
    'discount', coalesce(p.discount, 0), 'discount_count', coalesce(p.discount_count, 0),
    'service_charge', coalesce(p.service_charge, 0), 'tax', coalesce(p.tax, 0),
    'tips', coalesce(m.tips, 0), 'refunds', coalesce(m.refunds, 0), 'refund_count', coalesce(m.refund_count, 0), 'methods', coalesce(m.list, '[]'),
    'uncollected', coalesce(l.amount, 0), 'uncollected_count', coalesce(l.bills, 0),
    'cancelled', coalesce(x.amount, 0), 'cancelled_count', coalesce(x.dishes, 0),
    'drawer_short', coalesce(d.short, 0), 'drawer_over', coalesce(d.over, 0))
  from (select currency from paid union select currency from lost union select currency from methods
        union select currency from cancelled union select currency from drawers) c
  left join paid p using (currency) left join lost l using (currency) left join methods m using (currency)
  left join cancelled x using (currency) left join drawers d using (currency);
$$;

-- Usual minutes from sending (or paying at a counter) to ready. Empty when
-- fewer than 5 dishes were marked ready: that would say little.
create function authz.report_kitchen(p_branches uuid[], p_from date, p_to date, p_until timestamptz)
returns numeric
language sql
stable
security definer
set search_path = ''
set jit = off
as $$
  select case when count(*) >= 5 then
           round((percentile_cont(0.5) within group (order by extract(epoch from r.ready_at - coalesce(o.paid_at, i.created_at))) / 60)::numeric) end
  from (
    select e.order_item_id, max(e.created_at) as ready_at   -- the last time, if it was undone
    from authz.report_times(p_branches, p_from, p_to, p_until) t
    join public.order_events e on e.branch_id = t.branch_id and e.created_at >= t.from_at and e.created_at < t.to_at and e.created_at > p_from - 1 and e.created_at < p_to + 3
    where e.event = 'item_moved' and e.details ->> 'to' = 'ready'
    group by 1
  ) r
  join public.order_items i on i.id = r.order_item_id and i.status in ('ready', 'served')
  join public.orders o on o.id = i.order_id;
$$;

-- -----------------------------------------------------------------------------
-- 3. The dashboard
-- -----------------------------------------------------------------------------
-- Without dates: today. The answer says which days it covers.
create function public.business_report(
  p_customer_id uuid, p_brand_id uuid default null, p_branch_id uuid default null, p_from date default null, p_to date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  v_branches  uuid[] := authz.open_report(p_customer_id, p_brand_id, p_branch_id, coalesce(p_from, current_date), coalesce(p_to, p_from, current_date));
  v_today     date;
  v_from      date;
  v_to        date;
  v_shift     int;
  v_until     timestamptz;   -- for the week before (rule 6)
begin
  select max(authz.business_date(b.time_zone, now())) into v_today from public.branches b where b.id = any (v_branches);
  v_from := coalesce(p_from, v_today);
  v_to := coalesce(p_to, v_from);
  -- Whole weeks back, so that a Friday is compared with a Friday.
  v_shift := ((v_to - v_from) / 7 + 1) * 7;
  v_until := now() - make_interval(days => v_shift);
  return jsonb_build_object(
    'today', v_today, 'from', v_from, 'to', v_to, 'before_from', v_from - v_shift, 'before_to', v_to - v_shift,
    'money', (
      with now_money as materialized (select * from authz.report_money(v_branches, v_from, v_to, 'infinity')),
           before_money as materialized (select * from authz.report_money(v_branches, v_from - v_shift, v_to - v_shift, v_until))
      select coalesce(jsonb_agg(jsonb_build_object('currency', c.currency, 'now', n.numbers, 'before', b.numbers,
        'days', d.list, 'places', pl.list, 'dishes', di.list) order by c.currency), '[]')
      from (select currency from now_money union select currency from before_money) c
      left join now_money n on n.currency = c.currency
      left join before_money b on b.currency = c.currency
      cross join lateral (
        select coalesce(jsonb_agg(jsonb_build_object('day', x.day, 'sales', x.sales, 'bills', x.bills, 'service_charge', x.service_charge,
                                                     'tax', x.tax, 'tips', x.tips, 'refunds', x.refunds) order by x.day), '[]') as list
        from (
          select z.day, sum(z.sales) as sales, sum(z.bills) as bills, sum(z.service_charge) as service_charge, sum(z.tax) as tax, sum(z.tips) as tips, sum(z.refunds) as refunds
          from (
            select authz.business_date(t.time_zone, b.closed_at) as day, b.subtotal as sales, 1 as bills, b.service_charge, b.tax, 0 as tips, 0 as refunds
            from authz.report_times(v_branches, v_from, v_to, 'infinity') t
            join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > v_from - 1 and b.closed_at < v_to + 3
            where b.status = 'paid' and b.currency = c.currency
            union all
            select authz.business_date(t.time_zone, p.created_at), 0, 0, 0, 0, p.tip, 0
            from authz.report_times(v_branches, v_from, v_to, 'infinity') t
            join public.payments p on p.branch_id = t.branch_id and p.created_at >= t.from_at and p.created_at < t.to_at and p.created_at > v_from - 1 and p.created_at < v_to + 3
            join public.bills b on b.id = p.bill_id
            where p.status = 'succeeded' and p.tip > 0 and b.currency = c.currency
            union all
            select authz.business_date(t.time_zone, r.created_at), 0, 0, 0, 0, -r.tip, r.amount + r.rounding
            from authz.report_times(v_branches, v_from, v_to, 'infinity') t
            join public.refunds r on r.branch_id = t.branch_id and r.created_at >= t.from_at and r.created_at < t.to_at and r.created_at > v_from - 1 and r.created_at < v_to + 3
            join public.bills b on b.id = r.bill_id
            where b.currency = c.currency
          ) z group by z.day) x) d
      cross join lateral (
        select coalesce(jsonb_agg(jsonb_build_object('branch_id', x.id, 'brand_id', x.brand_id, 'name_en', x.name_en, 'name_ar', x.name_ar,
                                                     'brand_name_en', x.brand_en, 'brand_name_ar', x.brand_ar, 'sales', x.sales, 'bills', x.bills)
                                  order by x.sales desc, x.id), '[]') as list
        from (
          select br.id, br.brand_id, br.name_en, br.name_ar, bd.name_en as brand_en, bd.name_ar as brand_ar, coalesce(sum(b.subtotal), 0) as sales, count(b.id) as bills
          from authz.report_times(v_branches, v_from, v_to, 'infinity') t
          join public.branches br on br.id = t.branch_id join public.brands bd on bd.id = br.brand_id
          left join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > v_from - 1 and b.closed_at < v_to + 3 and b.status = 'paid' and b.currency = c.currency
          where br.currency = c.currency or b.id is not null
          group by br.id, bd.id
          having br.archived_at is null or count(b.id) > 0) x) pl
      cross join lateral (
        select coalesce(jsonb_agg(jsonb_build_object('product_id', x.product_id, 'name_en', x.name_en, 'name_ar', x.name_ar, 'quantity', x.quantity, 'sales', x.sales)
                                  order by x.sales desc, x.product_id), '[]') as list
        from (
          select oi.product_id, pr.name_en, pr.name_ar, sum(bi.quantity) as quantity, sum(bi.net) as sales
          from authz.report_times(v_branches, v_from, v_to, 'infinity') t
          join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > v_from - 1 and b.closed_at < v_to + 3 and b.status = 'paid' and b.currency = c.currency
          join public.bill_items bi on bi.bill_id = b.id
          join public.order_items oi on oi.id = bi.order_item_id
          join public.products pr on pr.id = oi.product_id
          group by oi.product_id, pr.id) x) di),
    -- Orders, without those that were cancelled completely or never paid for.
    'orders', (
      with o as (
        select o.source, extract(hour from o.created_at at time zone t.time_zone)::int as hour
        from authz.report_times(v_branches, v_from, v_to, 'infinity') t
        join public.orders o on o.branch_id = t.branch_id and o.business_date between v_from and v_to
        where (o.source <> 'pager' or o.paid_at is not null)
          and exists (select 1 from public.order_items i where i.order_id = o.id and i.status <> 'cancelled')
      )
      select jsonb_build_object(
        'count', (select count(*) from o),
        'sources', (select coalesce(jsonb_object_agg(s.source, s.n), '{}') from (select source, count(*) as n from o group by 1) s),
        'hours', (select coalesce(jsonb_object_agg(h.hour, h.n), '{}') from (select hour, count(*) as n from o group by 1) h))),
    'kitchen_minutes', authz.report_kitchen(v_branches, v_from, v_to, 'infinity'),
    'kitchen_minutes_before', authz.report_kitchen(v_branches, v_from - v_shift, v_to - v_shift, v_until),
    'reviews', (
      select jsonb_build_object('count', count(r.id), 'average', round(avg(r.stars), 1),
        'open_cases', (select count(*) from public.review_cases c where c.branch_id = any (v_branches) and c.status <> 'closed'))
      from authz.report_times(v_branches, v_from, v_to, 'infinity') t
      join public.reviews r on r.branch_id = t.branch_id and r.created_at >= t.from_at and r.created_at < t.to_at and r.created_at > v_from - 1 and r.created_at < v_to + 3));
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Lists to download
-- -----------------------------------------------------------------------------
-- At most 2,000 rows at a time, oldest first. p_after: 'at' and 'id' of the
-- last row, to get the next ones. Times are the branch's own.
create function public.report_rows(
  p_list text, p_customer_id uuid, p_brand_id uuid, p_branch_id uuid, p_from date, p_to date, p_after jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  v_branches  uuid[];
  v_at        timestamptz := coalesce((p_after ->> 'at')::timestamptz, '-infinity');
  v_id        uuid := coalesce((p_after ->> 'id')::uuid, '00000000-0000-0000-0000-000000000000');
  v_max       constant int := 2000;
  v_rows      jsonb;
begin
  if p_list is null or p_list not in ('bills', 'payments', 'reviews') or p_from is null or p_to is null then
    raise exception 'Choose a list and its days' using errcode = 'invalid_parameter_value';
  end if;
  v_branches := authz.open_report(p_customer_id, p_brand_id, p_branch_id, p_from, p_to);

  if p_list = 'bills' then
    select jsonb_agg(to_jsonb(x) order by x.at, x.id) into v_rows from (
      select b.id, b.closed_at as at, to_char(b.closed_at at time zone t.time_zone, 'YYYY-MM-DD HH24:MI') as local_time, authz.business_date(t.time_zone, b.closed_at) as day,
             b.branch_id, b.bill_no, (select dt.name from public.table_sessions s join public.dining_tables dt on dt.id = s.table_id where s.id = b.table_session_id) as table_name,
             b.status, b.currency, b.subtotal as sales, b.discount, b.service_charge, b.tax, b.total,
             coalesce((select sum(p.amount) from public.payments p where p.bill_id = b.id and p.status = 'succeeded'), 0) as paid,
             coalesce((select sum(r.amount) from public.refunds r where r.bill_id = b.id), 0) as refunded,
             (select d.number from public.tax_documents d where d.bill_id = b.id and d.kind = 'invoice' and d.mode = 'live' and d.status = 'accepted') as tax_invoice,
             b.close_reason
      from authz.report_times(v_branches, p_from, p_to, 'infinity') t
      join public.bills b on b.branch_id = t.branch_id and b.closed_at >= t.from_at and b.closed_at < t.to_at and b.closed_at > p_from - 1 and b.closed_at < p_to + 3
      where b.status in ('paid', 'uncollected') and (b.closed_at, b.id) > (v_at, v_id)
      order by b.closed_at, b.id limit v_max) x;
  elsif p_list = 'payments' then
    select jsonb_agg(to_jsonb(x) order by x.at, x.id) into v_rows from (
      select m.id, m.created_at as at, to_char(m.created_at at time zone t.time_zone, 'YYYY-MM-DD HH24:MI') as local_time, authz.business_date(t.time_zone, m.created_at) as day,
             m.branch_id, b.bill_no, m.kind, m.method, b.currency, m.amount, m.rounding, m.tip, m.reference,
             u.name_en as staff_en, u.name_ar as staff_ar, u.email as staff_email, m.reason
      from authz.report_times(v_branches, p_from, p_to, 'infinity') t
      cross join lateral (
        select p.id, p.created_at, p.branch_id, p.bill_id, 'payment' as kind, p.method, p.amount, p.rounding, p.tip, p.reference, p.created_by, null as reason
        from public.payments p where p.branch_id = t.branch_id and p.status = 'succeeded' and p.created_at >= t.from_at and p.created_at < t.to_at and p.created_at > p_from - 1 and p.created_at < p_to + 3
        union all
        -- Money given back is below zero, so that the column can be added up.
        select r.id, r.created_at, r.branch_id, r.bill_id, 'refund', r.method, -r.amount, -r.rounding, -r.tip, r.reference, r.created_by, r.reason
        from public.refunds r where r.branch_id = t.branch_id and r.created_at >= t.from_at and r.created_at < t.to_at and r.created_at > p_from - 1 and r.created_at < p_to + 3) m
      join public.bills b on b.id = m.bill_id
      left join public.user_profiles u on u.id = m.created_by
      where (m.created_at, m.id) > (v_at, v_id)
      order by m.created_at, m.id limit v_max) x;
  else
    select jsonb_agg(to_jsonb(x) order by x.at, x.id) into v_rows from (
      select r.id, r.created_at as at, to_char(r.created_at at time zone t.time_zone, 'YYYY-MM-DD HH24:MI') as local_time, authz.business_date(t.time_zone, r.created_at) as day,
             r.branch_id, b.bill_no, r.stars, r.topics, r.comment, r.guest_session_id is null as from_receipt, c.status as case_status
      from authz.report_times(v_branches, p_from, p_to, 'infinity') t
      join public.reviews r on r.branch_id = t.branch_id and r.created_at >= t.from_at and r.created_at < t.to_at and r.created_at > p_from - 1 and r.created_at < p_to + 3
      join public.bills b on b.id = r.bill_id
      left join public.review_cases c on c.review_id = r.id
      where (r.created_at, r.id) > (v_at, v_id)
      order by r.created_at, r.id limit v_max) x;
  end if;
  return jsonb_build_object(
    'rows', coalesce(v_rows, '[]'), 'more', coalesce(jsonb_array_length(v_rows), 0) = v_max,
    'places', (select jsonb_object_agg(b.id, jsonb_build_object('name_en', b.name_en, 'name_ar', b.name_ar, 'brand_name_en', br.name_en, 'brand_name_ar', br.name_ar))
               from public.branches b join public.brands br on br.id = b.brand_id where b.id = any (v_branches)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.open_report(uuid, uuid, uuid, date, date),
  authz.report_times(uuid[], date, date, timestamptz),
  authz.report_money(uuid[], date, date, timestamptz),
  authz.report_kitchen(uuid[], date, date, timestamptz)
  from public, anon, authenticated;
revoke all on function
  public.business_report(uuid, uuid, uuid, date, date),
  public.report_rows(text, uuid, uuid, uuid, date, date, jsonb)
  from public, anon;
grant execute on function
  public.business_report(uuid, uuid, uuid, date, date),
  public.report_rows(text, uuid, uuid, uuid, date, date, jsonb)
  to authenticated;
