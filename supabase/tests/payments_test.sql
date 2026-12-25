-- Tests for migration 20261225130000_payments_cash_and_refunds.sql
-- Checks payments, tips, cash sessions, refunds, Pager bills and what each
-- person can never do (docs/phase-5/bills-and-payments-spec.md).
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
select t_keep('w', (make_table_bill(t_id('s1')) ->> 'id')::text);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 21.373, gen_random_uuid())$q$, '42501', $l$a waiter cannot take a payment$l$);
select t_fails($q$select open_cash_session('a3000000-0000-0000-0000-000000000001', 10)$q$, '42501', $l$nor open a cash session$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 21.373, gen_random_uuid())$q$, 'P0002', $l$the kitchen does not even see the bill$l$);

reset role;
-- group
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 21.373, gen_random_uuid())$q$, '42501', $l$a Group Manager cannot take a payment$l$);

reset role;
-- other
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 21.373, gen_random_uuid())$q$, 'P0002', $l$nor a cashier of another branch$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 21.373, gen_random_uuid())$q$, 'P0002', $l$nor Customer B$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((my_cash_session('a3000000-0000-0000-0000-000000000001') is null)::text, 'true', $l$no cash session at first$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"cash","amount":5}', 21.373, gen_random_uuid())$q$, '23514', $l$cash needs an open cash session$l$);
select t_text((bill_details(t_id('w')) ->> 'status')::text, 'open', $l$a refused payment leaves the bill open$l$);
select t_text((bill_details(t_id('w')) ->> 'bill_no' is null)::text, 'true', $l$and without a number$l$);
select t_fails($q$select open_cash_session('a3000000-0000-0000-0000-000000000001', -1)$q$, '22023', $l$a drawer cannot start below zero$l$);
select t_keep('cs', (open_cash_session('a3000000-0000-0000-0000-000000000001', 50) ->> 'id')::text);
select t_fails($q$select open_cash_session('a3000000-0000-0000-0000-000000000001', 50)$q$, '23514', $l$one open cash session per cashier$l$);
select t_text((my_cash_session('a3000000-0000-0000-0000-000000000001') ->> 'expected' is null)::text, 'true', $l$the cashier is not told what to expect$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"online","amount":5}', 21.373, gen_random_uuid())$q$, '22023', $l$staff cannot type an online payment$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":0}', 21.373, gen_random_uuid())$q$, '22023', $l$not zero$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":-5}', 21.373, gen_random_uuid())$q$, '22023', $l$not below zero$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5.0001}', 21.373, gen_random_uuid())$q$, '22023', $l$not a fraction of a fils$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":"NaN"}', 21.373, gen_random_uuid())$q$, '22023', $l$not a number that is none$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5,"tip":-1}', 21.373, gen_random_uuid())$q$, '22023', $l$no tip below zero$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5,"cash_given":9}', 21.373, gen_random_uuid())$q$, '22023', $l$a card has no change$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"cash","amount":5,"cash_given":4}', 21.373, gen_random_uuid())$q$, '22023', $l$the guest gave too little$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":21.374}', 21.373, gen_random_uuid())$q$, '23514', $l$never more than the bill$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":5}', 20, gen_random_uuid())$q$, '23514', $l$the cashier must see the current total$l$);
select take_payment(t_id('w'), '{"method":"card","amount":2.871,"tip":0.5,"reference":"slip 7"}'::jsonb || jsonb_build_object('items', jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1))), 21.373, gen_random_uuid());
select t_text((bill_details(t_id('w')) ->> 'status')::text, 'paying', $l$the first payment fixes the bill$l$);
select t_text((bill_details(t_id('w')) ->> 'bill_no')::text, '1', $l$and gives it its number$l$);
select t_text((bill_details(t_id('w')) ->> 'left')::text, '18.502', $l$the tip is not part of what is paid$l$);
select t_text((bill_details(t_id('w')) -> 'paid_items' ->> t_id('coffee')::text)::text, '1', $l$the dish is marked as paid$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":8.613}'::jsonb || jsonb_build_object('items', jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 3))), 21.373, gen_random_uuid())$q$, '23514', $l$a paid dish cannot be paid again$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":1}'::jsonb || jsonb_build_object('items', jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 2))), 21.373, gen_random_uuid())$q$, '23514', $l$the amount must fit the dishes$l$);
select t_text((split_bill(t_id('w'), '{"way":"equal","people":2}') -> 'shares')::text, '[9.251, 9.251]', $l$the rest can be split again$l$);
select t_fails($q$select cancel_order_items(array[t_id('platter')], 'x')$q$, '23514', $l$a dish on a bill being paid cannot be cancelled$l$);
select t_fails($q$select cancel_bill(t_id('w'))$q$, '23514', $l$a partly paid bill cannot be cancelled$l$);
select t_keep('sub', gen_random_uuid()::text);
select t_text((take_payment(t_id('w'), '{"method":"cash","amount":10,"tip":1.004,"cash_given":20}', 21.373, t_id('sub')) ->> 'left')::text, '8.502', $l$a cash payment$l$);
select t_text((take_payment(t_id('w'), '{"method":"cash","amount":10,"tip":1.004,"cash_given":20}', 21.373, t_id('sub')) ->> 'left')::text, '8.502', $l$the same press again records nothing new$l$);
select t_text((select (p ->> 'rounding') || ' ' || (p ->> 'change') from jsonb_array_elements(bill_details(t_id('w')) -> 'payments') p where p ->> 'method' = 'cash')::text, '-0.004 9.000', $l$cash is rounded to 0.010 and the change is right$l$);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('w'), '{"method":"cash","amount":10}', 21.373, t_id('sub'))$q$, '22023', $l$a submission id belongs to one person$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_keep('pcash', (select id from payments where submission_id = t_id('sub'))::text);
select t_fails($q$select undo_payment(t_id('pcash'), ' ')$q$, '22023', $l$undoing needs a reason$l$);
select t_text((undo_payment(t_id('pcash'), 'Wrong bill') ->> 'left')::text, '18.502', $l$a mistyped payment can be undone$l$);
select t_text((undo_payment(t_id('pcash'), 'Wrong bill') ->> 'left')::text, '18.502', $l$undoing twice changes nothing$l$);
select t_text((take_payment(t_id('w'), '{"method":"cliq","amount":18.502}', 21.373, gen_random_uuid()) ->> 'status')::text, 'paid', $l$paying the rest closes the bill$l$);
select t_fails($q$select take_payment(t_id('w'), '{"method":"card","amount":1}', 21.373, gen_random_uuid())$q$, '23514', $l$a paid bill takes no more money$l$);
select t_keep('pcard', (select id from payments where method = 'card')::text);
select t_fails($q$select undo_payment(t_id('pcard'), 'x')$q$, '23514', $l$a payment of a closed bill cannot be undone$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'card', 'Cold', gen_random_uuid(), 12.760, 0, null, null)$q$, '42501', $l$a cashier cannot refund$l$);
select t_fails($q$update payments set amount = 1$q$, '42501', $l$nobody edits payments directly$l$);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'card', 'Cold', gen_random_uuid(), 12.760, 0, null, null)$q$, '23514', $l$a card gives back only what it brought in$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cliq', 'Cold', gen_random_uuid(), 12, 0, null, null)$q$, '23514', $l$the amount must fit the dishes given back$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cliq', ' ', gen_random_uuid(), 12.760, 0, null, null)$q$, '22023', $l$a refund needs a reason$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 2)), 'cliq', 'Cold', gen_random_uuid(), 25.520, 0, null, null)$q$, '23514', $l$not more pieces than were sold$l$);
select t_fails($q$select refund_bill(t_id('w'), '[]', 'card', 'Cold', gen_random_uuid(), 0, 0.6, null, null)$q$, '23514', $l$not more than the tip$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)), 'cash', 'Cold', gen_random_uuid(), 2.871, 0, null, null)$q$, '23514', $l$a cash refund needs an open cash session$l$);
select t_keep('rsub', gen_random_uuid()::text);
select t_text((refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cliq', 'Cold', t_id('rsub'), 12.760, 0, null, null) ->> 'refunded')::text, '12.760', $l$a dish is refunded$l$);
select t_text((refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cliq', 'Cold', t_id('rsub'), 12.760, 0, null, null) ->> 'refunded')::text, '12.760', $l$the same press again gives back nothing more$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cliq', 'Cold', gen_random_uuid(), 12.760, 0, null, null)$q$, '23514', $l$a dish is refunded once$l$);
select t_text((select status from order_items where id = t_id('platter'))::text, 'cancelled', $l$a refunded dish that was not served is cancelled$l$);
select t_text((refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)), 'cash', 'Cold', gen_random_uuid(), 2.871, 0, null, t_id('cs')) ->> 'refunded')::text, '15.631', $l$cash can replace a card, from the drawer of the cashier$l$);
select t_text((select rounding from refunds where method = 'cash')::text, '-0.001', $l$and is rounded$l$);
select t_text((select status from order_items where id = t_id('coffee'))::text, 'sent', $l$a partly refunded dish is still made$l$);
select t_text((refund_bill(t_id('w'), '[]', 'card', 'Cold', gen_random_uuid(), 0, 0.5, null, null) ->> 'status')::text, 'paid', $l$a tip can be given back; the bill stays paid$l$);
select t_text((refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 2)), 'cliq', 'Cold', gen_random_uuid(), 5.742, 0, null, null) ->> 'refunded')::text, '21.373', $l$everything can be given back, to the last fils$l$);
select t_fails($q$select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)), 'cliq', 'Cold', gen_random_uuid(), 2.871, 0, null, null)$q$, '23514', $l$and then nothing more$l$);
select t_text((bill_details(t_id('w')) ->> 'total')::text, '21.373', $l$the bill itself never changed$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select add_cash_movement(t_id('cs'), 'in', 20, 'Change');
select t_fails($q$select add_cash_movement(t_id('cs'), 'out', 5, '')$q$, '22023', $l$a cash movement needs a reason$l$);
select add_cash_movement(t_id('cs'), 'out', 5.5, 'Ice');
select t_fails($q$select branch_cash_sessions('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$a cashier does not see all cash sessions$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq((select count(*) from cash_sessions), 0, $l$a waiter sees no cash session$l$);
select t_fails($q$select close_cash_session(t_id('cs'), 1)$q$, 'P0002', $l$and closes none$l$);

reset role;
-- group
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_text((branch_cash_sessions('a3000000-0000-0000-0000-000000000001') #>> '{0,expected}')::text, '61.630', $l$managers see what the drawer should hold$l$);
select t_fails($q$select close_cash_session(t_id('cs'), 1)$q$, 'P0002', $l$a Group Manager only looks$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_eq((select count(*) from payments) + (select count(*) from cash_sessions) + (select count(*) from refunds), 0, $l$Customer B sees no money of Customer A$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((select (c ->> 'expected') || ' ' || (c ->> 'difference') from close_cash_session(t_id('cs'), 61, 'Short') c)::text, '61.630 -0.630', $l$after counting, the difference is shown and kept$l$);
select t_fails($q$select close_cash_session(t_id('cs'), 61.63)$q$, '23514', $l$a count cannot be corrected afterwards$l$);
select t_text((my_cash_session('a3000000-0000-0000-0000-000000000001') is null)::text, 'true', $l$the session is closed$l$);
select t_keep('cs2', (open_cash_session('a3000000-0000-0000-0000-000000000001', 0) ->> 'id')::text);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((close_cash_session(t_id('cs2'), 0) ->> 'difference' = '0')::text, 'true', $l$a manager closes a forgotten session$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_keep('cs', (open_cash_session('a3000000-0000-0000-0000-000000000001', 0) ->> 'id')::text);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o3', (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id')::text);
select t_keep('i3', (select id from order_items where order_id = t_id('o3'))::text);
select t_keep('b3', (make_table_bill(t_id('s1')) ->> 'id')::text);
select t_text((bill_details(t_id('b3')) ->> 'total')::text, '12.760', $l$a new order after a paid bill goes on a new bill$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b3'), '{"method":"cash","amount":4}', 12.760, gen_random_uuid());
select t_keep('p3', (select id from payments where bill_id = t_id('b3'))::text);
select undo_payment(t_id('p3'), 'Dish was wrong');

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select cancel_bill(t_id('b3'))$q$, '42501', $l$a waiter cannot take a numbered bill apart$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select cancel_bill(t_id('b3'));
select t_text((bill_details(t_id('b3')) ->> 'status' || ' ' || (bill_details(t_id('b3')) ->> 'bill_no'))::text, 'cancelled 2', $l$a bill without payments can be taken apart and keeps its number$l$);
select cancel_order_items(array[t_id('i3')], 'Wrong');

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o4', (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":3}]', gen_random_uuid(), null) ->> 'order_id')::text);
select t_keep('i4', (select id from order_items where order_id = t_id('o4'))::text);
select t_keep('b4', (make_table_bill(t_id('s1')) ->> 'id')::text);
select t_text((bill_details(t_id('b4')) ->> 'total')::text, '8.613', $l$its dishes can be changed and billed again$l$);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b4'), '{"method":"card","amount":1}', 8.613, gen_random_uuid());
select t_text((split_bill(t_id('b4'), jsonb_build_object('way', 'items', 'shares', jsonb_build_array(jsonb_build_array(jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 1)), jsonb_build_array(jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 2))))) -> 'shares')::text, '[2.871, 4.742]', $l$whoever takes the last dishes pays exactly the rest$l$);
select t_fails($q$select take_payment(t_id('b4'), '{"method":"card","amount":5.742}'::jsonb || jsonb_build_object('items', jsonb_build_array(jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 2), jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 1))), 8.613, gen_random_uuid())$q$, '23514', $l$also when paying$l$);
select t_text((take_payment(t_id('b4'), '{"method":"card","amount":7.613}'::jsonb || jsonb_build_object('items', jsonb_build_array(jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 3))), 8.613, gen_random_uuid()) ->> 'status')::text, 'paid', $l$the last dishes close the bill$l$);
select free_table(t_id('s1'), true);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o5', (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid(), null) ->> 'order_id')::text);
select t_keep('s5', (select table_session_id from orders where id = t_id('o5'))::text);
select t_keep('b5', (make_table_bill(t_id('s5')) ->> 'id')::text);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select close_free_bill(t_id('b5'))$q$, '23514', $l$a bill with something to pay is not closed for free$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select give_bill_discount(t_id('b5'), 'percent', 100, 'Friend');

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((close_free_bill(t_id('b5')) ->> 'status')::text, 'paid', $l$a bill of zero closes without money$l$);

-- The Pager.

reset role;
insert into pager_counters (customer_id, brand_id, branch_id, name) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Bar');
select t_keep('c1', id::text) from pager_counters;

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select place_pager_order('a3000000-0000-0000-0000-000000000001', t_id('c1'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000011', 'Lina', 2.871);
select t_keep('g1', (select id from orders where source = 'pager' order by order_no desc limit 1)::text);
select place_pager_order('a3000000-0000-0000-0000-000000000001', t_id('c1'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000012', 'Lina', 2.871);
select t_keep('g2', (select id from orders where source = 'pager' order by order_no desc limit 1)::text);
select place_pager_order('a3000000-0000-0000-0000-000000000001', t_id('c1'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000013', 'Lina', 2.871);
select t_keep('g3', (select id from orders where source = 'pager' order by order_no desc limit 1)::text);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select pay_pager_order(t_id('g1'), '{"method":"card","amount":2.871}', 2.871, gen_random_uuid())$q$, '42501', $l$a waiter cannot take the money of a counter order$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select pay_pager_order(t_id('o4'), '{"method":"card","amount":2.871}', 2.871, gen_random_uuid())$q$, 'P0002', $l$a table order is not a counter order$l$);
select t_text((pay_pager_order(t_id('g1'), '{"method":"cash","amount":2.871}', 2.871, '5c000000-0000-0000-0000-000000000099') ->> 'status')::text, 'paid', $l$a counter order is paid in one tap$l$);
select t_text((pay_pager_order(t_id('g1'), '{"method":"cash","amount":2.871}', 2.871, '5c000000-0000-0000-0000-000000000099') ->> 'status')::text, 'paid', $l$pressing twice is harmless$l$);
select t_eq((select count(*) from payments where submission_id = '5c000000-0000-0000-0000-000000000099'), 1, $l$and records one payment$l$);
select t_text((select i.status || ' ' || o.paid_total from orders o join order_items i on i.order_id = o.id where o.id = t_id('g1'))::text, 'sent 2.871', $l$and goes to the kitchen$l$);
select t_keep('bg', (make_pager_bill(t_id('g2')) ->> 'id')::text);
select give_bill_discount(t_id('bg'), 'percent', 10, 'Regular');
select t_text((select status from order_items where order_id = t_id('g2'))::text, 'waiting_payment', $l$it still waits$l$);
select take_payment(t_id('bg'), '{"method":"card","amount":1}', (bill_details(t_id('bg')) ->> 'total')::numeric, gen_random_uuid());
select t_text((select status from order_items where order_id = t_id('g2'))::text, 'waiting_payment', $l$also when paid in part$l$);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select close_uncollected_bill(t_id('bg'), 'x')$q$, '23514', $l$an unpaid counter order is cancelled, not written off$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('bg'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('bg')) ->> 'left')::numeric), (bill_details(t_id('bg')) ->> 'total')::numeric, gen_random_uuid());
select t_text((select i.status || ' ' || (o.paid_total = (bill_details(t_id('bg')) ->> 'total')::numeric) from orders o join order_items i on i.order_id = o.id where o.id = t_id('g2'))::text, 'sent true', $l$the last part sends it, with the discounted total$l$);
select t_text((branch_bills('a3000000-0000-0000-0000-000000000001') -> 'bills' -> 0 ->> 'status')::text, 'paid', $l$the list of bills shows today's$l$);
select t_eq((select count(*) from jsonb_array_elements(branch_bills('a3000000-0000-0000-0000-000000000001') -> 'bills')), (select count(*) from bills where status <> 'cancelled'), $l$all of them$l$);
select t_text((select (x ->> 'total') || ' ' || (x ->> 'refunded') || ' ' || (x ->> 'table_name') from jsonb_array_elements(branch_bills('a3000000-0000-0000-0000-000000000001') -> 'bills') x where x ->> 'id' = t_id('w')::text)::text, '21.373 21.373 T1', $l$with total, refund and table$l$);
select t_eq(jsonb_array_length(branch_bills('a3000000-0000-0000-0000-000000000001', current_date - 9) -> 'bills'), 0, $l$another day has its own$l$);
select t_fails($q$select branch_day_money('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$a cashier does not see the money of the day$l$);
select t_fails($q$select quote_refund(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)))$q$, '23514', $l$nothing is left to refund$l$);

reset role;
-- other
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select branch_bills('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$another branch cannot list these bills$l$);
select t_fails($q$select quote_refund(t_id('w'), '[]')$q$, 'P0002', $l$or price a refund$l$);

reset role;
-- mgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((branch_day_money('a3000000-0000-0000-0000-000000000001') ->> 'tips')::numeric::int::text, '0', $l$tips of the day, after giving one back$l$);
select t_text((select (m ->> 'paid') || ' ' || (m ->> 'refunded') from jsonb_array_elements(branch_day_money('a3000000-0000-0000-0000-000000000001') -> 'methods') m where m ->> 'method' = 'cliq')::text, '18.502 18.502', $l$and the money by way of paying$l$);
select t_text((quote_refund(t_id('b4'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('i4'), 'quantity', 2))))::text, '5.742', $l$a refund is priced before it is made$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o6', (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), null) ->> 'order_id')::text);
select t_keep('s6', (select table_session_id from orders where id = t_id('o6'))::text);
select t_fails($q$select free_table(t_id('s6'), true)$q$, '23514', $l$a table with something on no bill cannot be freed$l$);
select t_keep('b6', (make_table_bill(t_id('s6')) ->> 'id')::text);
select t_fails($q$select free_table(t_id('s6'), true)$q$, '23514', $l$nor one with a bill to pay$l$);
select cancel_order_items(array(select id from order_items where order_id = t_id('o6')), 'Left');
select t_eq((select count(*) from jsonb_array_elements(branch_bills('a3000000-0000-0000-0000-000000000001') -> 'bills') x where x ->> 'id' = t_id('b6')::text), 0, $l$a bill with nothing on it is not listed$l$);
select free_table(t_id('s6'), true);
select t_text((select status from bills where id = t_id('b6'))::text, 'cancelled', $l$and disappears when the table is freed$l$);
select t_keep('o7', (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), null) ->> 'order_id')::text);

reset role;
update table_sessions set business_date = business_date - 1 where id = (select table_session_id from orders where id = t_id('o7'));
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(branch_bills('a3000000-0000-0000-0000-000000000001') -> 'unbilled'), 1, $l$a table forgotten yesterday is listed$l$);
select t_keep('b7', (make_table_bill((branch_bills('a3000000-0000-0000-0000-000000000001') #>> '{unbilled,0,session_id}')::uuid) ->> 'id')::text);
select t_eq(jsonb_array_length(branch_bills('a3000000-0000-0000-0000-000000000001') -> 'unbilled'), 0, $l$and can still be billed$l$);

reset role;
select t_fails($q$update payments set amount = 1$q$, '42501', $l$not even the server changes a payment$l$);
select t_fails($q$delete from refunds$q$, '42501', $l$or deletes a refund$l$);
select t_fails($q$update cash_sessions set counted = 1 where closed_at is not null$q$, '42501', $l$or a finished count$l$);
select t_eq((select count(distinct action) from audit_log where action in ('payment.taken', 'payment.undone', 'refund.made', 'cash_session.opened', 'cash_session.closed', 'cash_session.money_in', 'cash_session.money_out', 'bill.cancelled')), 8, $l$everything is in the history$l$);
select t_eq((select count(*) from bills b where b.status = 'paid' and b.total <> authz.bill_paid(b.id)), 0, $l$every paid bill was paid exactly$l$);
set role anon;
select t_fails($q$select take_payment(gen_random_uuid(), '{}', 1, gen_random_uuid())$q$, '42501', $l$a guest cannot call these$l$);
select t_fails($q$select 1 from payments$q$, '42501', $l$or read payments$l$);
reset role;

-- Random bills paid in random pieces, then given back piece by piece.
reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
do $$
declare
  v_order uuid; v_session uuid; v_bill uuid; j jsonb; r record; v_way text; v_left numeric; v_amount numeric; v_bad int := 0; v_share jsonb;
begin
  perform open_cash_session('a3000000-0000-0000-0000-000000000001', 0);
  for n in 1..60 loop
    v_order := (place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002',
      jsonb_build_array(
        jsonb_build_object('menu_id', 'a7000000-0000-0000-0000-000000000001', 'product_id', 'a5000000-0000-0000-0000-000000000002', 'quantity', 1 + floor(random() * 5)::int),
        jsonb_build_object('menu_id', 'a7000000-0000-0000-0000-000000000001', 'product_id', 'a5000000-0000-0000-0000-000000000004', 'quantity', 1 + floor(random() * 3)::int)),
      gen_random_uuid(), null) ->> 'order_id')::uuid;
    select table_session_id into v_session from public.orders where id = v_order;
    v_bill := (make_table_bill(v_session, array[v_order]) ->> 'id')::uuid;
    if random() < 0.5 then
      perform give_bill_discount(v_bill, 'percent', round((random() * 60 + 1)::numeric, 1), 'x');
    end if;
    j := bill_details(v_bill);
    while j ->> 'status' in ('open', 'paying') loop
      v_left := coalesce((j ->> 'left')::numeric, (j ->> 'total')::numeric);
      select (l ->> 'order_item_id')::uuid as id into r from jsonb_array_elements(j -> 'lines') l
      where (l ->> 'quantity')::int > coalesce((j -> 'paid_items' ->> (l ->> 'order_item_id'))::int, 0) order by random() limit 1;
      v_share := null;
      if random() < 0.7 and r.id is not null then
        v_share := jsonb_build_array(jsonb_build_object('order_item_id', r.id, 'quantity', 1));
        v_amount := (split_bill(v_bill, jsonb_build_object('way', 'items', 'shares', jsonb_build_array(v_share))) -> 'shares' ->> 0)::numeric;
      else
        v_amount := least(v_left, round((random() * 6 + 0.001)::numeric, 3));
      end if;
      if v_amount <= 0 then v_bad := v_bad + 1; exit; end if;
      j := take_payment(v_bill, jsonb_build_object('method', (array['cash', 'card', 'cliq'])[1 + floor(random() * 3)::int], 'amount', v_amount, 'items', v_share),
                        (j ->> 'total')::numeric, gen_random_uuid());
      if (j ->> 'left')::numeric <> v_left - v_amount then v_bad := v_bad + 1; end if;
    end loop;
    if (j ->> 'paid')::numeric <> (j ->> 'total')::numeric then v_bad := v_bad + 1; end if;
    -- Give everything back in cash, one piece at a time.
    for r in select (l ->> 'order_item_id')::uuid as id, (l ->> 'total')::numeric as total, q, (l ->> 'quantity')::int as n
             from jsonb_array_elements(j -> 'lines') l cross join lateral generate_series(1, (l ->> 'quantity')::int) q loop
      v_amount := authz.part_of_amount(r.total, r.q - 1, r.q, r.n, 3);
      j := refund_bill(v_bill, jsonb_build_array(jsonb_build_object('order_item_id', r.id, 'quantity', 1)), 'cash', 'x', gen_random_uuid(), v_amount);
    end loop;
    if (j ->> 'refunded')::numeric <> (j ->> 'total')::numeric then v_bad := v_bad + 1; end if;
  end loop;
  perform t_eq(v_bad, 0, '60 random bills are paid and refunded to the last fils');
end $$;

\o
\echo ALL TESTS PASSED
