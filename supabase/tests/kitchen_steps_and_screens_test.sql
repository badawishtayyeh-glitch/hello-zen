-- Tests for migration 20261224100000_kitchen_steps_and_screens.sql
-- Checks kitchen steps, cancelling, sold out and paired screens
-- (docs/phase-4/ordering-and-kitchen-spec.md).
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

set client_min_messages = notice;

reset role;
-- brandmgr
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((publish_menu('a7000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$the menu is published$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16) is not null)::text, 'true', $l$rates are set$l$);
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000002', 10, 16) is not null)::text, 'true', $l$also at A2$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o1', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000001') ->> 'order_id');
select t_keep('burger', id::text) from order_items where line_no = 1;
select t_keep('coffee', id::text) from order_items where line_no = 2;
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 2, $l$the kitchen has two items$l$);
select t_text((kitchen_items('a3000000-0000-0000-0000-000000000001') #>> '{0,note}'), 'no onions', $l$with the note$l$);
select t_text((kitchen_items('a3000000-0000-0000-0000-000000000001') #>> '{0,options,1,name_en}'), 'Cheese', $l$and the options$l$);
select t_text((kitchen_items('a3000000-0000-0000-0000-000000000001') #>> '{0,table_name}'), 'T1', $l$and the table$l$);
select t_text((kitchen_items('a3000000-0000-0000-0000-000000000001')::text like '%price%')::text, 'false', $l$but no prices$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000001')), 1, $l$the Bar has only the coffee$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'sent', 'preparing')$q$, '42501', $l$a waiter cannot start cooking$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, '23514', $l$or serve what is not ready$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_text((move_order_items(array[t_id('burger')], 'sent', 'preparing'))::text, '', $l$the kitchen starts the burger$l$);
select t_text((move_order_items(array[t_id('burger')], 'sent', 'preparing'))::text, '', $l$tapping twice is harmless$l$);
select t_eq((select count(*) from order_events where event = 'item_moved'), 1, $l$and is recorded once$l$);
select t_fails($q$select move_order_items(array[t_id('coffee')], 'preparing', 'ready')$q$, '23514', $l$a step from an old picture of the item is refused$l$);
select t_fails($q$select move_order_items(array[t_id('coffee')], 'sent', 'ready')$q$, '22023', $l$steps cannot be skipped$l$);
select t_fails($q$select move_order_items(array[t_id('coffee')], 'sent', 'cancelled')$q$, '22023', $l$moving is not a way to cancel$l$);
select t_fails($q$select move_order_items(array[t_id('coffee')], 'sent', 'served')$q$, '22023', $l$or to serve early$l$);
select t_text((move_order_items(array[t_id('burger')], 'preparing', 'sent'))::text, '', $l$a wrong tap can be undone$l$);
select t_text((move_order_items(array[t_id('burger')], 'sent', 'preparing'))::text, '', $l$and done again$l$);
select t_text((move_order_items(array[t_id('burger')], 'preparing', 'ready'))::text, '', $l$the burger is ready$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, '42501', $l$kitchen staff do not serve$l$);
select t_fails($q$select cancel_order_items(array[t_id('coffee')], 'x')$q$, '42501', $l$or cancel$l$);
select t_fails($q$select move_order_items(array[]::uuid[], 'sent', 'preparing')$q$, 'P0002', $l$an empty list is refused$l$);
select t_fails($q$select move_order_items(array[gen_random_uuid()], 'sent', 'preparing')$q$, 'P0002', $l$an invented item is not found$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select cancel_order_items(array[t_id('burger')], 'Changed mind')$q$, '42501', $l$a waiter cannot cancel what the kitchen started$l$);
select t_fails($q$select cancel_order_items(array[t_id('coffee'), t_id('burger')], 'Changed mind')$q$, '42501', $l$and a mixed list changes nothing$l$);
select t_text((select status from order_items where id = t_id('coffee')), 'sent', $l$the coffee is still sent$l$);
select t_fails($q$select cancel_order_items(array[t_id('coffee')], '  ')$q$, '22023', $l$a reason is needed$l$);
select t_fails($q$select cancel_order_items(array[t_id('coffee')], repeat('x', 201))$q$, '22023', $l$of reasonable length$l$);
select t_text((cancel_order_items(array[t_id('coffee')], 'Changed mind'))::text, '', $l$a waiter cancels what is only sent$l$);
select t_text((cancel_order_items(array[t_id('coffee')], 'Again'))::text, '', $l$cancelling twice is harmless$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 2, $l$the kitchen still sees the cancelled item for a moment$l$);
select t_text((move_order_items(array[t_id('burger')], 'ready', 'served'))::text, '', $l$the waiter serves the burger$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 1, $l$served items leave the kitchen$l$);
select t_text((move_order_items(array[t_id('burger')], 'served', 'ready'))::text, '', $l$serving can be undone too$l$);

reset role;
-- groupmgr
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, '42501', $l$a Group Manager only looks$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 2, $l$and can look$l$);

reset role;
-- cashier3
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_fails($q$select kitchen_items('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$staff of another branch see no kitchen$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, 'P0002', $l$and find no items$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select kitchen_items('a3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$Customer B sees no kitchen of Customer A$l$);
select t_fails($q$select cancel_order_items(array[t_id('burger')], 'x')$q$, 'P0002', $l$and cancels nothing$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select move_order_items(array[t_id('coffee')], 'cancelled', 'sent')$q$, '22023', $l$a cancelled item stays cancelled$l$);
select t_fails($q$select move_order_items(array[t_id('coffee')], 'sent', 'preparing')$q$, '23514', $l$the kitchen cannot start it$l$);
select t_fails($q$select cancel_order_items(array[t_id('burger')])$q$, '22023', $l$a manager needs a reason too$l$);
select t_text((cancel_order_items(array[t_id('burger')], 'Dropped'))::text, '', $l$a Branch Manager cancels a started item$l$);
reset role;
select t_eq((select count(*) from audit_log where action = 'order_item.cancelled'), 2, $l$both cancellations are in the audit log$l$);
select t_text((select new_values ->> 'reason' from audit_log where action = 'order_item.cancelled' order by id desc limit 1), 'Dropped', $l$with the reason$l$);
set role authenticated;

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_text((set_sold_out('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', null, true))::text, '', $l$kitchen staff mark coffee sold out$l$);
select t_text((set_sold_out('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000003', true))::text, '', $l$and cheese$l$);
select t_fails($q$select set_sold_out('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', 'a8000000-0000-0000-0000-000000000003', true)$q$, '22023', $l$one thing at a time$l$);
select t_fails($q$select set_sold_out('a3000000-0000-0000-0000-000000000001', gen_random_uuid(), null, true)$q$, 'P0002', $l$an invented dish is not found$l$);
select t_fails($q$select set_sold_out('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000002', null, true)$q$, 'P0002', $l$only at their own branch$l$);
select t_eq(t_rows($q$update branch_item_states set hidden = true$q$), 0, $l$they still cannot hide dishes$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000002')$q$, '23514', $l$nobody can order it now$l$);
select t_text((set_sold_out('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', null, false))::text, '', $l$a waiter makes coffee available again$l$);
select t_text((set_sold_out('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000003', false))::text, '', $l$and cheese$l$);
select t_keep('o2', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000003') ->> 'order_id');
select t_keep('burger', id::text) from order_items where order_id = t_id('o2') and line_no = 1;
select t_keep('coffee', id::text) from order_items where order_id = t_id('o2') and line_no = 2;

reset role;
-- groupmgr
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_fails($q$select set_sold_out('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', null, true)$q$, '42501', $l$a Group Manager cannot$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'Mine')$q$, '42501', $l$a waiter cannot add screens$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'Mine')$q$, 'P0002', $l$nor can Customer B$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', ' ')$q$, '22023', $l$a screen needs a name$l$);
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'X', t_id('station_a2'))$q$, 'P0002', $l$and a station of this branch$l$);
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000002', 'X')$q$, 'P0002', $l$a manager adds screens only at their own branch$l$);
with x as (select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'Bar tablet', 'd3000000-0000-0000-0000-000000000001') v) select t_keep_text('c1', v ->> 'code'), t_keep('s1', v ->> 'screen_id') from x;
with x as (select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'Kitchen monitor') v) select t_keep_text('c2', v ->> 'code'), t_keep('s2', v ->> 'screen_id') from x;
select t_text((t_text_of('c1') ~ '^[2-9A-HJKMNP-Z]{8}$')::text, 'true', $l$the code is 8 clear characters$l$);
select t_fails($q$select pair_code_hash from branch_devices$q$, '42501', $l$nobody can read the scrambled code$l$);
select t_fails($q$select key_hash from branch_devices$q$, '42501', $l$or key$l$);
select t_eq((select count(id) from branch_devices), 2, $l$the manager sees both screens$l$);

reset role;
-- a tablet, nobody signed in
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select pair_screen('WRONG234')$q$, '22023', $l$a wrong code is refused$l$);
select t_fails($q$select pair_screen(null)$q$, '22023', $l$so is no code$l$);
select t_keep_text('k1', pair_screen(lower(left(t_text_of('c1'), 4)) || ' - ' || right(t_text_of('c1'), 4)) ->> 'key');
select t_fails($q$select pair_screen(t_text_of('c1'))$q$, '22023', $l$a code works only once$l$);
select t_keep_text('k2', pair_screen(t_text_of('c2')) ->> 'key');
select t_text((screen_work(t_text_of('k1')) ->> 'screen_name'), 'Bar tablet', $l$the screen knows its name$l$);
select t_eq((select count(*) from jsonb_array_elements(screen_work(t_text_of('k1')) -> 'items') i where i ->> 'status' <> 'cancelled'), 1, $l$the Bar screen shows only the coffee$l$);
select t_eq((select count(*) from jsonb_array_elements(screen_work(t_text_of('k2')) -> 'items') i where i ->> 'status' <> 'cancelled'), 2, $l$the monitor shows everything$l$);
select t_text(((screen_work(t_text_of('k2'))::text || screen_dishes(t_text_of('k2'))::text) like '%price%')::text, 'false', $l$a screen never sees prices$l$);
select t_fails($q$select screen_work('invented')$q$, '42501', $l$an invented key is refused$l$);
select t_fails($q$select screen_work(null)$q$, '42501', $l$so is no key$l$);
select t_text((screen_move_items(t_text_of('k1'), array[t_id('coffee')], 'sent', 'preparing'))::text, '', $l$one tap starts the coffee$l$);
select t_fails($q$select screen_move_items(t_text_of('k1'), array[t_id('burger')], 'sent', 'preparing')$q$, 'P0002', $l$the Bar cannot touch the burger$l$);
select t_text((screen_move_items(t_text_of('k2'), array[t_id('burger')], 'sent', 'preparing'))::text, '', $l$the monitor can$l$);
select t_text((screen_move_items(t_text_of('k2'), array[t_id('burger')], 'preparing', 'ready'))::text, '', $l$and finishes it$l$);
select t_fails($q$select screen_move_items(t_text_of('k2'), array[t_id('burger')], 'ready', 'served')$q$, '22023', $l$a screen cannot serve$l$);
select t_fails($q$select screen_move_items(t_text_of('k2'), array[t_id('burger')], 'ready', 'cancelled')$q$, '22023', $l$or cancel$l$);
select t_eq(jsonb_array_length(screen_dishes(t_text_of('k1'))), 3, $l$the screen lists the dishes$l$);
select t_text((screen_set_sold_out(t_text_of('k1'), 'a5000000-0000-0000-0000-000000000002', null, true))::text, '', $l$and marks coffee sold out$l$);
select t_text((select d ->> 'sold_out' from jsonb_array_elements(screen_dishes(t_text_of('k1'))) d where d ->> 'product_id' = 'a5000000-0000-0000-0000-000000000002'), 'true', $l$which shows at once$l$);
select t_fails($q$select * from branch_devices$q$, '42501', $l$a tablet cannot read branch_devices$l$);
select t_fails($q$select * from order_items$q$, '42501', $l$a tablet cannot read order_items$l$);
select t_fails($q$select * from orders$q$, '42501', $l$a tablet cannot read orders$l$);
select t_fails($q$select * from order_events$q$, '42501', $l$a tablet cannot read order_events$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, '42501', $l$or use the tools for staff$l$);
select t_fails($q$select kitchen_items('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or see the kitchen without its key$l$);
select t_fails($q$select add_kitchen_screen('a3000000-0000-0000-0000-000000000001', 'X')$q$, '42501', $l$or add screens$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_eq((select count(*) from order_events where device_id = t_id('s2') and actor_user_id is null), 2, $l$the history names the screen$l$);
reset role;
select t_eq((select count(*) from audit_log where action = 'kitchen_screen.paired'), 2, $l$pairing is in the audit log$l$);
select t_text((select string_agg(new_values::text, '') like '%' || t_text_of('c1') || '%' from audit_log)::text, 'false', $l$but never the code$l$);
set role authenticated;
delete from station_routes where station_id = 'd3000000-0000-0000-0000-000000000001';
select t_fails($q$select 1 from t_rows($x$update kitchen_stations set archived_at = now() where id = 'd3000000-0000-0000-0000-000000000001'$x$)$q$, '23514', $l$a station with a screen cannot be archived$l$);
select t_text((change_kitchen_screen(t_id('s1'), 'Second monitor', null))::text, '', $l$the screen now shows all stations$l$);
select t_fails($q$select 1 from t_rows($x$update kitchen_stations set archived_at = now() where id = 'd3000000-0000-0000-0000-000000000001'$x$)$q$, '23514', $l$the station still has a coffee to finish$l$);
select t_text((move_order_items(array[t_id('coffee')], 'preparing', 'ready'))::text, '', $l$the coffee is ready$l$);
select t_text((move_order_items(array[t_id('coffee')], 'ready', 'served'))::text, '', $l$and served$l$);
select t_eq(t_rows($x$update kitchen_stations set archived_at = now() where id = 'd3000000-0000-0000-0000-000000000001'$x$), 1, $l$now the station can be archived$l$);
select t_fails($q$select change_kitchen_screen(t_id('s1'), 'Bar', 'd3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$an archived station cannot get a screen$l$);
select t_text((disconnect_screen(t_id('s1')))::text, '', $l$the manager disconnects a screen$l$);
select t_keep_text('c3', new_screen_code(t_id('s2')) ->> 'code');

reset role;
-- a tablet, nobody signed in
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select screen_work(t_text_of('k1'))$q$, '42501', $l$a disconnected screen stops at once$l$);
select t_fails($q$select screen_move_items(t_text_of('k1'), array[t_id('burger')], 'ready', 'preparing')$q$, '42501', $l$and can change nothing$l$);
select t_fails($q$select screen_work(t_text_of('k2'))$q$, '42501', $l$a new code stops the old tablet too$l$);

reset role;
update branch_devices set pair_code_expires_at = now() - interval '1 second' where id = t_id('s2');
set role anon;
select t_fails($q$select pair_screen(t_text_of('c3'))$q$, '22023', $l$an old code has expired$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep_text('c3', new_screen_code(t_id('s2')) ->> 'code');

reset role;
-- a tablet, nobody signed in
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('k2', pair_screen(t_text_of('c3')) ->> 'key');
select t_text((screen_work(t_text_of('k2')) ->> 'screen_name'), 'Kitchen monitor', $l$a new tablet takes its place$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_settle((select table_session_id from orders where id = t_id('o2')));
select t_text((free_table((select table_session_id from orders where id = t_id('o2')), true))::text, '', $l$the table is freed with a burger not served$l$);
select t_fails($q$select move_order_items(array[t_id('burger')], 'ready', 'served')$q$, '23514', $l$its items no longer change$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 0, $l$and leave the kitchen$l$);
select t_keep('o3', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}]', '5b000000-0000-0000-0000-000000000004') ->> 'order_id');
select t_keep('burger', id::text) from order_items where order_id = t_id('o3');

reset role;
-- As the Pager will do later: an order that waits for payment.
alter table order_items disable trigger order_items_protect;
update order_items set status = 'waiting_payment' where id = t_id('burger');
alter table order_items enable trigger order_items_protect;

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 0, $l$an unpaid item is not in the kitchen$l$);
select t_text((cancel_order_items(array[t_id('burger')]))::text, '', $l$it can be cancelled without a reason$l$);
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 0, $l$and the kitchen never hears of it$l$);
select t_keep('o4', place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 2, "option_ids": ["a8000000-0000-0000-0000-000000000001", "a8000000-0000-0000-0000-000000000003"], "note": "no onions"}]', '5b000000-0000-0000-0000-000000000005') ->> 'order_id');
select t_keep('burger', id::text) from order_items where order_id = t_id('o4');

reset role;
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- a tablet, nobody signed in
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select screen_move_items(t_text_of('k2'), array[t_id('burger')], 'sent', 'preparing')$q$, '42501', $l$a suspended customer is read-only for its screens too$l$);
select t_eq((select count(*) from jsonb_array_elements(screen_work(t_text_of('k2')) -> 'items')), 1, $l$but they still show the work$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select move_order_items(array[t_id('burger')], 'sent', 'preparing')$q$, '42501', $l$and for its staff$l$);
reset role;
select t_eq((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'authz') and p.proname not like 't\_%' and p.proname not like 'guest\_%' and p.proname <> 'photo_is_on_a_menu' and has_function_privilege('anon', p.oid, 'execute') and p.prosecdef), 5, $l$besides the guest tools, only the five screen tools are open without signing in$l$);
