-- Tests for migration 20261225110000_pager.sql
-- Checks counters, paying before cooking, following an order and what each
-- person can never do (docs/phase-4/ordering-and-kitchen-spec.md).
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

-- Pay a counter order by card (test-only).
create function public.t_pay(o uuid, total numeric) returns text language sql as $$
  select pay_pager_order(o, jsonb_build_object('method', 'card', 'amount', total), total, gen_random_uuid()) ->> 'status';
$$;
grant execute on function public.t_pay(uuid, numeric) to authenticated;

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
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000015', 'cashier@pager.test');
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
select t_text((set_qr_ordering('a3000000-0000-0000-0000-000000000001', true))::text, '', $l$QR ordering is on$l$);
insert into pager_counters (customer_id, brand_id, branch_id, name) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Coffee bar'), ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Bakery');
select t_fails($q$insert into pager_counters (customer_id, brand_id, branch_id, name) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'coffee BAR')$q$, '23505', $l$a counter name is used once per branch$l$);
select t_eq((select count(*) from pager_counter_codes where replaced_at is null), 2, $l$each counter gets its own code$l$);
select t_keep_text('c1', (select code from pager_counter_codes q join pager_counters c on c.id = q.counter_id where c.name = 'Coffee bar'));
select t_keep('c1', id::text) from pager_counters where name = 'Coffee bar';
select t_keep('c2', id::text) from pager_counters where name = 'Bakery';

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq((select count(*) from pager_counters), 2, $l$a waiter sees the counters$l$);
select t_eq((select count(*) from pager_counter_codes), 0, $l$but not the codes$l$);
select t_fails($q$insert into pager_counters (customer_id, brand_id, branch_id, name) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Mine')$q$, '42501', $l$and cannot add one$l$);
select t_fails($q$select replace_counter_qr_code(t_id('c1'))$q$, '42501', $l$or replace a code$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_eq((select count(*) from pager_counters), 0, $l$Customer B sees no counter$l$);
select t_fails($q$select replace_counter_qr_code(t_id('c1'))$q$, 'P0002', $l$and cannot touch its code$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('g', guest_scan(t_text_of('c1')) ->> 'key');
select t_keep_text('h', guest_scan(t_text_of('c1')) ->> 'key');
select t_text(guest_menu(t_text_of('g')) ->> 'counter_name', 'Coffee bar', $l$the phone knows its counter$l$);
select t_text((guest_send(t_text_of('g'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000001') ->> 'order_no'), '1', $l$a guest orders at the counter$l$);
select t_text((guest_send(t_text_of('g'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000001') ->> 'order_no'), '1', $l$sending twice makes one order$l$);
select t_text(guest_orders(t_text_of('g')) #>> '{orders,0,items,0,status}', 'waiting_payment', $l$it waits for payment$l$);
select t_text(guest_orders(t_text_of('g')) #>> '{orders,0,total}', '15.631', $l$12.250 of food is 15.631$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('h')) -> 'orders'), 0, $l$another phone at the counter does not see it$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 0, $l$an unpaid order never reaches the kitchen$l$);
select t_fails($q$select t_pay((select id from orders where order_no = 1), 15.631)$q$, '42501', $l$kitchen staff cannot press Paid$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o1', id::text) from orders where order_no = 1;
select t_keep('i1', id::text) from order_items where line_no = 1;
select t_keep('i2', id::text) from order_items where line_no = 2;
select t_fails($q$select t_pay(t_id('o1'), 15.631)$q$, '42501', $l$nor can a waiter$l$);
select t_fails($q$select move_order_items(array[t_id('i1')], 'waiting_payment', 'sent')$q$, '22023', $l$and no one can go around it$l$);
select t_fails($q$select move_order_items(array[t_id('i1')], 'sent', 'preparing')$q$, '42501', $l$or skip ahead$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select move_order_items(array[t_id('i1')], 'sent', 'preparing')$q$, '23514', $l$not even the owner$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
reset role;
grant select on t_ids to anon;
set role anon;
select t_fails($q$select guest_cancel_items(t_text_of('h'), array[t_id('i2')])$q$, 'P0002', $l$another phone cannot cancel$l$);
select t_text((guest_cancel_items(t_text_of('g'), array[t_id('i2')]))::text, '', $l$the guest drops the coffee before paying$l$);
select t_text(guest_orders(t_text_of('g')) #>> '{orders,0,total}', '12.760', $l$and now owes 12.760$l$);

reset role;
-- cashier3
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select t_pay(t_id('o1'), 12.760)$q$, 'P0002', $l$a cashier of another branch cannot see it$l$);
select t_fails($q$select pager_orders('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$or the list$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text(pager_orders('a3000000-0000-0000-0000-000000000001') #>> '{0,due}', '12.760', $l$the cashier sees the amount$l$);
select t_fails($q$select t_pay(t_id('o1'), 15.631)$q$, '23514', $l$an old amount is refused$l$);
select t_fails($q$select t_pay(t_id('o1'), null)$q$, '22023', $l$so is no amount$l$);
select t_text(t_pay(t_id('o1'), 12.760), 'paid', $l$the cashier presses Paid$l$);
select t_fails($q$select t_pay(t_id('o1'), 12.760)$q$, '23514', $l$it is not paid twice$l$);
select t_eq((select count(*) from order_events where event = 'order_paid'), 1, $l$one payment is recorded$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 1, $l$now the kitchen has it, without the cancelled coffee$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_cancel_items(t_text_of('g'), array[t_id('i1')])$q$, '23514', $l$after paying the guest asks staff$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_text((move_order_items(array[t_id('i1')], 'sent', 'preparing'))::text, '', $l$start$l$);
select t_text((move_order_items(array[t_id('i1')], 'preparing', 'ready'))::text, '', $l$ready$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text(guest_orders(t_text_of('g')) #>> '{orders,0,items,0,status}', 'ready', $l$the guest is told$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((move_order_items(array[t_id('i1')], 'ready', 'served'))::text, '', $l$collected$l$);
select t_eq(jsonb_array_length(pager_orders('a3000000-0000-0000-0000-000000000001')), 1, $l$it stays a few minutes, to undo a wrong tap$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_send(t_text_of('g'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000002') ->> 'order_no'), '2', $l$a second order is a new order$l$);
select t_text((guest_send(t_text_of('g'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000003') ->> 'order_no'), '3', $l$and a third$l$);
select t_fails($q$select guest_send(t_text_of('g'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000004')$q$, '23514', $l$but not with two unpaid$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select place_pager_order('a3000000-0000-0000-0000-000000000001', gen_random_uuid(), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000010')$q$, 'P0002', $l$an unknown counter$l$);
select t_keep_text('code', place_pager_order('a3000000-0000-0000-0000-000000000001', t_id('c1'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000010', 'Lina', 2.871) ->> 'pickup_code');
select t_text((t_text_of('code') ~ '^[2-9A-Z]{4}$')::text, 'true', $l$the cashier gets a short code$l$);
select t_text(place_pager_order('a3000000-0000-0000-0000-000000000001', t_id('c1'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000010', 'Lina', 2.871) ->> 'pickup_code', '' || t_text_of('code') || '', $l$the same press gives the same code$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text(guest_follow_order(t_text_of('h'), 4, 'XXXX')::text, 'false', $l$a wrong code follows nothing$l$);
select t_text(guest_follow_order(t_text_of('h'), 3, t_text_of('code'))::text, 'false', $l$nor does another number$l$);
select t_text(guest_follow_order(t_text_of('h'), 4, ' ' || lower(t_text_of('code')))::text, 'true', $l$the right one works, also in small letters$l$);
select t_text(guest_orders(t_text_of('h')) #>> '{orders,0,guest_name}', 'Lina', $l$the phone follows it$l$);
select t_text(guest_orders(t_text_of('h')) #>> '{orders,0,items,0,can_cancel}', 'false', $l$but the cashier took it, so staff cancel it$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, t_text_of('code'))::text, 'false', $l$one phone per order$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 2$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 3$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 4$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 5$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 6$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 7$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 8$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 9$l$);
select t_text(guest_follow_order(t_text_of('g'), 4, 'XXXX')::text, 'false', $l$try 10$l$);
select t_fails($q$select guest_follow_order(t_text_of('g'), 4, 'XXXX')$q$, '23514', $l$after 10 wrong tries it stops$l$);
select t_keep_text('tq', 'x');

reset role;
update t_texts set value = (select code from table_qr_codes where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null) where name = 'tq';

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('t', guest_scan(t_text_of('tq')) ->> 'key');
select t_fails($q$select guest_follow_order(t_text_of('t'), 4, 'XXXX')$q$, '22023', $l$a phone at a table cannot follow counter orders$l$);
select t_text((guest_send(t_text_of('t'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5c000000-0000-0000-0000-000000000020') ->> 'order_no'), '5', $l$tables work as before$l$);
select t_text(guest_orders(t_text_of('t')) #>> '{orders,0,items,0,status}', 'sent', $l$and go straight to the kitchen$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('t')) -> 'orders'), 1, $l$without seeing counter orders$l$);

reset role;
-- cashier
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((cancel_order_items(array(select id from order_items where order_id = (select id from orders where order_no = 2))))::text, '', $l$the cashier removes an unpaid order without a reason$l$);
select t_fails($q$select t_pay((select id from orders where order_no = 2), 0)$q$, '23514', $l$a cancelled order cannot be paid$l$);
select t_fails($q$update orders set paid_at = now(), paid_total = 0$q$, '42501', $l$orders cannot be changed directly$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((replace_counter_qr_code(t_id('c1')))::text, '', $l$the code is replaced$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_scan(t_text_of('c1'))$q$, 'P0002', $l$the old one gives the usual answer$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('g')) -> 'orders'), 3, $l$who already ordered keeps following$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
update pager_counters set is_in_use = false where id = t_id('c1');
select t_keep_text('c1b', (select code from pager_counter_codes where counter_id = t_id('c1') and replaced_at is null));

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_scan(t_text_of('c1b'))$q$, '23514', $l$a closed counter says so$l$);
select t_text(guest_menu(t_text_of('g')) ->> 'ordering', 'off', $l$and takes no orders$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$update pager_counters set archived_at = now() where id = t_id('c1')$q$, '23514', $l$a counter with waiting guests cannot be archived$l$);
update pager_counters set archived_at = now() where id = t_id('c2');
select t_eq((select count(*) from pager_counters where archived_at is not null), 1, $l$an idle one can$l$);
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select 1 from pager_counters$q$, '42501', $l$a guest cannot read counters$l$);
select t_fails($q$select 1 from pager_counter_codes$q$, '42501', $l$or codes$l$);
select t_fails($q$select pager_orders('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or use the cashier list$l$);

reset role;
select t_eq((select count(*) from audit_log where action = 'payment.taken' and new_values ->> 'amount' = '12.760'), 1, $l$the payment is in the audit log$l$);
select t_eq((select count(*) from audit_log where action like 'pager_counter.%'), 5, $l$so are the counters$l$);
select t_text((select string_agg(coalesce(new_values::text, '') || coalesce(old_values::text, ''), '') ~ (select string_agg(value, '|') from t_texts where name in ('c1', 'c1b', 'g', 'code')) from audit_log)::text, 'false', $l$codes and keys are not$l$);

reset role;
update guest_sessions set last_seen_at = now() - interval '4 hours';

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('g'))$q$, '42501', $l$after 3 quiet hours the phone must scan again$l$);
