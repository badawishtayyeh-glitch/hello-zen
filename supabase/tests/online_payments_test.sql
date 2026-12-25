-- Tests for migration 20261225170000_online_payments.sql
-- Checks paying online, held shares, late money, refunds to the card, and who
-- may do what (docs/phase-5/bills-and-payments-spec.md).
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
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select set_qr_ordering('a3000000-0000-0000-0000-000000000001', true);

reset role;
grant select, insert, update on public.t_ids, public.t_texts to service_role;
grant execute on all functions in schema public to service_role;
insert into legal_entities (id, customer_id, name_en, name_ar) values ('c1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A Foods', 'شركة أ');
update brands set legal_entity_id = 'c1000000-0000-0000-0000-000000000001' where id = 'a2000000-0000-0000-0000-000000000001';
insert into pager_counters (customer_id, brand_id, branch_id, name) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Coffee bar');
select t_keep_text('code', (select code from table_qr_codes where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null));
select t_keep_text('ccode', (select code from pager_counter_codes where replaced_at is null));
-- Start a try as the server function does (test-only).
create function public.t_start(k text, bill uuid, split jsonb, amount numeric, tip numeric, total numeric, name text, live boolean default false, order_no int default null)
returns jsonb language sql as $$
  with s as (select start_online_payment(t_text_of(k), bill, order_no, split, amount, tip, total, gen_random_uuid(), live, 'http://localhost') as x)
  select case when t_keep(name, x ->> 'id') = 'kept' then x end from s;
$$;
grant execute on function public.t_start(text, uuid, jsonb, numeric, numeric, numeric, text, boolean, int) to service_role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_keep_text('g', guest_scan(t_text_of('code')) ->> 'key');
select t_keep_text('h', guest_scan(t_text_of('code')) ->> 'key');
select t_keep_text('p', guest_scan(t_text_of('ccode')) ->> 'key');
select t_keep_text('x', guest_send(t_text_of('g'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid())::text);
select t_keep_text('x', guest_send(t_text_of('h'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":3}]', gen_random_uuid())::text);
select t_keep_text('x', guest_send(t_text_of('p'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":1}]', gen_random_uuid())::text);
select t_text((guest_online(t_text_of('g')) ->> 'offered')::text, 'false', $l$online payment is not offered before a company sets it up$l$);
select t_fails($q$select start_online_payment(t_text_of('g'), null, null, null, 1, 0, 1, gen_random_uuid(), false, 'x')$q$, '42501', $l$a guest cannot call start_online_payment$l$);
select t_fails($q$select save_online_result(gen_random_uuid(), 'paid', 'x', 1, 'JOD', null)$q$, '42501', $l$a guest cannot call save_online_result$l$);
select t_fails($q$select claim_online_work('a3000000-0000-0000-0000-000000000001', false)$q$, '42501', $l$a guest cannot call claim_online_work$l$);
select t_fails($q$select online_payment_for_server(gen_random_uuid())$q$, '42501', $l$a guest cannot call online_payment_for_server$l$);
select t_fails($q$select save_online_refund(gen_random_uuid(), 'done', null, null)$q$, '42501', $l$a guest cannot call save_online_refund$l$);
select t_fails($q$select save_online_page(gen_random_uuid(), 'a', 'b')$q$, '42501', $l$a guest cannot call save_online_page$l$);
select t_fails($q$select * from online_payments$q$, '42501', $l$or read the tries$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select t_start('g', null, null, 21.373, 0, 21.373, 'z')$q$, '23514', $l$no payment while it is off$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'practice')$q$, 'P0002', $l$a Branch Manager cannot set it up$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_fails($q$select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'practice')$q$, '42501', $l$nor a Group Manager$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'practice')$q$, 'P0002', $l$nor Customer B$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'test', '123')$q$, '22023', $l$a test account needs its key$l$);
select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'test', '123456', 'secret-one');
select t_fails($q$select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'test', '999')$q$, '22023', $l$another profile needs its own key$l$);
select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'live', '777', 'secret-live');
select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'test', '123456');
select t_text((select mode || test_profile_id || live_profile_id from online_payment_settings)::text, 'test123456777', $l$the settings are saved, each mode with its own account$l$);
select t_fails($q$select test_key_id from online_payment_settings$q$, '42501', $l$not even where the key is kept can be read$l$);
select t_text((select count(*) from audit_log where action = 'online_payment_settings.updated' and (new_values::text || coalesce(old_values::text, '')) ~ 'secret-')::text, '0', $l$no key in the history$l$);
select t_fails($q$select claim_online_work('a3000000-0000-0000-0000-000000000001', false)$q$, '42501', $l$an Owner cannot call the server tools$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_online(t_text_of('g')) - 'last')::text, '{"offered": true, "practice": true}', $l$now it is offered, marked as practice$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select t_start('g', null, null, 21.373, 0, 21.373, 'z', true)$q$, '23514', $l$a test account does not work on the live server$l$);
select t_fails($q$select t_start('g', null, null, 21.373, 0, 20, 'z')$q$, '23514', $l$the total must be the one on the screen$l$);
select t_fails($q$select t_start('g', null, null, 30, 0, 21.373, 'z')$q$, '23514', $l$not more than what is left$l$);
reset role;
select t_text((select count(*) from bills)::text, '0', $l$a refused try leaves no bill behind$l$);
reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;

reset role;
select t_keep('platter', id::text) from order_items where product_id = 'a5000000-0000-0000-0000-000000000004' and status = 'sent';
select t_keep('coffee', id::text) from order_items where product_id = 'a5000000-0000-0000-0000-000000000002';

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text(((t_start('g', null, jsonb_build_object('way', 'items', 'shares', jsonb_build_array(jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)))), 12.760, 1.276, 21.373, 'a1')) - 'id' - 'return_to' - 'branch_id' - 'title')::text, '{"held": true, "mode": "test", "over": false, "total": 14.036, "status": "starting", "currency": "JOD", "page_url": null, "tran_ref": null, "profile_id": "123456", "server_key": "secret-one"}', $l$a guest pays for one dish; the server gets the account of the test mode$l$);

reset role;
select t_keep('b1', id::text) from bills;
select t_text((select status || bill_no from bills)::text, 'paying1', $l$starting to pay fixes the bill$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select save_online_page(t_id('a1'), 'TST1', 'https://pay/1');

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_online(t_text_of('g')) -> 'last' ->> 'state')::text, 'waiting', $l$the phone sees that its payment is waiting$l$);
select t_eq((select count(*) from (select guest_online(t_text_of('h')) ->> 'last' as l) z where l is null), 1, $l$another phone does not$l$);
select t_text((select (x -> 'left')::text || (x -> 'held') || (x ->> 'held_items' like '%: 1}') from (select guest_bill(t_text_of('h')) -> 'bills' -> 0 as x) z)::text, '8.61312.760true', $l$the others see what is left, and which dish is held$l$);
select t_fails($q$select guest_split_bill(t_text_of('h'), t_id('b1'), jsonb_build_object('way', 'items', 'shares', jsonb_build_array(jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)))))$q$, '23514', $l$a held dish cannot be chosen by another guest$l$);
select t_text((guest_split_bill(t_text_of('h'), t_id('b1'), '{"way": "equal", "people": 2}') ->> 'total')::text, '8.613', $l$an equal split is of what is not held$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select online_payment_for_server(t_id('a1'), t_text_of('h'))$q$, 'P0002', $l$another phone cannot ask about it$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select take_payment(t_id('b1'), '{"method": "card", "amount": 21.373}', 21.373, gen_random_uuid())$q$, '23514', $l$a cashier cannot take the held share$l$);
select t_fails($q$select cancel_bill(t_id('b1'))$q$, '23514', $l$the bill cannot be taken apart meanwhile$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select close_uncollected_bill(t_id('b1'), 'x')$q$, '23514', $l$or written off$l$);
select t_text((select bill_details(t_id('b1')) -> 'online_now' -> 0 ->> 'amount')::text, '12.760', $l$staff see that someone is paying$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_keep('x', '00000000-0000-0000-0000-000000000000') where take_payment(t_id('b1'), '{"method": "card", "amount": 8}', 21.373, gen_random_uuid()) is not null;

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((save_online_result(t_id('a1'), 'unknown', null, null, null, null))::text, 'open', $l$no clear answer changes nothing$l$);
select t_text((save_online_result(t_id('a1'), 'paid', 'TST1', 14.036, 'JOD', 'Authorised'))::text, 'paid', $l$PayTabs confirms$l$);
select t_text((save_online_result(t_id('a1'), 'paid', 'TST1', 14.036, 'JOD', 'Authorised'))::text, 'paid', $l$the same message again$l$);
select t_text((save_online_result(t_id('a1'), 'failed', 'TST1', 14.036, 'JOD', 'x'))::text, 'paid', $l$a late no changes nothing$l$);

reset role;
select t_text((select string_agg(method || amount || '+' || tip, ' ' order by created_at) from payments)::text, 'card8+0 online12.760+1.276', $l$is one payment with its tip$l$);
select t_text((select order_item_id = t_id('platter') and quantity = 1 from payment_items)::text, 'true', $l$for that dish$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_online(t_text_of('g')) -> 'last' ->> 'state')::text, 'paid', $l$the phone is told$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('h', t_id('b1'), null, 0.613, 0, 21.373, 'a2') ->> 'id');

reset role;
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select release_online_payment(t_id('a2'))$q$, '42501', $l$a waiter cannot let a share go$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select release_online_payment(t_id('a2'))$q$, 'P0002', $l$nor a cashier elsewhere$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select release_online_payment(t_id('a2'));
select t_keep('x', (take_payment(t_id('b1'), '{"method": "card", "amount": 0.613}', 21.373, gen_random_uuid()) ->> 'id'));
select t_text((bill_details(t_id('b1')) ->> 'status')::text, 'paid', $l$after letting it go, the cashier takes the rest$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((jsonb_array_length(claim_online_work('a3000000-0000-0000-0000-000000000001', true) -> 'payments'))::text, '0', $l$the live server does not touch test payments$l$);
select t_text((claim_online_work('a3000000-0000-0000-0000-000000000001', false) -> 'payments' -> 0 ->> 'id' = t_id('a2')::text)::text, 'true', $l$a try that was let go is still checked$l$);
select t_text((jsonb_array_length(claim_online_work('a3000000-0000-0000-0000-000000000001', false) -> 'payments'))::text, '0', $l$by one caller at a time$l$);
select t_text((save_online_result(t_id('a2'), 'paid', 'TST2', 0.613, 'JOD', 'Authorised'))::text, 'extra', $l$money that comes too late is not kept$l$);

reset role;
select t_text((select count(*) from payments where method = 'online')::text, '1', $l$it is no payment$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_online(t_text_of('h')) -> 'last' ->> 'state')::text, 'returned', $l$the guest is told that it goes back$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((select (r - 'id')::text from (select claim_online_work('a3000000-0000-0000-0000-000000000001', false) -> 'refunds' -> 0 as r) z)::text, '{"mode": "test", "again": false, "amount": 0.613, "currency": "JOD", "tran_ref": "TST2", "profile_id": "123456", "server_key": "secret-one"}', $l$and goes back by itself$l$);

reset role;
select t_keep('r1', id::text) from online_refunds;

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select save_online_refund(t_id('r1'), 'unknown', null, 'no answer');

reset role;
update online_refunds set next_try_at = now();

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((claim_online_work('a3000000-0000-0000-0000-000000000001', false) -> 'refunds' -> 0 ->> 'again')::text, 'true', $l$a second attempt is marked, to ask first$l$);
select save_online_refund(t_id('r1'), 'failed', null, 'Card expired');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select settle_online_refund(t_id('r1'), 'cash')$q$, '42501', $l$a cashier cannot settle a refund$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((open_online_payments('a3000000-0000-0000-0000-000000000001') -> 'refunds' -> 0 ->> 'message')::text, 'Card expired', $l$the manager sees why it failed$l$);
select t_fails($q$select settle_online_refund(t_id('r1'), ' ')$q$, '22023', $l$settling needs a note$l$);
select settle_online_refund(t_id('r1'), 'Given in the PayTabs dashboard');
select t_text((jsonb_array_length(open_online_payments('a3000000-0000-0000-0000-000000000001') -> 'refunds'))::text, '0', $l$settled$l$);
select t_fails($q$select settle_online_refund(gen_random_uuid(), 'x')$q$, 'P0002', $l$an unknown refund$l$);
select t_fails($q$select refund_bill(t_id('b1'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('coffee'), 'quantity', 3)) || jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'online', 'x', gen_random_uuid(), 21.373)$q$, '23514', $l$not more online than came in online$l$);
select t_fails($q$select refund_bill(t_id('b1'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'cash', 'x', gen_random_uuid(), 12.760)$q$, '23514', $l$online money never goes back as cash$l$);
select t_keep('x', refund_bill(t_id('b1'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter'), 'quantity', 1)), 'online', 'Cold', gen_random_uuid(), 12.760, 1) ->> 'id');
select t_text((bill_details(t_id('b1')) -> 'refunds' -> 0 ->> 'online')::text, 'waiting', $l$the refund waits for PayTabs$l$);
select t_fails($q$select refund_bill(t_id('b1'), null, 'online', 'x', gen_random_uuid(), 0, 1)$q$, '23514', $l$nor more tip than there was$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((select (r ->> 'amount') || (r ->> 'tran_ref') from (select claim_online_work('a3000000-0000-0000-0000-000000000001', false) -> 'refunds' -> 0 as r) z)::text, '13.760TST1', $l$it goes to the card that paid$l$);

reset role;
select t_keep('r2', id::text) from online_refunds where reason = 'refund';

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select save_online_refund(t_id('r2'), 'done', 'TST3', null);
select save_online_refund(t_id('r2'), 'failed', 'TST3', null);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('b1')) -> 'refunds' -> 0 ->> 'online')::text, 'done', $l$a finished refund stays finished$l$);
select free_table(id, true) from table_sessions where closed_at is null;

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_keep_text('g', guest_scan(t_text_of('code')) ->> 'key');
select t_keep_text('x', guest_send(t_text_of('g'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000004","quantity":2}]', gen_random_uuid())::text);
select t_keep_text('h', guest_scan(t_text_of('code')) ->> 'key');

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('g', null, null, 10, 0, 25.520, 'a3') ->> 'id');

reset role;
select t_keep('b2', bill_id::text) from online_payments where id = t_id('a3');

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((save_online_result(t_id('a3'), 'paid', 'TST4', 1, 'JOD', 'ok'))::text, 'problem', $l$another amount than asked is no payment$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((open_online_payments('a3000000-0000-0000-0000-000000000001') -> 'problems' -> 0 ->> 'tran_ref')::text, 'TST4', $l$but the manager sees it$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('g', t_id('b2'), null, 10, 1, 25.520, 'a4') ->> 'id');
select t_text((save_online_result(t_id('a4'), 'failed', null, null, null, 'Declined'))::text, 'failed', $l$a refused card$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_online(t_text_of('g')) -> 'last' ->> 'state')::text, 'failed', $l$the phone is told$l$);
select t_text((guest_bill(t_text_of('h')) -> 'bills' -> 0 ->> 'left')::text, '25.520', $l$and the share is free at once$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('g', t_id('b2'), null, 10, 1, 25.520, 'a5') ->> 'id');
select t_keep('x', t_start('g', t_id('b2'), null, 11, 1, 25.520, 'a6') ->> 'id');

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_bill(t_text_of('h')) -> 'bills' -> 0 ->> 'held')::text, '11', $l$a new try replaces the one before$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_text((save_online_result(t_id('a5'), 'paid', 'TST5', 11, 'JOD', 'ok'))::text, 'paid', $l$if the first page was paid after all and there is room, it counts$l$);
select t_text((save_online_result(t_id('a6'), 'paid', 'TST6', 12, 'JOD', 'ok'))::text, 'paid', $l$so does the second$l$);

reset role;
select t_keep('p5', payment_id::text) from online_payments where id = t_id('a5');

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select undo_payment(t_id('p5'), 'Mistake')$q$, '42501', $l$a cashier cannot undo an online payment$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep('x', undo_payment(t_id('p5'), 'Mistake') ->> 'id');
select t_text((bill_details(t_id('b2')) ->> 'left')::text, '14.520', $l$a manager can, and it is open again$l$);

reset role;
select t_text((select amount || reason from online_refunds where online_payment_id = t_id('a5'))::text, '11undone', $l$all of it goes back, with the tip$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('h', t_id('b2'), null, 14.520, 0, 25.520, 'a7') ->> 'id');
select t_text((save_online_result(t_id('a7'), 'paid', 'TST7', 14.520, 'JOD', 'ok'))::text, 'paid', $l$the last online payment$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((bill_details(t_id('b2')) ->> 'status')::text, 'paid', $l$closes the bill$l$);

reset role;
select t_keep('platter2', order_item_id::text) from bill_items where bill_id = t_id('b2');

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep('x', refund_bill(t_id('b2'), jsonb_build_array(jsonb_build_object('order_item_id', t_id('platter2'), 'quantity', 2)), 'online', 'All bad', gen_random_uuid(), 25.520) ->> 'id');

reset role;
select t_text((select string_agg(r.amount || a.tran_ref, ' ' order by r.amount desc) from online_refunds r join online_payments a on a.id = r.online_payment_id where r.refund_id is not null and a.bill_id = t_id('b2'))::text, '14.520TST7 11.000TST6', $l$a refund is shared out over the cards, the largest first$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_keep_text('x', guest_send(t_text_of('g'), '[{"menu_id":"a7000000-0000-0000-0000-000000000001","product_id":"a5000000-0000-0000-0000-000000000002","quantity":1}]', gen_random_uuid())::text);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('g', null, null, 2.871, 0, 2.871, 'a8') ->> 'id');

reset role;
update online_payments set expires_at = now() - interval '1 minute' where id = t_id('a8');

reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', false);
set role anon;
select t_text((guest_bill(t_text_of('h')) -> 'bills' -> 1 ->> 'left')::text, '2.871', $l$after twelve minutes the share is free by itself$l$);
select t_text((guest_online(t_text_of('g')) -> 'last' ->> 'state')::text, 'checking', $l$and the phone says it is still being checked$l$);
select guest_stop_online(t_text_of('g'));

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
reset role;
select t_keep_text('ono', order_no::text) from orders where source = 'pager';

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select t_start('p', null, null, 5, 0, 12.760, 'c1', false, t_text_of('ono')::int)$q$, '23514', $l$a counter order is paid whole$l$);
select t_fails($q$select t_start('p', null, null, 12.760, 0, 12.760, 'c1', false, 99)$q$, 'P0002', $l$only an order of this phone$l$);

reset role;

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_keep('x', t_start('p', null, null, 12.760, 0, 12.760, 'c1', false, t_text_of('ono')::int) ->> 'id');
select t_text((save_online_result(t_id('c1'), 'paid', 'TST8', 12.760, 'JOD', 'ok'))::text, 'paid', $l$a guest pays at the counter on the phone$l$);

reset role;
select t_text((select string_agg(distinct i.status, ',') from order_items i join orders o on o.id = i.order_id where o.source = 'pager' and o.paid_at is not null)::text, 'sent', $l$and the kitchen starts$l$);

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select t_start('p', null, null, 12.760, 0, 12.760, 'c2', false, t_text_of('ono')::int)$q$, '23514', $l$not twice$l$);
select t_fails($q$select start_online_payment('nope', null, null, null, 1, 0, 1, gen_random_uuid(), false, 'x')$q$, '42501', $l$an unknown phone$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select set_online_payment_settings('c1000000-0000-0000-0000-000000000001', 'live', '777');

reset role;
select set_config('request.jwt.claims', '{"role": "service_role"}', false);
set role service_role;
select t_fails($q$select t_start('g', null, null, 2.871, 0, 2.871, 'z')$q$, '23514', $l$a live account is refused on this server$l$);

reset role;
revoke all on t_ids, t_texts from service_role;

\o
\echo ALL TESTS PASSED
