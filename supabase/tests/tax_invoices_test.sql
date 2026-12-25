-- Tests for migration 20261225160000_tax_invoices.sql
-- Checks tax invoices, credit notes, their amounts, and who may see or change
-- what (docs/phase-5/bills-and-payments-spec.md).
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
grant select on public.t_ids to anon, service_role;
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

reset role;
insert into legal_entities (id, customer_id, name_en, name_ar) values ('c1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A Foods', 'شركة أ');
update brands set legal_entity_id = 'c1000000-0000-0000-0000-000000000001' where id = 'a2000000-0000-0000-0000-000000000001';

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42')$q$, 'P0002', $l$a Branch Manager does not see the company$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42')$q$, '42501', $l$a Group Manager cannot connect it$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42')$q$, 'P0002', $l$nor Customer B$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42')$q$, '23514', $l$a tax number is needed$l$);
update legal_entities set tax_number = '12345678' where id = 'c1000000-0000-0000-0000-000000000001';
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', null)$q$, '23514', $l$and the income source$l$);
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '4x')$q$, '23514', $l$which is a number$l$);
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'live', 'sales', '42')$q$, '22023', $l$live needs keys$l$);
select t_fails($q$select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42', 'only-one')$q$, '22023', $l$both of them$l$);
select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'practice', 'sales', '42');
select t_text((select mode || ' ' || taxpayer from tax_settings)::text, 'practice sales', $l$practice is on$l$);
select t_fails($q$select keys_id from tax_settings$q$, '42501', $l$nobody sees where the keys are$l$);
select t_fails($q$select 1 from tax_documents$q$, '42501', $l$documents are read through functions only$l$);
select t_fails($q$select claim_tax_documents('a3000000-0000-0000-0000-000000000001', true)$q$, '42501', $l$only the server sends$l$);
select t_fails($q$select save_tax_answer(gen_random_uuid(), 'accepted', '', 'x', '[]', '')$q$, '42501', $l$and only the server saves answers$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((select count(*) from tax_settings)::text, '0', $l$a Branch Manager does not see the settings$l$);
select give_bill_discount(t_id('w'), 'percent', 10, 'Regular guest');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_text((open_tax_documents('a3000000-0000-0000-0000-000000000001') ->> 'count')::text, '0', $l$no invoice before the bill is paid$l$);
select take_payment(t_id('w'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('w')) ->> 'left')::numeric, 'tip', 2), (bill_details(t_id('w')) ->> 'total')::numeric, gen_random_uuid());
select t_text((select (bill_details(t_id('w')) -> 'tax_documents' -> 0 ->> 'number') || ' ' || (bill_details(t_id('w')) -> 'tax_documents' -> 0 ->> 'status') || ' ' || jsonb_array_length(bill_details(t_id('w')) -> 'tax_documents'))::text, 'TEST-000001 waiting 1', $l$a paid bill has its invoice at once$l$);
select t_text(((bill_details(t_id('w')) -> 'tax_documents' -> 0 ->> 'total')::numeric = (bill_details(t_id('w')) ->> 'total')::numeric)::text, 'true', $l$for exactly the total, without the tip$l$);
select t_text((open_tax_documents('a3000000-0000-0000-0000-000000000001') ->> 'due')::text, 'true', $l$it can be sent$l$);
select t_keep('inv', bill_details(t_id('w')) -> 'tax_documents' -> 0 ->> 'id');

reset role;
select t_text((select bool_and((l ->> 'amount')::numeric = (l ->> 'quantity')::int * (l ->> 'price')::numeric - (l ->> 'discount')::numeric and abs((l ->> 'tax')::numeric - (l ->> 'amount')::numeric * 0.16) < 0.0001 and l ->> 'category' = 'S') from jsonb_array_elements((select document from tax_documents where id = t_id('inv')) -> 'lines') l)::text, 'true', $l$every line follows the formulas of JoFotara$l$);
select t_text((select string_agg(l ->> 'name', ',') from jsonb_array_elements((select document from tax_documents where id = t_id('inv')) -> 'lines') l)::text, 'طبق,قهوة', $l$with Arabic names$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep('ref', gen_random_uuid()::text);
select refund_bill(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1)), 'card', 'Cold', t_id('ref'), quote_refund(t_id('w'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 1))), 0, null, null);
select t_text((select (bill_details(t_id('w')) -> 'tax_documents' -> 1 ->> 'kind') || ' ' || (bill_details(t_id('w')) -> 'tax_documents' -> 1 ->> 'number'))::text, 'credit_note TEST-000002', $l$a refund makes a credit note$l$);
select refund_bill(t_id('w'), '[]', 'card', 'Tip by mistake', gen_random_uuid(), 0, 1, null, null);
select t_text((jsonb_array_length(bill_details(t_id('w')) -> 'tax_documents'))::text, '2', $l$giving back a tip does not$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role service_role;
create temp table got (n int, j jsonb);
insert into got select 1, claim_tax_documents('a3000000-0000-0000-0000-000000000001', false);
select t_text((select jsonb_array_length(j) || ' ' || (j -> 0 ->> 'number') || ' ' || (j -> 0 ->> 'keys' is null) from got where n = 1)::text, '1 TEST-000001 true', $l$the credit note waits for its invoice$l$);
select t_text((jsonb_array_length(claim_tax_documents('a3000000-0000-0000-0000-000000000001', false)))::text, '0', $l$nobody else sends the same invoice now$l$);
select save_tax_answer(t_id('inv'), 'unknown', '<x/>', null, '[{"code":"no_answer"}]', '');
select t_text((jsonb_array_length(claim_tax_documents('a3000000-0000-0000-0000-000000000001', false)))::text, '0', $l$after no answer it waits a little$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select retry_tax_document(t_id('inv'))$q$, '42501', $l$a waiter cannot try again$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select retry_tax_document(t_id('inv'))$q$, 'P0002', $l$Customer B sees no document$l$);
select t_fails($q$select open_tax_documents('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$nor the list$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select retry_tax_document(t_id('inv'));

reset role;
select set_config('request.jwt.claims', '', false);
set role service_role;
select t_text((select (j -> 0 ->> 'id' = t_id('inv')::text) || ' ' || (j -> 0 ->> 'xml') from (select claim_tax_documents('a3000000-0000-0000-0000-000000000001', false) as j) z)::text, 'true <x/>', $l$the same document is sent again, with the same id$l$);
select save_tax_answer(t_id('inv'), 'rejected', '<x/>', null, '[{"code":"jofotara","message":"Bad seller"}]', '{}');
select t_text((jsonb_array_length(claim_tax_documents('a3000000-0000-0000-0000-000000000001', false)))::text, '0', $l$a refused invoice is not sent again by itself$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
update legal_entities set name_ar = 'شركة ب' where id = 'c1000000-0000-0000-0000-000000000001';

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((open_tax_documents('a3000000-0000-0000-0000-000000000001') #>> '{documents,0,errors,0,message}')::text, 'Bad seller', $l$staff see why$l$);
select retry_tax_document(t_id('inv'));

reset role;
select set_config('request.jwt.claims', '', false);
set role service_role;
select t_text((select (j #>> '{0,seller,name}') || ' ' || (j -> 0 ->> 'number') from (select claim_tax_documents('a3000000-0000-0000-0000-000000000001', false) as j) z)::text, 'شركة ب TEST-000001', $l$after the correction it goes again under the same number$l$);
select save_tax_answer(t_id('inv'), 'accepted', '<x/>', 'QR1', '[]', '{}');
select save_tax_answer(t_id('inv'), 'rejected', '<x/>', null, '[]', '{}');
insert into got select 2, claim_tax_documents('a3000000-0000-0000-0000-000000000001', false);
select t_text((select (j -> 0 ->> 'kind') || ' ' || (j #>> '{0,original,number}') || ' ' || (j -> 0 ->> 'reason') || ' ' || (j #>> '{0,seller,name}') from got where n = 2)::text, 'credit_note TEST-000001 Cold شركة ب', $l$now the credit note goes, and names its invoice$l$);

reset role;
select t_text((select status || qr from tax_documents where id = t_id('inv'))::text, 'acceptedQR1', $l$a late no does not replace a yes$l$);
select t_fails($q$select 1 from (select 1) z where t_rows($x$update tax_documents set total = 1 where id = t_id('inv')$x$) = 1$q$, '23514', $l$an accepted invoice never changes$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
do $$ declare v jsonb := jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1), jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 2)); begin
  perform refund_bill(t_id('w'), v, 'card', 'All', gen_random_uuid(), quote_refund(t_id('w'), v), 0, null, null); end $$;

reset role;
select t_text((select sum(total) filter (where kind = 'credit_note') = sum(total) filter (where kind = 'invoice') and sum(tax) filter (where kind = 'credit_note') = sum(tax) filter (where kind = 'invoice') from tax_documents)::text, 'true', $l$all credit notes together are exactly the invoice$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'live', 'sales', '42', 'my-client', 'my-secret');
select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'live', 'sales', '42');

reset role;
select t_text((select count(*) || ' ' || max(decrypted_secret::jsonb ->> 'secret_key') from vault.decrypted_secrets where name is distinct from 'hello_zen_timer_key')::text, '1 my-secret', $l$the keys are in the Vault, and stay when not typed again$l$);
select t_text((select count(*) from audit_log where action = 'tax_settings.updated' and (old_values::text || new_values::text) ~ 'my-')::text, '0', $l$the history never contains them$l$);

create function t_random_bill(i int) returns void language plpgsql as $$
declare v_items jsonb; v_order jsonb; v_bill jsonb; v_id uuid; r record; v jsonb;
begin
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000005","role":"authenticated","aal":"aal1"}', true);
  select jsonb_agg(jsonb_build_object('menu_id', 'a7000000-0000-0000-0000-000000000001', 'product_id', 'a5000000-0000-0000-0000-00000000000' || p, 'quantity', 1 + floor(random() * 7)::int))
  into v_items from unnest(array[2, 4]) p;
  v_order := place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', v_items, gen_random_uuid());
  v_bill := make_table_bill((select table_session_id from orders where id = (v_order ->> 'order_id')::uuid));
  v_id := (v_bill ->> 'id')::uuid;
  perform give_bill_discount(v_id, 'percent', round((random() * 9 + 0.5)::numeric, 1), 'x');
  perform give_bill_discount(v_id, 'amount', 0.133, 'y', (select order_item_id from authz.bill_lines((select b from bills b where b.id = v_id)) order by random() limit 1));
  v_bill := bill_details(v_id);
  perform take_payment(v_id, jsonb_build_object('method', 'card', 'amount', (v_bill ->> 'total')::numeric), (v_bill ->> 'total')::numeric, gen_random_uuid());
  -- Give back everything, one piece of each dish at a time.
  for r in select g from generate_series(1, 7) g loop
    select jsonb_agg(jsonb_build_object('order_item_id', order_item_id, 'quantity', 1)) into v from bill_items where bill_id = v_id and quantity >= r.g;
    continue when v is null;
    perform refund_bill(v_id, v, 'card', 'z', gen_random_uuid(), quote_refund(v_id, v), 0, null, null);
    set constraints all immediate; set constraints all deferred;
  end loop;
end $$;
do $$ begin for i in 1..25 loop perform t_random_bill(i); end loop; end $$;
select t_text((select bool_and(d.total = b.total) || ' ' || count(*) from tax_documents d join bills b on b.id = d.bill_id where kind = 'invoice' and mode = 'live')::text, 'true 25', $l$25 random bills: every invoice is exactly the bill$l$);
select t_text((select bool_and(s.t = d.total and s.x = d.tax) from tax_documents d join (select original_id, sum(total) as t, sum(tax) as x from tax_documents where kind = 'credit_note' group by 1) s on s.original_id = d.id where mode = 'live')::text, 'true', $l$and all their credit notes add up to it$l$);
select t_text((select bool_and((l ->> 'amount')::numeric = (l ->> 'quantity')::int * (l ->> 'price')::numeric - (l ->> 'discount')::numeric and abs((l ->> 'tax')::numeric - (l ->> 'amount')::numeric * 0.16) < 0.0001 and (l ->> 'discount')::numeric >= 0 and (l ->> 'amount')::numeric >= 0 and (l ->> 'tax')::numeric >= 0) from tax_documents, jsonb_array_elements(document -> 'lines') l)::text, 'true', $l$every line fits the formulas$l$);
select t_text((select bool_and(abs(d.total - r.amount) < 0.004) from tax_documents d join refunds r on r.id = d.refund_id)::text, 'true', $l$a credit note is the money given back, give or take a rounding$l$);
select t_text((select count(distinct counter) = max(counter) and min(counter) = 1 from tax_documents where mode = 'live')::text, 'true', $l$no gaps in the numbers$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role service_role;
select t_text((jsonb_array_length(claim_tax_documents('a3000000-0000-0000-0000-000000000001', false)))::text, '1', $l$a server without permission leaves live documents alone$l$);
insert into got select 3, claim_tax_documents('a3000000-0000-0000-0000-000000000001', true, 5);
select t_text((select jsonb_array_length(j) || ' ' || (j #>> '{0,keys,client_id}') || ' ' || (j -> 0 ->> 'number') from got where n = 3)::text, '5 my-client HZ-000001', $l$the server gets the keys$l$);

reset role;
update tax_documents set sent_at = now() - interval '3 minutes' where status = 'sending' and counter = 1 and mode = 'live';

reset role;
select set_config('request.jwt.claims', '', false);
set role service_role;
select t_text((select j -> 0 ->> 'number' from (select claim_tax_documents('a3000000-0000-0000-0000-000000000001', true, 1) as j) z)::text, 'HZ-000001', $l$an answer that never came is asked again$l$);

reset role;
set session_replication_role = replica; update branch_charge_rates set tax_percent = 6; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid()) ->> 'order_id');
select t_keep('b2', make_table_bill((select table_session_id from orders where id = t_id('o'))) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b2'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('b2')) ->> 'total')::numeric), (bill_details(t_id('b2')) ->> 'total')::numeric, gen_random_uuid());
select t_text(((bill_details(t_id('b2')) ->> 'status') || ' ' || (bill_details(t_id('b2')) #>> '{tax_documents,0,status}') || ' ' || (bill_details(t_id('b2')) #>> '{tax_documents,0,errors,0,code}'))::text, 'paid rejected tax_rate', $l$a rate JoFotara does not know: paid, but the invoice needs help$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'live', 'income', '42');

reset role;
set session_replication_role = replica; update branch_charge_rates set tax_percent = 16; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid()) ->> 'order_id');
select t_keep('b3', make_table_bill((select table_session_id from orders where id = t_id('o'))) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b3'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('b3')) ->> 'total')::numeric), (bill_details(t_id('b3')) ->> 'total')::numeric, gen_random_uuid());
select t_text(((bill_details(t_id('b3')) ->> 'status') || ' ' || (bill_details(t_id('b3')) #>> '{tax_documents,0,status}') || ' ' || (bill_details(t_id('b3')) #>> '{tax_documents,0,errors,0,code}'))::text, 'paid rejected tax_without_registration', $l$sales tax without registration is noticed$l$);

reset role;
set session_replication_role = replica; update branch_charge_rates set tax_percent = 0; set session_replication_role = origin;

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid()) ->> 'order_id');
select t_keep('b4', make_table_bill((select table_session_id from orders where id = t_id('o'))) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b4'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('b4')) ->> 'total')::numeric), (bill_details(t_id('b4')) ->> 'total')::numeric, gen_random_uuid());

reset role;
select t_text((select (document #> '{lines,0}') - 'order_item_id' - 'name' from tax_documents where bill_id = t_id('b4'))::text, '{"id": 1, "tax": 0.000000, "price": 2.475000, "amount": 2.475000, "discount": 0.000000, "quantity": 1}', $l$an income invoice has no tax fields$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select set_tax_settings('c1000000-0000-0000-0000-000000000001', 'off', 'sales', '42');

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid()) ->> 'order_id');
select t_keep('b5', make_table_bill((select table_session_id from orders where id = t_id('o'))) ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select take_payment(t_id('b5'), jsonb_build_object('method', 'card', 'amount', (bill_details(t_id('b5')) ->> 'total')::numeric), (bill_details(t_id('b5')) ->> 'total')::numeric, gen_random_uuid());
select t_text((jsonb_array_length(bill_details(t_id('b5')) -> 'tax_documents'))::text, '0', $l$switched off: no invoice$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
do $$ declare v jsonb; begin select jsonb_agg(jsonb_build_object('order_item_id', l -> 'order_item_id', 'quantity', 1)) into v from jsonb_array_elements(bill_details(t_id('b4')) -> 'lines') l; perform refund_bill(t_id('b4'), v, 'card', 'x', gen_random_uuid(), quote_refund(t_id('b4'), v), 0, null, null); end $$;
select t_text((bill_details(t_id('b4')) #>> '{tax_documents,1,kind}')::text, 'credit_note', $l$but a refund still corrects an invoice that was sent$l$);

reset role;
\o
\echo ALL TESTS PASSED
