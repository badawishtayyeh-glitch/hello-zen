-- Tests for migration 20261225210000_dashboard_and_reports.sql
-- Checks the numbers of the dashboard and the lists to download (docs/phase-6/management-and-customer-experience-spec.md).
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

reset role;
update table_sessions set guests_checked_at = now();

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select set_qr_ordering('a3000000-0000-0000-0000-000000000001', true);

reset role;
insert into t_texts select 'qr' || right(table_id::text, 1), code from table_qr_codes where replaced_at is null;

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('sara', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_keep_text('other', guest_scan(t_text_of('qr2'), null) ->> 'key');
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000016', 'authorized.a@test'), ('00000000-0000-0000-0000-000000000017', 'brandmgr2@test');
insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, starts_at) values
  ('00000000-0000-0000-0000-000000000016', 'customer_authorized_person', 'customer', 'a0000000-0000-0000-0000-000000000000', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000017', 'brand_manager', 'brand', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', now() - interval '1 day');

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('omar', guest_scan(t_text_of('qr1'), null) ->> 'key');
reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((business_report('a0000000-0000-0000-0000-000000000000') -> 'money')::text, '[]', $l$no money yet, no numbers$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep('w', make_table_bill(t_id('s1')) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('w'), jsonb_build_object('method', 'card', 'amount', 5, 'tip', 1), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales') || ' ' || ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'bills'))::text, '0 0', $l$a partly paid bill is not a sale yet$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('w'), jsonb_build_object('method', 'cliq', 'amount', (bill_details(t_id('w')) ->> 'left')::numeric), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((select ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales')::numeric = sum(b.subtotal) and sum(b.subtotal) = 16.75 from bills b where status = 'paid'))::text, 'true', $l$sales are the dishes of the paid bills$l$);
select t_text(((select concat_ws(' ', x ->> 'service_charge', x ->> 'tax', x ->> 'tips', x ->> 'average') from (select (business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') as x) z))::text, '1.675 2.948 1 16.750', $l$service charge, tax and tips stand on their own$l$);
select t_text(((select string_agg(m ->> 'method' || ' ' || (m ->> 'paid'), ', ') from jsonb_array_elements((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') -> 'methods') m))::text, 'card 5, cliq 16.373', $l$what was paid with what$l$);
select t_text(((select string_agg(concat_ws(' ', d ->> 'name_en', d ->> 'quantity', d ->> 'sales'), ', ') from jsonb_array_elements(business_report('a0000000-0000-0000-0000-000000000000') #> '{money,0,dishes}') d))::text, 'Platter 1 10.000, Coffee 3 6.750', $l$the dishes, best sales first$l$);
select t_text(((select string_agg(concat_ws(' ', d ->> 'name_en', d ->> 'sales'), ', ' order by d ->> 'name_en') from jsonb_array_elements(business_report('a0000000-0000-0000-0000-000000000000') #> '{money,0,places}') d where d ->> 'name_en' in ('A1', 'A2')))::text, 'A1 16.750, A2 0', $l$each branch, also one without sales$l$);
select t_text(((business_report('a0000000-0000-0000-0000-000000000000') #>> '{orders,count}') || (business_report('a0000000-0000-0000-0000-000000000000') #>> '{orders,sources}'))::text, '2{"staff": 2}', $l$orders by how they came in$l$);

reset role;
set session_replication_role = replica; update bills set closed_at = closed_at - interval '7 days'; update payments set created_at = created_at - interval '7 days'; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select refund_bill(t_id('w'), x.i, 'cliq', 'Cold', gen_random_uuid(), quote_refund(t_id('w'), x.i)) from (select jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)) as i) x;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales') || ' ' || ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'refunds') || ' ' || ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'refund_count'))::text, '0 2.871 1', $l$a refund counts on the day the money went back$l$);
select t_text(((business_report('a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 7, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 7) #>> '{money,0,now,sales}') || ' ' || (business_report('a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 7, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 7) #>> '{money,0,now,refunds}'))::text, '16.750 0', $l$and the old day stays as it was$l$);
select t_text((business_report('a0000000-0000-0000-0000-000000000000') #>> '{money,0,before,sales}')::text, '16.750', $l$today is compared with the same day last week$l$);
select t_text(((select string_agg(d ->> 'sales', ',') || ' ' || ((x ->> 'before_from')::date - (x ->> 'from')::date) from (select business_report('a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date) as x) z, jsonb_array_elements(x #> '{money,0,days}') d group by x))::text, '16.750,0 -14', $l$9 days are compared with the days two weeks earlier$l$);

reset role;
set session_replication_role = replica; update bills set closed_at = now() - interval '7 days' + interval '1 minute'; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((business_report('a0000000-0000-0000-0000-000000000000') #>> '{money,0,before,sales}')::text, '0', $l$but only up to the same time of day$l$);

reset role;
set session_replication_role = replica; update bills set closed_at = ((authz.business_date('Asia/Amman', now()) + time '04:59') at time zone 'Asia/Amman'); set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales')::text, '0', $l$04:59 still belongs to the day before$l$);

reset role;
set session_replication_role = replica; update bills set closed_at = ((authz.business_date('Asia/Amman', now()) + time '05:00') at time zone 'Asia/Amman'); set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales')::text, '16.750', $l$05:00 starts the new one$l$);

reset role;
set session_replication_role = replica;
insert into table_sessions (id, customer_id, brand_id, branch_id, table_id, business_date) values ('f0000000-0000-0000-0000-000000000009', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'd2000000-0000-0000-0000-000000000004', current_date);
insert into bills (id, customer_id, brand_id, branch_id, table_session_id, whole_table, currency, status, bill_no, business_date, subtotal, discount, service_charge, tax, total, fixed_at, closed_at, close_reason)
values ('f0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'f0000000-0000-0000-0000-000000000009', true, 'SAR', 'paid', 1, current_date, 100, 10, 0, 15, 115, now(), now(), null),
       ('f0000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'f0000000-0000-0000-0000-000000000009', false, 'JOD', 'uncollected', 2, current_date, 7, 0, 0, 1, 8, now(), now(), 'Left');
set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((select string_agg(concat_ws(' ', m ->> 'currency', m #>> '{now,sales}', m #>> '{now,discount}', m #>> '{now,uncollected}'), ', ') from jsonb_array_elements(business_report('a0000000-0000-0000-0000-000000000000') -> 'money') m))::text, 'JOD 16.750 0.000 8, SAR 100 10 0', $l$two currencies are never added together; an uncollected bill is a loss, not a sale$l$);

reset role;
set session_replication_role = replica; insert into cash_sessions (customer_id, brand_id, branch_id, cashier_id, currency, opening_float, counted, expected, closed_at) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000015', 'JOD', 20, 18, 20, now()), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000015', 'JOD', 20, 21, 20, now()); set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'drawer_short') || ' ' || ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'drawer_over'))::text, '2 1', $l$drawers: missing and extra money do not hide each other$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('d', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":2}]', gen_random_uuid(), null) ->> 'order_id');
select cancel_order_items(array(select id from order_items where order_id = t_id('d')), 'Changed mind');

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'cancelled_count') || ' ' || ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'cancelled') || ' ' || (business_report('a0000000-0000-0000-0000-000000000000') #>> '{orders,count}'))::text, '2 4.500 2', $l$cancelled dishes are listed; the empty order is not counted$l$);
select t_text((coalesce(business_report('a0000000-0000-0000-0000-000000000000') ->> 'kitchen_minutes', 'none'))::text, 'none', $l$too few dishes say nothing about the kitchen$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1},{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1},{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1},{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), null);

reset role;
set session_replication_role = replica; insert into order_events (customer_id, brand_id, branch_id, order_id, order_item_id, event, details, created_at)
  select i.customer_id, i.brand_id, i.branch_id, i.order_id, i.id, 'item_moved', '{"from": "preparing", "to": "ready"}', now() from order_items i where i.status <> 'cancelled';
update order_items set created_at = now() - interval '12 minutes', status = 'served' where status <> 'cancelled'; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((business_report('a0000000-0000-0000-0000-000000000000') ->> 'kitchen_minutes')::text, '12', $l$the usual minutes until a dish is ready$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(((select count(*) || ' ' || max(m ->> 'currency') from jsonb_array_elements(business_report('a0000000-0000-0000-0000-000000000000') -> 'money') m))::text, '1 JOD', $l$a Branch Manager sees only their branch$l$);
select t_text((((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'uncollected') || ' ' || jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') #> '{money,0,places}'))::text, '0 1', $l$and no number of another one$l$);
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$not even when asking for it$l$);
select t_fails($q$select report_rows('bills', 'a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000002', current_date, current_date)$q$, 'P0002', $l$or its list$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000017', 'aal1');
set role authenticated;
select t_text(((select string_agg(m #>> '{now,sales}', '') from jsonb_array_elements(business_report('a0000000-0000-0000-0000-000000000000') -> 'money') m))::text, null, $l$a Brand Manager sees nothing of another brand$l$);
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$and cannot ask for it$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000')$q$, 'P0002', $l$no reports for: waiter$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000')$q$, 'P0002', $l$no reports for: cashier$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000')$q$, 'P0002', $l$no reports for: kitchen$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000')$q$, 'P0002', $l$Customer B sees nothing of Customer A$l$);
select t_fails($q$select report_rows('payments', 'a0000000-0000-0000-0000-000000000000', null, null, current_date, current_date)$q$, 'P0002', $l$and no lists$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$sees the reports: admin$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$sees the reports: group$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$sees the reports: auth$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$sees the reports: brand$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$a Platform Super Admin sees them$l$);

reset role;
select t_eq((select count(*) from audit_log where action = 'reports.viewed_by_platform' and actor_user_id = '00000000-0000-0000-0000-000000000009'), 1, $l$and that is recorded$l$);
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000')$q$, '42501', $l$guests cannot call reports$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((select string_agg(concat_ws(' ', r ->> 'status', r ->> 'currency', r ->> 'sales', r ->> 'paid', r ->> 'refunded', r ->> 'table_name'), ', ' order by r ->> 'sales') from jsonb_array_elements(report_rows('bills', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, null) -> 'rows') r))::text, 'paid SAR 100 0 0 T1, paid JOD 16.750 21.373 2.871 T1, uncollected JOD 7 0 0 T1', $l$the list of bills$l$);
select t_text(((select string_agg(concat_ws(' ', r ->> 'kind', r ->> 'method', r ->> 'amount', r ->> 'tip'), ', ' order by r ->> 'at') from jsonb_array_elements(report_rows('payments', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, null) -> 'rows') r))::text, 'payment card 5 1, payment cliq 16.373 0, refund cliq -2.871 0', $l$payments, with refunds below zero$l$);
select t_text(((select sum((r ->> 'sales')::numeric) from jsonb_array_elements(report_rows('bills', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, null) -> 'rows') r where r ->> 'status' = 'paid' and r ->> 'currency' = 'JOD') = ((business_report('a0000000-0000-0000-0000-000000000000') -> 'money' -> 0 -> 'now') ->> 'sales')::numeric)::text, 'true', $l$the list and the dashboard say the same$l$);
select t_text((report_rows('reviews', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, null) - 'places')::text, '{"more": false, "rows": []}', $l$no reviews, an empty list$l$);
select t_text(((select jsonb_array_length(report_rows('payments', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, x.r) -> 'rows') from (select report_rows('payments', 'a0000000-0000-0000-0000-000000000000', null, null, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date - 8, (business_report('a0000000-0000-0000-0000-000000000000') ->> 'today')::date, null) #> '{rows,0}' as r) x))::text, '2', $l$the next page starts after the last row$l$);
select t_fails($q$select report_rows('people', 'a0000000-0000-0000-0000-000000000000', null, null, current_date, current_date)$q$, '22023', $l$only the known lists$l$);
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000', null, null, current_date, current_date - 1)$q$, '22023', $l$days in the wrong order$l$);
select t_fails($q$select business_report('a0000000-0000-0000-0000-000000000000', null, null, current_date - 400, current_date)$q$, '22023', $l$at most a year$l$);

reset role;
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(business_report('a0000000-0000-0000-0000-000000000000') -> 'money'))::text, '2', $l$a suspended group still sees its reports$l$);

reset role;
\o
\echo ALL TESTS PASSED
