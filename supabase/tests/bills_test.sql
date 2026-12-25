-- Tests for migration 20261225120000_bills_splitting_and_discounts.sql
-- Checks what a bill contains, its amounts, splitting, discount limits and what
-- each person can never do (docs/phase-5/bills-and-payments-spec.md).
-- Any failure stops the run with "FAIL: ...".
\set ON_ERROR_STOP on
set client_min_messages = warning;
\o /dev/null

-- ---------------------------------------------------------------------------
-- Test helpers (throwaway database only)
-- ---------------------------------------------------------------------------
create function public.t_eq(actual bigint, expected bigint, label text) returns void
language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception 'FAIL: % (expected %, got %)', label, expected, actual;
  end if;
  raise notice 'PASS: %', label;
end $$;

create function public.t_text(actual text, expected text, label text) returns void
language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception 'FAIL: % (expected %, got %)', label, expected, actual;
  end if;
  raise notice 'PASS: %', label;
end $$;

-- Run a statement that must fail with the given error code.
--   42501 = not allowed (permission / access rule)
--   23514 = broken rule (check),  23503 = broken link (foreign key)
--   23505 = duplicate
create function public.t_fails(stmt text, code text, label text) returns void
language plpgsql as $$
begin
  begin
    execute stmt;
  exception when others then
    if sqlstate <> code then
      raise exception 'FAIL: % (expected error %, got %: %)', label, code, sqlstate, sqlerrm;
    end if;
    raise notice 'PASS: %', label;
    return;
  end;
  raise exception 'FAIL: % (statement succeeded but should have failed)', label;
end $$;

-- Run an INSERT/UPDATE/DELETE and return how many rows it touched.
create function public.t_rows(stmt text) returns bigint
language plpgsql as $$
declare n bigint;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n;
end $$;

grant execute on function public.t_eq(bigint, bigint, text), public.t_text(text, text, text),
  public.t_fails(text, text, text), public.t_rows(text) to authenticated, anon;

create function public.t_login(uid text, aal text default 'aal1') returns void
language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', uid, 'role', 'authenticated', 'aal', aal)::text, false);
$$;
grant execute on function public.t_login(text, text) to authenticated, anon;

-- Everything on a table is put on a bill and closed as not collected (test-only).
create function public.t_settle(s uuid) returns void language plpgsql security definer as $$
declare v_claims text := current_setting('request.jwt.claims', true); v_bill uuid;
begin
  perform public.t_login('00000000-0000-0000-0000-000000000001');
  for v_bill in select id from public.bills where table_session_id = s and status in ('open', 'paying') loop
    perform public.close_uncollected_bill(v_bill, 'Test');
  end loop;
  if jsonb_array_length(public.table_bills(s) -> 'unbilled_order_ids') > 0 then
    perform public.close_uncollected_bill((public.make_table_bill(s) ->> 'id')::uuid, 'Test');
  end if;
  perform set_config('request.jwt.claims', v_claims, false);
end $$;
grant execute on function public.t_settle(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Test data
-- Customer A: "A Burgers" (branches A1, A2) and "A Cafe" (A3). Customer B: B1.
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner.a@test'),
  ('00000000-0000-0000-0000-000000000002', 'admin.a@test'),
  ('00000000-0000-0000-0000-000000000009', 'super@hellozen'),
  ('00000000-0000-0000-0000-000000000003', 'groupmgr.a@test'),
  ('00000000-0000-0000-0000-000000000004', 'brandmgr.burgers@test'),
  ('00000000-0000-0000-0000-000000000005', 'branchmgr.a1@test'),
  ('00000000-0000-0000-0000-000000000007', 'owner.b@test'),
  ('00000000-0000-0000-0000-000000000013', 'waiter.a1@test'),
  ('00000000-0000-0000-0000-000000000012', 'cashier.a3@test');

insert into customers (id, name_en) values
  ('a0000000-0000-0000-0000-000000000000', 'Customer A'),
  ('b0000000-0000-0000-0000-000000000000', 'Customer B');
insert into brands (id, customer_id, name_en) values
  ('a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A Burgers'),
  ('a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'A Cafe'),
  ('b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'B Grill');
insert into branches (id, brand_id, customer_id, name_en) values
  ('a3000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A1'),
  ('a3000000-0000-0000-0000-000000000002', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A2'),
  ('a3000000-0000-0000-0000-000000000003', 'a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'A3'),
  ('b3000000-0000-0000-0000-000000000001', 'b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'B1');

insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at) values
  ('00000000-0000-0000-0000-000000000001', 'customer_owner',         'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000002', 'customer_admin',         'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000009', 'platform_super_admin',   'platform', null, null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000003', 'customer_group_manager', 'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000004', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000005', 'branch_manager',         'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000012', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000003', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000013', 'waiter',                 'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day');

insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000014', 'kitchen.a1@test');
insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at) values
  ('00000000-0000-0000-0000-000000000014', 'kitchen_staff', 'branch', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day');
insert into menu_categories (id, customer_id, brand_id, name_en, sort_order) values
  ('a4000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Burgers', 0),
  ('a4000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Drinks', 1);
insert into products (id, customer_id, brand_id, category_id, name_en, name_ar, price) values
  ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Burger', 'برغر', 5.000),
  ('a5000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000002', 'Coffee', 'قهوة', 2.250),
  ('a5000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000002', 'Tea', 'شاي', 1.000),
  ('a5000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Platter', 'طبق', 10.000);
insert into option_groups (id, customer_id, brand_id, name_en, min_choices, max_choices) values
  ('a6000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Size', 1, 1), ('a6000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Extras', 0, 2);
insert into options (id, customer_id, brand_id, option_group_id, name_en, price, sort_order) values
  ('a8000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 'Regular', 0, 0), ('a8000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 'Large', 1.500, 1),
  ('a8000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000002', 'Cheese', 0.500, 0), ('a8000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000002', 'Egg', 0.750, 1), ('a8000000-0000-0000-0000-000000000005', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000002', 'Bacon', 0.900, 2);
insert into product_option_groups (customer_id, brand_id, product_id, option_group_id, sort_order) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 0), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000002', 1);
insert into menus (id, customer_id, brand_id, name_en, active_days, starts_at, ends_at) values
  ('a7000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'All day', '{1,2,3,4,5,6,7}', null, null),
  -- Active only at a time that is never now.
  ('a7000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Another time', '{1,2,3,4,5,6,7}',
   ((now() at time zone 'Asia/Amman') + interval '6 hours')::time(0), ((now() at time zone 'Asia/Amman') + interval '8 hours')::time(0));
insert into menu_items (customer_id, brand_id, menu_id, product_id) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a7000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a7000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002'), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a7000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000004'), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a7000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000003');
insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values
  ('d1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Hall'),
  ('d1000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'Hall');
insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats, is_in_use) values
  ('d2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'T1', 4, true),
  ('d2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'T2', 4, true),
  ('d2000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'T3', 4, false),
  ('d2000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000002', 'T1', 4, true);
insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values
  ('d3000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Bar');
insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000002');
-- An approved branch price at A2 only: the burger costs 6.000 there.
insert into price_requests (id, customer_id, brand_id, branch_id, product_id, requested_price, brand_price, current_price, change_percent, starts_on, reason, status, requested_by)
  select 'e1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', 6.000, 5.000, 5.000, 20, current_date - 2, 'Test', 'approved', '00000000-0000-0000-0000-000000000005';
insert into branch_price_overrides (customer_id, brand_id, branch_id, product_id, price, starts_on, price_request_id) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', 6.000, current_date - 2, 'e1000000-0000-0000-0000-000000000001');

-- Results are kept here between steps (test-only).
create table public.t_ids (name text primary key, id uuid);
grant select, insert, update on public.t_ids to authenticated;
create function public.t_keep(name text, id text) returns text language sql as $$
  insert into public.t_ids values (name, id::uuid) on conflict (name) do update set id = excluded.id returning 'kept';
$$;
create function public.t_id(name text) returns uuid language sql stable as $$
  select id from public.t_ids where t_ids.name = t_id.name;
$$;

-- Codes and keys are kept here between steps (test-only).
create table public.t_texts (name text primary key, value text);
grant select, insert, update on public.t_texts to authenticated, anon;
create function public.t_keep_text(name text, value text) returns text language sql as $$
  insert into public.t_texts values (name, value) on conflict (name) do update set value = excluded.value returning 'kept';
$$;
create function public.t_text_of(name text) returns text language sql stable as $$
  select value from public.t_texts where t_texts.name = t_text_of.name;
$$;
grant select on public.t_ids to anon;
insert into public.t_ids select 'station_a2', id from kitchen_stations
  where branch_id = 'a3000000-0000-0000-0000-000000000002' and is_main;

-- A cashier of this branch.
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000015', 'cashier@bills.test');
insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at)
values ('00000000-0000-0000-0000-000000000015', 'cashier', 'branch', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day');
set client_min_messages = notice;

reset role;
-- brandmgr
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((publish_menu('a7000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$menu published$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16) is not null)::text, 'true', $l$rates are set$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((set_opening_hours('a3000000-0000-0000-0000-000000000001', (select jsonb_agg(jsonb_build_object('weekday', d, 'opens_at', '00:00', 'closes_at', '00:00')) from generate_series(1, 7) d)))::text, '', $l$open all day$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('a', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id');
select t_keep('b', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":3}]', gen_random_uuid(), null) ->> 'order_id');
select t_keep('platter', i.id::text) from order_items i join order_batches bt on bt.id = i.batch_id where i.order_id = t_id('a') and i.product_id = 'a5000000-0000-0000-0000-000000000004' and bt.batch_no = 1;
select t_keep('coffee', i.id::text) from order_items i join order_batches bt on bt.id = i.batch_id where i.order_id = t_id('b') and i.product_id = 'a5000000-0000-0000-0000-000000000002' and bt.batch_no = 1;
select t_keep('s1', table_session_id::text) from orders where id = t_id('a');
select t_text((table_bills(t_id('s1')) -> 'bills')::text, '[]', $l$no bill at first$l$);
select t_eq((select jsonb_array_length(table_bills(t_id('s1')) -> 'unbilled_order_ids')), 2, $l$both orders wait for a bill$l$);
select t_fails($q$select make_table_bill(t_id('s1'), array[gen_random_uuid()])$q$, 'P0002', $l$an unknown order cannot be billed$l$);
select t_fails($q$select make_table_bill(t_id('s1'), '{}')$q$, '22023', $l$a bill needs an order$l$);
select t_keep('w', make_table_bill(t_id('s1')) ->> 'id');
select t_text((bill_details(t_id('w')) ->> 'total')::text, '21.373', $l$the bill is the sum of what the guests saw$l$);
select t_eq((select jsonb_array_length(bill_details(t_id('w')) -> 'lines')), 2, $l$with both dishes$l$);
select t_text(((bill_details(t_id('w')) #>> '{lines,0,total}') || ' ' || (bill_details(t_id('w')) #>> '{lines,1,total}'))::text, '12.760 8.613', $l$each dish carries its own service and tax$l$);
select t_text((make_table_bill(t_id('s1')) ->> 'id' = t_id('w')::text)::text, 'true', $l$asking twice gives the same bill$l$);
select t_text((bill_details(t_id('w')) ->> 'bill_no' is null)::text, 'true', $l$an open bill has no number yet$l$);
select t_fails($q$select free_table(t_id('s1'), true)$q$, '23514', $l$a table with an open bill cannot be freed$l$);
select t_keep('a2', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), t_id('a')) ->> 'order_id');
select t_text((bill_details(t_id('w')) ->> 'total')::text, '24.244', $l$a later dish joins the open bill$l$);
select t_keep('coffee2', i.id::text) from order_items i join order_batches bt on bt.id = i.batch_id where i.order_id = t_id('a') and i.product_id = 'a5000000-0000-0000-0000-000000000002' and bt.batch_no = 2;
select cancel_order_items(array[t_id('coffee2')], 'Changed mind');
select t_text((bill_details(t_id('w')) ->> 'total')::text, '21.373', $l$a cancelled dish leaves it$l$);
select t_keep('own', make_table_bill(t_id('s1'), array[t_id('b')]) ->> 'id');
select t_text((bill_details(t_id('own')) ->> 'total' || ' ' || (bill_details(t_id('w')) ->> 'total'))::text, '8.613 12.760', $l$an order can have its own bill, and leaves the table's bill$l$);
select t_fails($q$select make_table_bill(t_id('s1'), array[t_id('b')])$q$, '23514', $l$an order is on one open bill only$l$);
select change_bill_orders(t_id('own'), array[t_id('a'), t_id('b')]);
select t_text((bill_details(t_id('own')) ->> 'total' || ' ' || (bill_details(t_id('w')) ->> 'total'))::text, '21.373 0', $l$orders can be joined on one bill$l$);
select t_eq((select count(distinct l ->> 'order_no') from jsonb_array_elements(bill_details(t_id('own')) -> 'lines') l), 2, $l$and keep their own numbers$l$);
select t_fails($q$select change_bill_orders(t_id('w'), array[t_id('a')])$q$, '22023', $l$the orders of a whole-table bill are not chosen$l$);
select cancel_bill(t_id('own')); select cancel_bill(t_id('own'));
select t_text((bill_details(t_id('w')) ->> 'total')::text, '21.373', $l$taking a bill apart frees its orders$l$);
select t_fails($q$select change_bill_orders(t_id('own'), array[t_id('a')])$q$, '23514', $l$a cancelled bill cannot be changed$l$);
select t_text((split_bill(t_id('w'), '{"way":"equal","people":3}') ->> 'shares')::text, '[7.124, 7.124, 7.125]', $l$three equal shares add up$l$);
select t_text((split_bill(t_id('w'), '{"way":"percent","percents":[40,60]}') ->> 'shares')::text, '[8.549, 12.824]', $l$percentages add up$l$);
select t_text((split_bill(t_id('w'), '{"way":"percent","percents":[40]}') ->> 'rest')::text, '12.824', $l$the rest stays open$l$);
select t_keep_text('two', jsonb_build_object('way','items','shares',jsonb_build_array(jsonb_build_array(jsonb_build_object('order_item_id',t_id('coffee'),'quantity',2)), jsonb_build_array(jsonb_build_object('order_item_id',t_id('coffee'),'quantity',1),jsonb_build_object('order_item_id',t_id('platter'),'quantity',1))))::text);
select t_text((split_bill(t_id('w'), t_text_of('two')::jsonb) ->> 'shares')::text, '[5.742, 15.631]', $l$by dish and by quantity$l$);
select t_text((split_bill(t_id('w'), t_text_of('two')::jsonb) ->> 'rest')::text, '0.000', $l$nothing is lost$l$);
select t_fails($q$select split_bill(t_id('w'), replace(t_text_of('two'), '"quantity": 2', '"quantity": 3')::jsonb)$q$, '23514', $l$a dish cannot be shared out twice$l$);
select t_fails($q$select split_bill(t_id('w'), '{"way":"equal","people":0}')$q$, '22023', $l$splitting refuses nobody$l$);
select t_fails($q$select split_bill(t_id('w'), '{"way":"percent","percents":[60,50]}')$q$, '22023', $l$splitting refuses more than 100%$l$);
select t_fails($q$select split_bill(t_id('w'), '{"way":"items","shares":[[]]}')$q$, '22023', $l$splitting refuses an empty share$l$);
select t_fails($q$select split_bill(t_id('w'), '{"way":"magic"}')$q$, '22023', $l$splitting refuses an unknown way$l$);
select t_fails($q$select split_bill(t_id('w'), '{}')$q$, '22023', $l$splitting refuses no way$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 5, 'Friend')$q$, '42501', $l$a waiter gives no discount$l$);
select t_fails($q$select close_uncollected_bill(t_id('w'), 'Left')$q$, '42501', $l$or writes off a bill$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('w')) ->> 'discount_limit')::text, '10', $l$a cashier sees the limit$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 10.5, 'Friend')$q$, '42501', $l$a cashier cannot go above 10%$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'amount', 1.676, 'Friend')$q$, '42501', $l$not with an amount either$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'amount', 2, 'Free coffee', t_id('coffee'))$q$, '42501', $l$or on one dish$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 5, '  ')$q$, '22023', $l$a reason is needed$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', -5, 'x')$q$, '22023', $l$a discount is above zero$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'amount', 0.0001, 'x')$q$, '22023', $l$and a real amount$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 5, 'x', gen_random_uuid())$q$, 'P0002', $l$and for a dish on the bill$l$);
select t_text((give_bill_discount(t_id('w'), 'percent', 10, 'Regular guest') ->> 'total')::text, '19.236', $l$10% lowers price, service and tax$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 5, 'More', t_id('platter'))$q$, '42501', $l$two discounts cannot pass the limit together$l$);
select t_text(((select sum((l ->> 'net')::numeric) from jsonb_array_elements(bill_details(t_id('w')) -> 'lines') l))::text, '15.075', $l$the dishes add up to the discounted subtotal$l$);
select t_text((give_bill_discount(t_id('w'), 'amount', 1.675, 'Regular guest') ->> 'discount')::text, '1.675', $l$a new discount replaces the old one$l$);
select t_eq((select count(*) from bill_discounts where bill_id = t_id('w') and removed_at is null), 1, $l$only one counts$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select cancel_order_items(array[t_id('platter')], 'Not hungry');
select t_text((bill_details(t_id('w')) ->> 'discount')::text, '0.675', $l$an amount shrinks when dishes leave, and stays within the limit$l$);
select t_keep('c', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id');
select t_keep('platter2', i.id::text) from order_items i join order_batches bt on bt.id = i.batch_id where i.order_id = t_id('c') and i.product_id = 'a5000000-0000-0000-0000-000000000004' and bt.batch_no = 1;

reset role;
-- manager
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((give_bill_discount(t_id('w'), 'percent', 25, 'Long wait') ->> 'discount')::text, '4.188', $l$a Branch Manager may give 25%$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 26, 'Long wait')$q$, '42501', $l$and no more$l$);
select remove_bill_discount(id) from bill_discounts where bill_id = t_id('w') and removed_at is null;
select t_text((bill_details(t_id('w')) ->> 'total')::text, '21.373', $l$a discount can be taken back$l$);
select t_fails($q$update bill_discounts set value = 1$q$, '42501', $l$but never edited$l$);

reset role;
-- brand
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((give_bill_discount(t_id('w'), 'percent', 100, 'Our mistake', t_id('platter2')) ->> 'total')::text, '8.613', $l$a Brand Manager can make a dish free$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'amount', 99, 'x')$q$, '22023', $l$a discount is never more than the price$l$);

reset role;
-- manager
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select set_billing_settings('a2000000-0000-0000-0000-000000000001', 50, 50, 0)$q$, 'P0002', $l$a Branch Manager cannot change the limits$l$);

reset role;
-- brand
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_fails($q$select set_billing_settings('a2000000-0000-0000-0000-000000000001', 50, 50, 0)$q$, '42501', $l$nor can a Brand Manager$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select set_billing_settings('a2000000-0000-0000-0000-000000000001', 30, 20, 0)$q$, '23514', $l$the manager limit is not below the cashier limit$l$);
select t_fails($q$select set_billing_settings('a2000000-0000-0000-0000-000000000001', 5, 20, 0.007)$q$, '23514', $l$rounding is one of the usual coins$l$);
select set_billing_settings('a2000000-0000-0000-0000-000000000001', 5, 20, 0.050);
select t_eq((select count(*) from audit_log where action = 'billing_settings.updated'), 1, $l$the change is in the history$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text(((bill_details(t_id('w')) ->> 'discount_limit') || ' ' || (bill_details(t_id('w')) ->> 'cash_rounding'))::text, '5 0.050', $l$the cashier gets the new settings$l$);

reset role;
-- manager
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select close_uncollected_bill(t_id('w'), '')$q$, '22023', $l$writing off needs a reason$l$);
select t_text((close_uncollected_bill(t_id('w'), 'Guests left') ->> 'status')::text, 'uncollected', $l$a manager closes an uncollected bill$l$);
select t_text(((select bill_no || ' ' || total || ' ' || discount from bills where id = t_id('w')))::text, '1 8.613 10.000', $l$with its number and amounts$l$);
select t_fails($q$select close_uncollected_bill(t_id('w'), 'Again')$q$, '23514', $l$only once$l$);
select t_fails($q$select give_bill_discount(t_id('w'), 'percent', 5, 'Late')$q$, '23514', $l$no discount afterwards$l$);
select t_fails($q$select cancel_order_items(array[t_id('platter2')], 'Late')$q$, '23514', $l$its dishes cannot be cancelled$l$);
select t_fails($q$select make_table_bill(t_id('s1'))$q$, '23514', $l$nothing is billed twice$l$);
reset role;
select t_eq((select count(*) from audit_log where action = 'bill.uncollected' and new_values ->> 'reason' = 'Guests left'), 1, $l$it is in the history$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('d', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), t_id('c')) ->> 'order_id');
select t_keep('late', make_table_bill(t_id('s1')) ->> 'id');
select t_text((bill_details(t_id('late')) ->> 'total')::text, '2.871', $l$a dish ordered later goes on a new bill$l$);
select cancel_bill(t_id('late')); select t_settle(t_id('s1')); select free_table(t_id('s1'), true);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('e', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id');
select t_keep('s2', table_session_id::text) from orders where id = t_id('e'); select t_keep('r', make_table_bill(t_id('s2')) ->> 'id');

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 0, 8);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('r')) ->> 'total')::text, '12.760', $l$a new tax rate does not change what was ordered$l$);
select t_keep('f', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id');
select t_text((bill_details(t_id('r')) ->> 'total')::text, '23.560', $l$dishes with old and new rates share one bill$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select bill_details(t_id('w'))$q$, 'P0002', $l$another restaurant finds no such bill$l$);
select t_fails($q$select split_bill(t_id('w'), '{"way":"equal","people":2}')$q$, 'P0002', $l$or splits it$l$);
select t_fails($q$select make_table_bill(t_id('s2'))$q$, 'P0002', $l$or bills its table$l$);
select t_fails($q$select table_bills(t_id('s2'))$q$, 'P0002', $l$or lists its bills$l$);
select t_fails($q$select cancel_bill(t_id('r'))$q$, 'P0002', $l$or cancels one$l$);
select t_eq((select (select count(*) from bills) + (select count(*) from bill_items) + (select count(*) from bill_discounts) + (select count(*) from billing_settings) + (select count(*) from bill_orders)), 0, $l$or reads one row$l$);

reset role;
-- cashierA3
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select bill_details(t_id('w'))$q$, 'P0002', $l$another branch finds no such bill$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_fails($q$select bill_details(t_id('w'))$q$, 'P0002', $l$the kitchen sees no bills$l$);
select t_eq((select count(*) from bills), 0, $l$not even in the table$l$);
select t_fails($q$select make_table_bill(t_id('s2'))$q$, '42501', $l$and makes none$l$);

reset role;
-- group
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('r')) ->> 'total')::text, '23.560', $l$a Group Manager sees bills$l$);
select t_fails($q$select cancel_bill(t_id('r'))$q$, '42501', $l$but changes none$l$);
select t_fails($q$insert into bills (customer_id) values (gen_random_uuid())$q$, '42501', $l$nobody writes the table directly$l$);
select t_fails($q$select last_no from bill_counters$q$, '42501', $l$the numbers are internal$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select bill_details(t_id('w'))$q$, '42501', $l$a visitor cannot call this$l$);
select t_fails($q$select 1 from bills$q$, '42501', $l$or read bills$l$);

reset role;
select t_fails($q$update bills set total = 1 where id = t_id('w')$q$, '42501', $l$not even the database owner changes a closed bill$l$);
select t_fails($q$delete from bills where id = t_id('w')$q$, '42501', $l$or deletes one$l$);
select t_fails($q$update bill_items set net = 0$q$, '42501', $l$or its dishes$l$);
select t_fails($q$delete from bill_orders where bill_id = t_id('w')$q$, '42501', $l$or its orders$l$);
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('r')) ->> 'total')::text, '23.560', $l$a suspended group still sees its bills$l$);
select t_fails($q$select cancel_bill(t_id('r'))$q$, '42501', $l$but cannot change them$l$);

reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

-- Rule 7 with 300 random bills: every part adds up to the last fils.
do $$
declare
  n int; k int; v_sum numeric; v_bad int := 0; bl public.bills; v_order uuid; v_batch uuid; s jsonb;
  o0 public.orders := (select o from public.orders o where id = t_id('e'));
  b0 public.order_batches := (select x from public.order_batches x where x.order_id = t_id('e'));
  i0 public.order_items := (select x from public.order_items x where x.order_id = t_id('e'));
begin
  perform setseed(0.42);
  for n in 1..300 loop
    o0.id := gen_random_uuid(); o0.order_no := 1000 + n; o0.guest_session_id := null;
    insert into public.orders select o0.*;
    for k in 1..(1 + floor(random() * 3))::int loop
      b0.id := gen_random_uuid(); b0.order_id := o0.id; b0.batch_no := k; b0.submission_id := gen_random_uuid();
      b0.service_percent := (array[0, 5, 10, 12.5])[1 + floor(random() * 4)]; b0.tax_percent := (array[0, 8, 16, 7.25])[1 + floor(random() * 4)];
      insert into public.order_batches select b0.*;
      for i in 1..(1 + floor(random() * 4))::int loop
        i0.id := gen_random_uuid(); i0.order_id := o0.id; i0.batch_id := b0.id; i0.line_no := i;
        i0.quantity := 1 + floor(random() * 7); i0.unit_price := round((random() * 9)::numeric, 3); i0.options_price := 0;
        i0.line_total := i0.quantity * i0.unit_price;
        insert into public.order_items select i0.*;
      end loop;
    end loop;
    insert into public.bills (customer_id, brand_id, branch_id, table_session_id, whole_table, currency)
    values (o0.customer_id, o0.brand_id, o0.branch_id, o0.table_session_id, false, 'JOD') returning * into bl;
    insert into public.bill_orders values (bl.id, o0.id, o0.customer_id, o0.brand_id, o0.branch_id);
    if random() < 0.6 then
      insert into public.bill_discounts (customer_id, brand_id, branch_id, bill_id, kind, value, reason)
      values (o0.customer_id, o0.brand_id, o0.branch_id, bl.id, (array['percent', 'amount'])[1 + floor(random() * 2)], round((random() * 40 + 0.001)::numeric, 3), 'x');
    end if;
    select sum(total) into v_sum from authz.bill_lines(bl);
    -- Without a discount: the sum of the batches' own totals.
    if not exists (select 1 from public.bill_discounts where bill_id = bl.id)
       and v_sum <> (select sum(l.subtotal + c.service_charge + c.tax) from (
                       select x.id, x.service_percent, x.tax_percent, sum(i.line_total) as subtotal from public.order_batches x
                       join public.order_items i on i.batch_id = x.id where x.order_id = o0.id group by x.id) l
                     cross join lateral public.calculate_charges(l.subtotal, l.service_percent, l.tax_percent, 3) c) then v_bad := v_bad + 1; end if;
    if exists (select 1 from authz.bill_lines(bl) where net < 0 or service_charge < 0 or tax < 0 or bill_discount < 0) then v_bad := v_bad + 1; end if;
    s := authz.split_bill(bl, jsonb_build_object('way', 'equal', 'people', 1 + floor(random() * 9)::int));
    if (select sum(x::numeric) from jsonb_array_elements_text(s -> 'shares') x) <> v_sum then v_bad := v_bad + 1; end if;
    s := authz.split_bill(bl, (select jsonb_build_object('way', 'items', 'shares', jsonb_agg(jsonb_build_array(jsonb_build_object('order_item_id', l.order_item_id, 'quantity', q)))) from authz.bill_lines(bl) l cross join unnest(array[1, l.quantity - 1]) q where q > 0));
    if (s ->> 'rest')::numeric <> 0 or exists (select 1 from jsonb_array_elements_text(s -> 'shares') x where x::numeric < 0) then v_bad := v_bad + 1; end if;
    if v_sum > 0 or true then
      bl := authz.fix_bill((select b from public.branches b where b.id = o0.branch_id), bl.id);
      if bl.total <> v_sum then v_bad := v_bad + 1; end if;
    end if;
  end loop;
  perform t_eq(v_bad, 0, '300 random bills and their shares add up exactly');
  perform t_eq((select max(bill_no) - count(*) from public.bills where bill_no is not null), 0, 'bill numbers have no gaps');
end $$;

\o
\echo ALL TESTS PASSED
