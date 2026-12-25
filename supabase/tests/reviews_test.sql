-- Tests for migration 20261225200000_reviews_and_cases.sql
-- Checks who may review what, that reviews stay as given, and the work on cases (docs/phase-6/management-and-customer-experience-spec.md).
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
select t_text((guest_review_page(t_text_of('sara'), null) ->> 'state')::text, 'soon', $l$before paying, a visit cannot be reviewed$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, 5, '{food}', null, 'en')$q$, '23514', $l$not even by calling the database$l$);
select t_fails($q$select guest_review_page('nonsense', null)$q$, 'P0002', $l$an invented key does not work$l$);
select t_fails($q$select guest_review_page(null, 'nonsense')$q$, 'P0002', $l$nor does an invented code$l$);
select t_fails($q$select guest_review_page(null, null)$q$, 'P0002', $l$nor nothing at all$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep('w', make_table_bill(t_id('s1')) ->> 'id');

reset role;
insert into t_texts select 'code', review_code from bills where id = t_id('w');

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_review_page(null, t_text_of('code'))$q$, 'P0002', $l$the code of an unpaid bill does not work yet$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('w'), jsonb_build_object('method', 'card', 'amount', 5), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_review_page(t_text_of('sara'), null) ->> 'state')::text, 'soon', $l$a partly paid bill is not enough$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('w'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('w')) ->> 'left')::numeric), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select add_review_link('a3000000-0000-0000-0000-000000000001', 'Google', 'https://g.page/r/example/review');

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('late', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_text((guest_review_page(t_text_of('sara'), null) ->> 'state')::text, 'open', $l$once paid, the visit can be reviewed$l$);
select t_text((guest_review_page(t_text_of('sara'), null) -> 'links')::text, '[]', $l$the public page comes after the review$l$);
select t_text((guest_review_page(t_text_of('late'), null) ->> 'state')::text, 'soon', $l$a phone that came after the payment has nothing to review$l$);
select t_fails($q$select guest_give_review(t_text_of('late'), null, 1, '{food}', null, 'en')$q$, '23514', $l$and cannot$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, 0, '{food}', null, 'en')$q$, '23514', $l$stars: not 0$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, 6, '{food}', null, 'en')$q$, '23514', $l$stars: not 6$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, null, '{food}', null, 'en')$q$, '23502', $l$stars: not null$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, 5, '{weather}', null, 'en')$q$, '23514', $l$only the known topics$l$);
select t_fails($q$select guest_give_review(t_text_of('sara'), null, 5, '{food}', repeat('x', 1001), 'en')$q$, '23514', $l$a comment has a limit$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_settle(t_id('s1'));
select free_table(t_id('s1'), true);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('sara'))$q$, '42501', $l$after leaving, the phone opens nothing else$l$);
select t_keep_text('one', guest_give_review(t_text_of('sara'), null, 1, '{service,food,food}', E'  Cold food \n', 'en')::text);
select t_keep_text('five', guest_give_review(t_text_of('omar'), null, 5, null, '   ', 'ar')::text);
select t_text((t_text_of('one')::jsonb ->> 'state')::text, 'done', $l$but the visit can still be reviewed$l$);
select t_text(((t_text_of('one')::jsonb -> 'links') = (t_text_of('five')::jsonb -> 'links') and jsonb_array_length(t_text_of('one')::jsonb -> 'links') = 1)::text, 'true', $l$1 star and 5 stars get the same public link$l$);
select t_text(((t_text_of('one')::jsonb ->> 'call') || coalesce(t_text_of('five')::jsonb ->> 'call', ' none'))::text, 'offered none', $l$a call is offered after a low rating$l$);
select guest_give_review(t_text_of('sara'), null, 5, '{food}', null, 'en');
select t_text((guest_give_review(null, t_text_of('code'), 2, '{food}', null, 'en') ->> 'state')::text, 'done', $l$the receipt gives one more review$l$);
select guest_give_review(null, t_text_of('code'), 4, '{food}', null, 'en');
select t_fails($q$select 1 from reviews$q$, '42501', $l$a guest cannot read reviews$l$);
select t_fails($q$select 1 from review_cases$q$, '42501', $l$or cases$l$);
select t_fails($q$select list_reviews('a0000000-0000-0000-0000-000000000000')$q$, '42501', $l$or list them$l$);

reset role;
select t_text((select string_agg(stars || coalesce(comment, '-') || topics::text, ' ' order by stars) from reviews), '1Cold food{food,service} 2-{food} 5-{}', $l$once per phone and once per receipt; the first answer stays$l$);
select t_eq((select count(*) from review_cases), 2, $l$each low rating opened exactly one case$l$);
select t_fails($q$select t_rows('update reviews set stars = 5')$q$, '23514', $l$a review never changes, not even for the administrator of the database$l$);
select t_fails($q$select t_rows('delete from reviews')$q$, '23514', $l$and is never deleted$l$);
select t_fails($q$select t_rows('truncate reviews cascade')$q$, '23514', $l$or emptied$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_leave_phone(t_text_of('sara'), null, 'call me')$q$, '22023', $l$a phone number has digits$l$);
select t_fails($q$select guest_leave_phone(t_text_of('omar'), null, '0791234567')$q$, '23514', $l$no number is kept without a case$l$);
select t_text((guest_leave_phone(t_text_of('sara'), null, '+٩٦٢ 79-123 4567') ->> 'call')::text, 'asked', $l$a guest can ask for a call$l$);
select t_text((guest_leave_phone(t_text_of('sara'), null, '0790000000') ->> 'call')::text, 'asked', $l$asking twice is harmless$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count') || ' ' || (list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'average') || ' ' || (list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'open_cases'))::text, '3 2.7 2', $l$a Branch Manager sees the numbers of the branch$l$);
select t_text(((select string_agg(r #>> '{case,phone}', ',') from jsonb_array_elements(list_reviews('a0000000-0000-0000-0000-000000000000') -> 'reviews') r))::text, '+962791234567', $l$and the number to call, as typed first$l$);

reset role;
insert into t_ids select 'c' || r.stars, c.id from review_cases c join reviews r on r.id = c.review_id;

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select add_review_case_note(t_id('c1'), 'Called, no answer');
select take_review_case(t_id('c1'));
select take_review_case(t_id('c1'));
select t_fails($q$select close_review_case(t_id('c1'), '  ')$q$, '22023', $l$a case is closed only with what was done$l$);
select close_review_case(t_id('c1'), 'Invited for a free dinner');
select t_fails($q$select close_review_case(t_id('c1'), 'Again')$q$, '23514', $l$and only once$l$);
select t_fails($q$select add_review_case_note(t_id('c1'), 'More')$q$, '23514', $l$a closed case takes no more notes$l$);
select t_text(((select r -> 'case' ->> 'status' || ' ' || jsonb_array_length(r #> '{case,notes}') from jsonb_array_elements(list_reviews('a0000000-0000-0000-0000-000000000000') -> 'reviews') r where r ->> 'stars' = '1'))::text, 'closed 2', $l$the notes stay with the case$l$);
select t_text((jsonb_array_length(list_reviews('a0000000-0000-0000-0000-000000000000', null, true) -> 'reviews'))::text, '1', $l$only one case is left$l$);
select t_fails($q$select list_reviews('a0000000-0000-0000-0000-000000000000', 'a3000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$no other branch$l$);
select t_fails($q$select set_review_settings('a2000000-0000-0000-0000-000000000001', 3)$q$, 'P0002', $l$a Branch Manager does not change the rules of the brand$l$);
select t_fails($q$select 1 from reviews$q$, '42501', $l$nobody reads the table directly$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '0', $l$a waiter sees no reviews$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, 'P0002', $l$and no cases$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '0', $l$the kitchen sees no reviews$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, 'P0002', $l$and no cases$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '0', $l$a cashier sees no reviews$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, 'P0002', $l$and no cases$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select list_reviews('a0000000-0000-0000-0000-000000000000')$q$, 'P0002', $l$Customer B sees no reviews of Customer A$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, 'P0002', $l$and no cases$l$);
select t_fails($q$select review_setup('a2000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$and no settings$l$);
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'Bad', 'https://bad.example')$q$, 'P0002', $l$and cannot add a public page$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000017', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '0', $l$the Brand Manager of another brand sees nothing$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '3', $l$a Group Manager sees all$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, '42501', $l$but does not work on cases$l$);
select t_text(((select string_agg(coalesce(r #>> '{case,phone}', '-'), '') from jsonb_array_elements(list_reviews('a0000000-0000-0000-0000-000000000000') -> 'reviews') r))::text, '---', $l$and sees no phone numbers$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '3', $l$a Brand Manager sees the brand$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, '42501', $l$without a handover, no work on cases$l$);
select t_fails($q$select set_review_settings('a2000000-0000-0000-0000-000000000001', 3)$q$, '42501', $l$or settings$l$);
select t_fails($q$select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004')$q$, '42501', $l$and no handing over to oneself$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select t_fails($q$select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000005')$q$, '22023', $l$only to a Brand Manager of the brand$l$);
select t_fails($q$select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000017')$q$, '22023', $l$not of another brand$l$);
select t_fails($q$select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', now() - interval '1 day')$q$, '22023', $l$not into the past$l$);
select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', now() + interval '1 day');
select t_fails($q$select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004')$q$, '23514', $l$not twice$l$);
select t_keep('h', review_setup('a2000000-0000-0000-0000-000000000001') #>> '{handovers,0,id}');

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select take_review_case(t_id('c2'));
select set_review_settings('a2000000-0000-0000-0000-000000000001', 3);
select t_text(((review_setup('a2000000-0000-0000-0000-000000000001') ->> 'case_up_to_stars') || (review_setup('a2000000-0000-0000-0000-000000000001') ->> 'can_edit') || (review_setup('a2000000-0000-0000-0000-000000000001') ->> 'can_hand_over'))::text, '3truefalse', $l$with a handover, cases and settings work$l$);

reset role;
update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000004';

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_fails($q$select take_review_case(t_id('c2'))$q$, 'P0002', $l$whoever stops being Brand Manager loses the handover$l$);

reset role;
update assignments set ends_at = null where user_id = '00000000-0000-0000-0000-000000000004'; update review_delegations set created_at = now() - interval '2 days', ends_at = now() - interval '1 second';

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_fails($q$select set_review_settings('a2000000-0000-0000-0000-000000000001', 2)$q$, '42501', $l$a handover ends on its date by itself$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select hand_over_reviews('a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004');
select t_keep('h', review_setup('a2000000-0000-0000-0000-000000000001') #>> '{handovers,0,id}');

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select add_review_case_note(t_id('c2'), 'On it');
select t_fails($q$select take_back_reviews(t_id('h'))$q$, '42501', $l$the Brand Manager cannot change the handover$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select take_back_reviews(t_id('h'));
select take_back_reviews(t_id('h'));

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_fails($q$select add_review_case_note(t_id('c2'), 'Still on it')$q$, '42501', $l$taken back, it stops at once$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'X', 'http://g.page/x')$q$, '23514', $l$not a safe address: http://g.page/x$l$);
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'X', 'javascript:alert(1)')$q$, '23514', $l$not a safe address: javascript:alert(1)$l$);
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'X', 'https://a b.com')$q$, '23514', $l$not a safe address: https://a b.com$l$);
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'X', 'https://localhost')$q$, '23514', $l$not a safe address: https://localhost$l$);
select add_review_link('a3000000-0000-0000-0000-000000000001', 'Two', 'https://two.example/');
select add_review_link('a3000000-0000-0000-0000-000000000001', 'Three', 'https://three.example');
select t_fails($q$select add_review_link('a3000000-0000-0000-0000-000000000001', 'Four', 'https://four.example')$q$, '23514', $l$at most 3 public pages$l$);
select remove_review_link((review_setup('a2000000-0000-0000-0000-000000000001') #>> '{links,1,id}')::uuid);
select t_text((jsonb_array_length(review_setup('a2000000-0000-0000-0000-000000000001') -> 'links'))::text, '2', $l$a public page can be removed$l$);
select t_fails($q$select set_review_settings('a2000000-0000-0000-0000-000000000001', 5)$q$, '23514', $l$only 2 or 3 stars$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '3', $l$a Platform Super Admin sees reviews$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, '42501', $l$but does not work on cases$l$);

reset role;
select t_eq((select count(*) from audit_log where action = 'reviews.viewed_by_platform' and actor_user_id = '00000000-0000-0000-0000-000000000009'), 1, $l$and that is recorded$l$);
select t_text((select string_agg(distinct action, ' ' order by action) from audit_log where action like 'review%' and action not like '%platform'), 'review_case.closed review_case.taken review_handover.given review_handover.taken_back review_link.added review_link.removed review_settings.updated', $l$the work is in the history$l$);
select t_eq((select count(*) from audit_log where new_values::text like '%962791234567%'), 0, $l$phone numbers are not$l$);

reset role;
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
select t_login('00000000-0000-0000-0000-000000000016', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'count')::text, '3', $l$a suspended group still sees its reviews$l$);
select t_fails($q$select take_review_case(t_id('c2'))$q$, '42501', $l$but works on nothing$l$);

reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
update review_cases set taken_at = now() - interval '95 days', closed_at = now() - interval '91 days' where id = t_id('c1');

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text(((select r #>> '{case,phone}' from jsonb_array_elements(list_reviews('a0000000-0000-0000-0000-000000000000') -> 'reviews') r where r ->> 'stars' = '1'))::text, null, $l$after 90 days the number is hidden$l$);
select close_review_case(t_id('c2'), 'Done');

reset role;
select t_eq((select count(*) from review_cases where contact_phone is not null), 0, $l$and deleted$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('d', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), null) ->> 'order_id');
select t_keep('w', make_table_bill((select table_session_id from orders where id = t_id('d'))) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('w'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('w')) ->> 'left')::numeric), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());

reset role;
update t_texts set value = (select review_code from bills where id = t_id('w')) where name = 'code'; alter table bills disable trigger user; update bills set closed_at = now() - interval '8 days' where id = t_id('w');

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_review_page(null, t_text_of('code')) ->> 'state')::text, 'late', $l$after 7 days it is too late$l$);
select t_fails($q$select guest_give_review(null, t_text_of('code'), 5, '{food}', null, 'en')$q$, '23514', $l$also for the database$l$);

reset role;
update bills set closed_at = now() where id = t_id('w'); alter table bills enable trigger user;

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select guest_give_review(null, t_text_of('code'), 3, '{food}', null, 'en');

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'open_cases')::text, '1', $l$with the setting on 3, 3 stars open a case too$l$);

reset role;
insert into guest_sessions (customer_id, brand_id, branch_id, table_id, qr_code_id, key_hash)
  select g.customer_id, g.brand_id, g.branch_id, g.table_id, g.qr_code_id, 'x' || n from (select * from guest_sessions limit 1) g, generate_series(1, 35) n;
insert into reviews (customer_id, brand_id, branch_id, bill_id, guest_session_id, stars, language)
  select g.customer_id, g.brand_id, g.branch_id, t_id('w'), g.id, 4, 'en' from guest_sessions g where key_hash like 'x%';

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((jsonb_array_length(list_reviews('a0000000-0000-0000-0000-000000000000') -> 'reviews') || (list_reviews('a0000000-0000-0000-0000-000000000000') ->> 'more'))::text, '30true', $l$30 reviews at a time$l$);
select t_text((jsonb_array_length(list_reviews('a0000000-0000-0000-0000-000000000000', null, false, (list_reviews('a0000000-0000-0000-0000-000000000000') #>> '{reviews,29,id}')::uuid) -> 'reviews'))::text, '9', $l$then the rest$l$);

reset role;
update t_texts set value = (select key_hash from guest_sessions where key_hash = 'x1') where name = 'late';

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;

reset role;
insert into pager_counters (id, customer_id, brand_id, branch_id, name) values ('f1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Counter');
insert into t_texts select 'qrc', code from pager_counter_codes where counter_id = 'f1000000-0000-0000-0000-000000000001';

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('lina', guest_scan(t_text_of('qrc'), null) ->> 'key');
select guest_send(t_text_of('lina'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid(), 'Lina', 2.871);

reset role;
insert into t_ids select 'p', o.id from orders o where o.guest_name = 'Lina';

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_keep('pb', make_pager_bill(t_id('p')) ->> 'id');
select pay_pager_order(t_id('p'), '{"method":"card","amount":2.871}', 2.871, gen_random_uuid());

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_review_page(t_text_of('lina'), null) ->> 'state')::text, 'soon', $l$a paid counter order is reviewed only after collection$l$);

reset role;
update order_items set status = 'served' where order_id = t_id('p');

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_review_page(t_text_of('lina'), null) ->> 'state')::text, 'open', $l$collected: it can be reviewed$l$);
select t_text((guest_give_review(t_text_of('lina'), null, 4, '{food}', null, 'en') ->> 'state')::text, 'done', $l$and is$l$);

reset role;
update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000001';

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_review_page(null, t_text_of('code'))$q$, 'P0002', $l$the codes of an archived branch stop working$l$);

reset role;
\o
\echo ALL TESTS PASSED
