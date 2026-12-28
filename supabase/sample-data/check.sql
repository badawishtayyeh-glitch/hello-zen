-- Checks the sample data after load.sql. Changes nothing. Every line must say "ok".
create or replace function pg_temp.sample_broken_links() returns bigint language plpgsql as $$
declare
  c        record;
  n        bigint;
  v_all    bigint := 0;
begin
  -- load.sql writes some rows with the link checks off, so check every link here.
  for c in
    select k.conname, k.conrelid::regclass as child, k.confrelid::regclass as parent,
           string_agg(format('p.%I = x.%I', pa.attname, ca.attname), ' and ') as same,
           string_agg(format('x.%I is not null', ca.attname), ' and ') as filled
    from pg_constraint k cross join lateral unnest(k.conkey, k.confkey) as u (ck, pk)
    join pg_attribute ca on ca.attrelid = k.conrelid and ca.attnum = u.ck
    join pg_attribute pa on pa.attrelid = k.confrelid and pa.attnum = u.pk
    where k.contype = 'f' and k.connamespace = 'public'::regnamespace group by 1, 2, 3
  loop
    execute format('select count(*) from %s x where %s and not exists (select 1 from %s p where %s)', c.child, c.filled, c.parent, c.same) into n;
    if n > 0 then
      raise warning '% broken links: %', n, c.conname;
    end if;
    v_all := v_all + n;
  end loop;
  return v_all;
end $$;

with b as (select * from public.branches where customer_id in (select md5('hello-zen-sample:customer:' || k)::uuid from unnest('{qamar,sahel,zaman}'::text[]) k)),
checks (what, wrong) as (
  select 'every link points to an existing row', pg_temp.sample_broken_links()
  union all select 'at least 500 paid bills', (select case when count(*) >= 500 then 0 else 1 end from public.bills where status = 'paid' and branch_id in (select id from b))
  union all select 'paid bills are paid in full', (select count(*) from public.bills x where x.status = 'paid' and x.branch_id in (select id from b)
    and x.total is distinct from (select sum(p.amount) from public.payments p where p.bill_id = x.id and p.status = 'succeeded'))
  union all select 'bills add up to their dishes', (select count(*) from public.bills x where x.status in ('paid', 'uncollected') and x.branch_id in (select id from b)
    and x.total is distinct from (select sum(i.total) from public.bill_items i where i.bill_id = x.id))
  union all select 'service charge and tax follow the Jordan rule', (select count(*) from public.bill_items i where i.branch_id in (select id from b)
    and (abs(i.service_charge - i.net * i.service_percent / 100) > 0.0011 or abs(i.tax - (i.net + i.service_charge) * i.tax_percent / 100) > 0.0011))
  union all select 'closed drawers expect the right cash', (select count(*) from public.cash_sessions s where s.branch_id in (select id from b) and s.closed_at is not null and s.expected <> authz.cash_expected(s.id))
  union all select 'cash was taken while the drawer was open', (select count(*) from public.payments p join public.cash_sessions s on s.id = p.cash_session_id
    where p.branch_id in (select id from b) and (p.created_at < s.opened_at or p.created_at > s.closed_at))
  union all select 'bills belong to the day they were paid', (select count(*) from public.bills x join b on b.id = x.branch_id where x.business_date <> authz.business_date(b.time_zone, x.closed_at))
  union all select 'bill numbers follow the time', (select count(*) from (select closed_at, lag(closed_at) over (partition by branch_id order by bill_no) as before
    from public.bills where closed_at is not null and branch_id in (select id from b)) x where x.closed_at < x.before)
  union all select 'nothing happens before its order', (select count(*) from public.orders o join public.bill_orders y on y.order_id = o.id join public.bills x on x.id = y.bill_id
    where o.branch_id in (select id from b) and (x.closed_at < o.created_at or exists (select 1 from public.reviews r where r.bill_id = x.id and r.created_at < x.closed_at)))
  union all select 'dishes are served before the table is freed', (select count(*) from public.order_items i join public.orders o on o.id = i.order_id join public.table_sessions s on s.id = o.table_session_id
    where i.branch_id in (select id from b) and i.status_changed_at > s.closed_at)
  union all select 'nothing is in the future', (select (select count(*) from public.bills where closed_at > now() and branch_id in (select id from b)) + (select count(*) from public.order_events where created_at > now() and branch_id in (select id from b))
    + (select count(*) from public.reviews where created_at > now() and branch_id in (select id from b)) + (select count(*) from public.audit_log where occurred_at > now()) + (select count(*) from public.cash_sessions where greatest(opened_at, closed_at) > now()))
  union all select 'every low rating has a case', (select count(*) from public.reviews r where r.branch_id in (select id from b)
    and (r.stars <= coalesce((select s.case_up_to_stars from public.review_settings s where s.brand_id = r.brand_id), 2)) <> exists (select 1 from public.review_cases c where c.review_id = r.id))
)
select what, case when wrong = 0 then 'ok' else 'WRONG: ' || coalesce(wrong::text, '?') end as result from checks;
