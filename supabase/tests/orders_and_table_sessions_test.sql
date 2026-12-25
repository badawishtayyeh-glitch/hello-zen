-- Tests for migration 20261224090000_orders_and_table_sessions.sql
-- Checks prices, sessions, order numbers, double sending and who may do what
-- (docs/phase-4/ordering-and-kitchen-spec.md). All branches are in Amman.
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

set client_min_messages = notice;

reset role;
-- brandmgr
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((publish_menu('a7000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$the menu is published$l$);
select t_text((publish_menu('a7000000-0000-0000-0000-000000000002') is not null)::text, 'true', $l$and a second menu for other hours$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]')$q$, '23514', $l$a branch without rates cannot take orders$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16) is not null)::text, 'true', $l$the Owner sets 10% and 16%$l$);
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000002', 0, 0) is not null)::text, 'true', $l$and 0% at A2$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(branch_order_menu('a3000000-0000-0000-0000-000000000001')), 2, $l$staff see both menus$l$);
select t_text((branch_order_menu('a3000000-0000-0000-0000-000000000001') #>> '{0,active_now}'), 'true', $l$the all day menu is active$l$);
select t_eq((select count(*) from jsonb_array_elements(branch_order_menu('a3000000-0000-0000-0000-000000000001')) m where not (m ->> 'active_now')::boolean), 1, $l$the other one is not$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}]') ->> 'total'), '12.760', $l$10.000 of food with 10% and 16% is exactly 12.760$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000002", "a8000000-0000-0000-0000-000000000003"]}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]') ->> 'subtotal'), '16.250', $l$options and quantities are added up$l$);
select t_eq((select count(*) from orders where true), 0, $l$a quote saves nothing$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[]')$q$, '22023', $l$an empty order is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1}]')$q$, '22023', $l$a required option must be chosen$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000002"]}]')$q$, '22023', $l$one size only$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003", "a8000000-0000-0000-0000-000000000004", "a8000000-0000-0000-0000-000000000005"]}]')$q$, '22023', $l$no more extras than allowed$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003", "a8000000-0000-0000-0000-000000000003"]}]')$q$, '22023', $l$the same option twice is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000003"]}]')$q$, '22023', $l$an option of another dish is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 0}]')$q$, '22023', $l$a quantity of 0 is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 100}]')$q$, '22023', $l$a quantity of 100 is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1, "note": "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}]')$q$, '22023', $l$a very long note is refused$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000003", "quantity": 1}]')$q$, '22023', $l$a dish must be on the menu it is ordered from$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000002", "product_id": "a5000000-0000-0000-0000-000000000003", "quantity": 1}]') ->> 'subtotal'), '1.000', $l$staff can sell from a menu outside its hours$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1, "price": 0.001, "unit_price": 0.001, "line_total": 0}]') ->> 'total'), '12.760', $l$a price sent by a phone is ignored$l$);
select t_keep('o1', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000002", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000001') ->> 'order_id');
select t_text((select order_no::text from orders where id = t_id('o1')), '1', $l$the first order of the day is number 1$l$);
select t_eq((select count(*) from order_items where order_id = t_id('o1')), 2, $l$two lines$l$);
select t_text((select line_total::text from order_items where order_id = t_id('o1') and line_no = 1), '14.000', $l$2 x (5.000 + 1.500 + 0.500)$l$);
select t_eq((select count(*) from order_item_options where order_id = t_id('o1')), 2, $l$two chosen options$l$);
select t_text((select note from order_items where order_id = t_id('o1') and line_no = 1), 'no onions', $l$the note is kept$l$);
select t_text((select total::text from order_batches where order_id = t_id('o1')), '20.735', $l$16.250 + 1.625 + 2.860 = 20.735$l$);
select t_text((select s.name_en from order_items i join kitchen_stations s on s.id = i.station_id where i.order_id = t_id('o1') and line_no = 1), 'Main Kitchen', $l$the burger goes to the main station$l$);
select t_text((select s.name_en from order_items i join kitchen_stations s on s.id = i.station_id where i.order_id = t_id('o1') and line_no = 2), 'Bar', $l$the coffee goes to the Bar$l$);
select t_text((place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000002", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000001') ->> 'order_no'), '1', $l$sending twice gives the same answer$l$);
select t_eq((select count(*) from order_batches where true), 1, $l$and saves one batch$l$);
select t_keep('o2', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000002', null, 'Sara') ->> 'order_id');
select t_text((select order_no::text from orders where id = t_id('o2')), '2', $l$a second order at the same table is number 2$l$);
select t_eq((select count(*) from table_sessions where true), 1, $l$both orders share one table session$l$);
select t_text((select guest_name from orders where id = t_id('o2')), 'Sara', $l$a guest name is kept$l$);
select t_text((place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000003', t_id('o1')) ->> 'batch_no'), '2', $l$ordering again adds a batch to the same order$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}]', '5b000000-0000-0000-0000-000000000004', null, null, 12.000)$q$, '23514', $l$if the total changed since it was shown, nothing is sent$l$);
select t_text((place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}]', '5b000000-0000-0000-0000-000000000004', null, null, 12.76) ->> 'order_no'), '3', $l$with the right total it is sent, and no number was lost$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000003', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000005')$q$, '23514', $l$a table out of use cannot order$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000004', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000005')$q$, 'P0002', $l$a table of another branch cannot be used$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000005', t_id('o1'))$q$, '22023', $l$an order cannot be continued at another table$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000002', 'd2000000-0000-0000-0000-000000000004', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000005')$q$, 'P0002', $l$a waiter of A1 cannot order at A2$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', null)$q$, '22023', $l$a submission id is required$l$);
select t_fails($q$select free_table((select table_session_id from orders where id = t_id('o1')))$q$, '23514', $l$staff are warned about items not served yet$l$);
select t_fails($q$select move_table_session((select table_session_id from orders where id = t_id('o1')), 'd2000000-0000-0000-0000-000000000002')$q$, '23514', $l$guests cannot move to a table with guests$l$);
select t_fails($q$select 1 from t_rows('delete from table_sessions')$q$, '42501', $l$the app cannot delete from table_sessions$l$);
select t_fails($q$select 1 from t_rows('delete from orders')$q$, '42501', $l$the app cannot delete from orders$l$);
select t_fails($q$select 1 from t_rows('delete from order_batches')$q$, '42501', $l$the app cannot delete from order_batches$l$);
select t_fails($q$select 1 from t_rows('delete from order_items')$q$, '42501', $l$the app cannot delete from order_items$l$);
select t_fails($q$select 1 from t_rows('delete from order_item_options')$q$, '42501', $l$the app cannot delete from order_item_options$l$);
select t_fails($q$select 1 from t_rows('delete from order_events')$q$, '42501', $l$the app cannot delete from order_events$l$);
select t_fails($q$select 1 from t_rows('update order_items set unit_price = 0')$q$, '42501', $l$or change a price$l$);
select t_fails($q$select 1 from order_counters$q$, '42501', $l$or see the counters$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_eq((select count(*) from orders where true), 3, $l$kitchen staff see the orders of their branch$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000006')$q$, '42501', $l$but cannot take orders$l$);
select t_fails($q$select free_table((select table_session_id from orders where id = t_id('o1')), true)$q$, '42501', $l$or free a table$l$);

reset role;
-- groupmgr
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_eq((select count(*) from orders where true), 3, $l$a Group Manager sees orders$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000006')$q$, '42501', $l$but cannot take them$l$);

reset role;
-- cashier3
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_eq((select count(*) from orders where true) + (select count(*) from order_items where true) + (select count(*) from order_events where true) + (select count(*) from table_sessions where true), 0, $l$staff of another branch see nothing$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_eq((select count(*) from orders where true) + (select count(*) from order_batches where true) + (select count(*) from order_items where true) + (select count(*) from order_item_options where true) + (select count(*) from order_events where true) + (select count(*) from table_sessions where true), 0, $l$Customer B sees nothing of Customer A$l$);
select t_fails($q$select branch_order_menu('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$or its menu$l$);
select t_fails($q$select free_table(t_id('o1'))$q$, 'P0002', $l$an invented session is not found$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000001')$q$, '22023', $l$someone else cannot reuse a submission id$l$);
select t_fails($q$select 1 from t_rows($x$update dining_tables set archived_at = now() where id = 'd2000000-0000-0000-0000-000000000001'$x$)$q$, '23514', $l$a table with guests cannot be archived$l$);
select t_eq(t_rows($q$insert into branch_item_states (customer_id, brand_id, branch_id, product_id, sold_out) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', true)$q$), 1, $l$coffee is sold out$l$);
select t_eq(t_rows($q$insert into branch_item_states (customer_id, brand_id, branch_id, product_id, hidden) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000004', true)$q$), 1, $l$the platter is hidden$l$);
select t_eq(t_rows($q$insert into branch_item_states (customer_id, brand_id, branch_id, option_id, sold_out) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000003', true)$q$), 1, $l$cheese is sold out$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000007')$q$, '23514', $l$a sold out dish is refused$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003"]}]', '5b000000-0000-0000-0000-000000000007')$q$, '23514', $l$a sold out option is refused$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}]', '5b000000-0000-0000-0000-000000000007')$q$, '22023', $l$a hidden dish is refused$l$);
select t_eq((select count(*) from jsonb_path_query(branch_order_menu('a3000000-0000-0000-0000-000000000001'), '$[*].sections[*].items[*] ? (@.sold_out == true)')), 1, $l$the menu marks the sold out dish$l$);
select t_eq((select count(*) from jsonb_path_query(branch_order_menu('a3000000-0000-0000-0000-000000000001'), '$[*].sections[*].items[*] ? (@.product_id == "a5000000-0000-0000-0000-000000000004")')), 0, $l$and leaves out the hidden one$l$);

reset role;
-- brandmgr
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((quote_order('a3000000-0000-0000-0000-000000000002', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]') ->> 'total'), '6.000', $l$A2 uses its own approved price$l$);
select t_eq(t_rows($q$update products set price = 9.000, name_en = 'New burger' where id = 'a5000000-0000-0000-0000-000000000001'$q$), 1, $l$the brand changes the burger$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]') ->> 'subtotal'), '5.000', $l$nothing changes before publishing$l$);
select t_text((publish_menu('a7000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$it is published$l$);
select t_text((quote_order('a3000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]') ->> 'subtotal'), '9.000', $l$new orders use the new price$l$);
select t_text((select name_en || ' ' || unit_price from order_items where order_id = t_id('o1') and line_no = 1 order by created_at limit 1), 'Burger 5.000', $l$orders already sent keep the old name and price$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 5, 8) is not null)::text, 'true', $l$the Owner changes the rates$l$);
select t_text((select service_percent || ' ' || tax_percent from order_batches where order_id = t_id('o1') and batch_no = 1), '10 16', $l$a sent batch keeps its rates$l$);
select t_text((select currency_decimals('JOD') || ' ' || currency_decimals('USD')), '3 2', $l$currency decimals$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_settle((select table_session_id from orders where id = t_id('o1')));
select t_text((free_table((select table_session_id from orders where id = t_id('o1')), true))::text, '', $l$staff free the table anyway$l$);
select t_fails($q$select free_table((select table_session_id from orders where id = t_id('o1')), true)$q$, '22023', $l$it cannot be freed twice$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000008', t_id('o1'))$q$, '22023', $l$an old order cannot be continued after the table was freed$l$);
select t_text(move_table_session((select id from table_sessions where table_id = 'd2000000-0000-0000-0000-000000000002' and closed_at is null), 'd2000000-0000-0000-0000-000000000001')::text, '', $l$the guests of T2 move to T1$l$);
select t_text((select t.name from orders o join table_sessions s on s.id = o.table_session_id join dining_tables t on t.id = s.table_id where o.order_no = 3), 'T1', $l$their order moves with them$l$);
select t_eq((select count(*) from order_events where event in ('session_opened', 'table_freed', 'table_moved') and (event = 'session_opened' or actor_user_id = '00000000-0000-0000-0000-000000000013')), 4, $l$the history shows who did it$l$);

reset role;
-- Yesterday's forgotten session
alter table orders disable trigger orders_protect;
update table_sessions set business_date = business_date - 1 where closed_at is null;
update orders set business_date = business_date - 1;
delete from order_counters;
alter table orders enable trigger orders_protect;

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o3', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000009') ->> 'order_id');
select t_text((select order_no::text from orders where id = t_id('o3')), '1', $l$numbers start at 1 again on a new working day$l$);
select t_eq((select count(*) from table_sessions where close_reason = 'day_ended'), 1, $l$yesterday's session was closed by itself$l$);
select t_eq((select count(*) from table_sessions where closed_at is null), 1, $l$and a new one is open$l$);

reset role;
select t_text((authz.business_date('Asia/Amman', '2026-12-24 22:30+00'))::text, '2026-12-24', $l$00:30 at night still belongs to the evening before$l$);
select t_text((authz.business_date('Asia/Amman', '2026-12-25 02:00+00'))::text, '2026-12-25', $l$05:00 starts a new working day$l$);
select t_fails($q$delete from orders$q$, '42501', $l$not even the database owner deletes from orders$l$);
select t_fails($q$delete from order_batches$q$, '42501', $l$not even the database owner deletes from order_batches$l$);
select t_fails($q$delete from order_items$q$, '42501', $l$not even the database owner deletes from order_items$l$);
select t_fails($q$delete from order_item_options$q$, '42501', $l$not even the database owner deletes from order_item_options$l$);
select t_fails($q$delete from order_events$q$, '42501', $l$not even the database owner deletes from order_events$l$);
select t_fails($q$update order_items set unit_price = 1$q$, '42501', $l$or changes a sent price$l$);
select t_fails($q$update order_batches set total = 1$q$, '42501', $l$or a sent total$l$);
select t_eq(t_rows($q$update order_items set status = 'preparing' where line_no = 2$q$), 1, $l$an item's step can move on$l$);
delete from assignments where user_id = '00000000-0000-0000-0000-000000000013';
select t_eq(t_rows($q$delete from auth.users where id = '00000000-0000-0000-0000-000000000013'$q$), 1, $l$a login can be deleted, its orders stay$l$);
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_eq(least((select count(*) from orders where true), 1), 1, $l$a suspended customer still sees its orders$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000010')$q$, '42501', $l$but cannot take new ones$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select * from table_sessions$q$, '42501', $l$visitors cannot read table_sessions$l$);
select t_fails($q$select * from orders$q$, '42501', $l$visitors cannot read orders$l$);
select t_fails($q$select * from order_batches$q$, '42501', $l$visitors cannot read order_batches$l$);
select t_fails($q$select * from order_items$q$, '42501', $l$visitors cannot read order_items$l$);
select t_fails($q$select * from order_item_options$q$, '42501', $l$visitors cannot read order_item_options$l$);
select t_fails($q$select * from order_events$q$, '42501', $l$visitors cannot read order_events$l$);
select t_fails($q$select * from order_counters$q$, '42501', $l$visitors cannot read order_counters$l$);
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000011')$q$, '42501', $l$or order$l$);
select t_fails($q$select branch_order_menu('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or read the menu$l$);
select t_fails($q$select quote_order('a3000000-0000-0000-0000-000000000001', '[]')$q$, '42501', $l$or ask for prices$l$);
reset role;

-- Live updates: only the history of orders is announced, under its own access rule.
select t_text((select string_agg(tablename, ',') from pg_publication_tables where pubname = 'supabase_realtime'), 'order_events', $l$Realtime announces order_events and nothing else$l$);
