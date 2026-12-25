-- Tests for migration 20261225090000_guest_door.sql
-- Checks scanning, phones, guest orders, limits and what guests can never do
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
select t_text((publish_menu('a7000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$menu published$l$);
select t_text((publish_menu('a7000000-0000-0000-0000-000000000002') is not null)::text, 'true', $l$and one for other hours$l$);

reset role;
insert into t_texts select 'qr' || right(table_id::text, 1), code from table_qr_codes where replaced_at is null;

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_scan('00000000000000000000000000000000')$q$, 'P0002', $l$an invented code does not work$l$);
select t_fails($q$select guest_scan(null)$q$, 'P0002', $l$nor does no code$l$);
select t_fails($q$select guest_scan(t_text_of('qr3'))$q$, '23514', $l$a table out of use says so$l$);
select t_keep_text('sara', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_text(length(t_text_of('sara'))::text, '64', $l$the phone gets a long key$l$);
select t_text((guest_menu(t_text_of('sara')) ->> 'ordering'), 'off', $l$without rates, ordering is off$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16) is not null)::text, 'true', $l$rates are set$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_menu(t_text_of('sara')) ->> 'ordering'), 'off', $l$the switch is still off$l$);
select t_fails($q$select guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000001')$q$, '23514', $l$so a guest cannot order$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((place_staff_order('a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000002', '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000090') ->> 'order_no'), '1', $l$but a waiter can$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(set_qr_ordering('a3000000-0000-0000-0000-000000000001', true)::text, '', $l$the manager turns it on$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_menu(t_text_of('sara')) ->> 'ordering'), 'closed', $l$outside opening hours it is closed$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(set_opening_hours('a3000000-0000-0000-0000-000000000001', (select jsonb_agg(jsonb_build_object('weekday', d, 'opens_at', '00:00', 'closes_at', '00:00')) from generate_series(1, 7) d))::text, '', $l$open all day$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_menu(t_text_of('sara')) ->> 'ordering'), 'open', $l$now guests can order$l$);
select t_text((guest_menu(t_text_of('sara')) ->> 'table_name'), 'T1', $l$the phone knows its table$l$);
select t_eq(jsonb_array_length(guest_menu(t_text_of('sara')) -> 'menus'), 1, $l$only the menu active now is shown$l$);
select t_text((guest_menu(t_text_of('sara'))::text ~ 'sku|menu_version_id|customer_id')::text, 'false', $l$without internal details$l$);
select t_text((guest_quote(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000004", "quantity": 1}]') ->> 'total'), '12.760', $l$10.000 of food shows exactly 12.760$l$);
select t_fails($q$select guest_quote(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000002", "product_id": "a5000000-0000-0000-0000-000000000003", "quantity": 1}]')$q$, '22023', $l$a menu that is not active cannot be ordered from$l$);
select t_fails($q$select guest_menu('invented')$q$, '42501', $l$an invented key does not work$l$);
select t_fails($q$select guest_orders(null)$q$, '42501', $l$nor does no key$l$);
select t_text((guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"], "price": 0.001, "unit_price": 0}]', '5b000000-0000-0000-0000-000000000001', ' Sara ') ->> 'order_no'), '2', $l$Sara orders$l$);
select t_text((guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"], "price": 0.001, "unit_price": 0}]', '5b000000-0000-0000-0000-000000000001') ->> 'order_no'), '2', $l$pressing Send twice gives the same answer$l$);
select t_text((guest_orders(t_text_of('sara')) #>> '{orders,0,total}'), '6.380', $l$a price changed on the phone has no effect: 5.000 > 6.380$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('sara')) -> 'orders'), 1, $l$and there is one order$l$);
select t_fails($q$select guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000002', null, 1.000)$q$, '23514', $l$a changed total is refused$l$);
select t_keep_text('omar', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_eq(jsonb_array_length(guest_orders(t_text_of('omar')) -> 'orders'), 1, $l$a second phone sees the table$l$);
select t_text((guest_orders(t_text_of('omar')) #>> '{orders,0,mine}'), 'false', $l$and knows the order is not its own$l$);
select t_text((guest_send(t_text_of('omar'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000003') ->> 'order_no'), '3', $l$Omar gets his own order$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('sara')) -> 'orders'), 2, $l$both phones see both orders$l$);
select t_fails($q$select guest_send(t_text_of('omar'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"], "price": 0.001, "unit_price": 0}]', '5b000000-0000-0000-0000-000000000001')$q$, '22023', $l$another phone cannot reuse a submission$l$);
select t_text((guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000004') ->> 'order_no'), '2', $l$ordering again stays on the same order$l$);
select t_keep_text('sara2', guest_scan(t_text_of('qr1'), t_text_of('sara')) ->> 'key');
select t_text((t_text_of('sara') = t_text_of('sara2'))::text, 'true', $l$scanning again keeps the key$l$);
select t_fails($q$select guest_cancel_items(t_text_of('omar'), array[(guest_orders(t_text_of('sara')) #>> '{orders,0,items,0,item_id}')::uuid])$q$, 'P0002', $l$Omar cannot cancel Sara's dish$l$);
select t_text((guest_cancel_items(t_text_of('omar'), array[(guest_orders(t_text_of('omar')) #>> '{orders,1,items,0,item_id}')::uuid]))::text, '', $l$but can cancel his own$l$);
select t_text((guest_orders(t_text_of('sara')) #>> '{orders,1,items,0,status}'), 'cancelled', $l$everyone sees it is cancelled$l$);
select t_keep_text('t2', guest_scan(t_text_of('qr2'), null) ->> 'key');
select t_eq(jsonb_array_length(guest_orders(t_text_of('t2')) -> 'orders'), 1, $l$a phone at T2 sees only T2$l$);
select t_fails($q$select guest_cancel_items(t_text_of('t2'), array[(guest_orders(t_text_of('t2')) #>> '{orders,0,items,0,item_id}')::uuid])$q$, 'P0002', $l$and cannot cancel what a waiter entered$l$);
select t_fails($q$select guest_cancel_items(t_text_of('t2'), array[(guest_orders(t_text_of('sara')) #>> '{orders,0,items,0,item_id}')::uuid])$q$, 'P0002', $l$or anything at another table$l$);
select t_fails($q$select 1 from guest_sessions$q$, '42501', $l$a guest cannot read guest_sessions$l$);
select t_fails($q$select 1 from orders$q$, '42501', $l$a guest cannot read orders$l$);
select t_fails($q$select 1 from order_batches$q$, '42501', $l$a guest cannot read order_batches$l$);
select t_fails($q$select 1 from order_items$q$, '42501', $l$a guest cannot read order_items$l$);
select t_fails($q$select 1 from order_events$q$, '42501', $l$a guest cannot read order_events$l$);
select t_fails($q$select 1 from table_sessions$q$, '42501', $l$a guest cannot read table_sessions$l$);
select t_fails($q$select 1 from table_qr_codes$q$, '42501', $l$a guest cannot read table_qr_codes$l$);
select t_fails($q$select 1 from dining_tables$q$, '42501', $l$a guest cannot read dining_tables$l$);
select t_fails($q$select 1 from menu_versions$q$, '42501', $l$a guest cannot read menu_versions$l$);
select t_fails($q$select 1 from branches$q$, '42501', $l$a guest cannot read branches$l$);
select t_fails($q$select 1 from customers$q$, '42501', $l$a guest cannot read customers$l$);
select t_fails($q$select 1 from audit_log$q$, '42501', $l$a guest cannot read audit_log$l$);
select t_fails($q$select free_table(gen_random_uuid())$q$, '42501', $l$or use staff tools$l$);
select t_fails($q$select branch_order_menu('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or the staff menu$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_eq(jsonb_array_length(kitchen_items('a3000000-0000-0000-0000-000000000001')), 5, $l$guest orders go straight to the kitchen$l$);
select t_keep('sb', id::text) from order_items where order_id = (select id from orders where order_no = 2) and quantity = 1 and product_id = 'a5000000-0000-0000-0000-000000000001';
select t_text((move_order_items(array[t_id('sb')], 'sent', 'preparing'))::text, '', $l$the kitchen starts$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
reset role;
grant select on t_ids to anon;
set role anon;
select t_fails($q$select guest_cancel_items(t_text_of('sara'), array[t_id('sb')])$q$, '23514', $l$too late for the guest to cancel$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_eq((select count(*) from table_sessions where opened_by_guest and guests_checked_at is null), 1, $l$staff see that new guests started at T1$l$);
select t_fails($q$select key_hash from guest_sessions$q$, '42501', $l$but never a key$l$);
select t_eq((select count(*) from orders where source = 'qr' and created_by is null and guest_session_id is not null), 2, $l$guest orders have no staff name$l$);
select t_keep('s1', id::text) from table_sessions where opened_by_guest;
select t_text((confirm_table_guests(t_id('s1')))::text, '', $l$the waiter confirms the guests$l$);
select t_eq((select count(*) from table_sessions where guests_checked_by = '00000000-0000-0000-0000-000000000013'), 1, $l$and is remembered$l$);

reset role;
-- kitchen
select t_login('00000000-0000-0000-0000-000000000014', 'aal1');
set role authenticated;
select t_fails($q$select confirm_table_guests(t_id('s1'))$q$, '42501', $l$kitchen staff do not$l$);
select t_fails($q$select reject_guest_order((select id from orders where order_no = 3))$q$, '42501', $l$or reject orders$l$);

reset role;
-- cashier3
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_eq((select count(id) from guest_sessions), 0, $l$staff of another branch see no phones$l$);

reset role;
-- ownerb
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_eq((select count(id) from guest_sessions), 0, $l$nor does Customer B$l$);
select t_fails($q$select confirm_table_guests(t_id('s1'))$q$, 'P0002', $l$who cannot confirm either$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o3', id::text) from orders where order_no = 3;
select t_keep('o1', id::text) from orders where order_no = 1;
select t_fails($q$select reject_guest_order(t_id('o1'))$q$, 'P0002', $l$a staff order is not rejected this way$l$);
select t_text(reject_guest_order(t_id('o3'))::text, '{"started": 0, "table_freed": false}', $l$Omar's order is rejected, the table stays$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('omar'))$q$, '42501', $l$his phone is disconnected$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('sara')) -> 'orders'), 2, $l$Sara's is not$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((move_table_session(t_id('s1'), 'd2000000-0000-0000-0000-000000000001'))::text, '', $l$moving to the same table changes nothing$l$);
select t_settle((select id from table_sessions where table_id = 'd2000000-0000-0000-0000-000000000002'));
select t_text((free_table((select id from table_sessions where table_id = 'd2000000-0000-0000-0000-000000000002'), true))::text, '', $l$T2 is freed$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('t2'))$q$, '42501', $l$its phone must scan again$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((move_table_session(t_id('s1'), 'd2000000-0000-0000-0000-000000000002'))::text, '', $l$Sara moves to T2$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text((guest_orders(t_text_of('sara')) ->> 'table_name'), 'T2', $l$her phone follows$l$);
select t_keep_text('sara2', guest_scan(t_text_of('qr2'), t_text_of('sara')) ->> 'key');
select t_text((t_text_of('sara') = t_text_of('sara2'))::text, 'true', $l$and scanning there keeps her key$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_settle(t_id('s1'));
select t_text((free_table(t_id('s1'), true))::text, '', $l$they leave$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('sara'))$q$, '42501', $l$an old phone sees nothing$l$);
select t_fails($q$select guest_send(t_text_of('sara'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000010')$q$, '42501', $l$and cannot order$l$);
select t_keep_text('new', guest_scan(t_text_of('qr2'), t_text_of('sara')) ->> 'key');
select t_text((t_text_of('sara') = t_text_of('new'))::text, 'false', $l$a new scan gives a new key$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('new')) -> 'orders'), 0, $l$new guests see no earlier orders$l$);
select t_keep_text('wait', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_keep_text('old', guest_scan(t_text_of('qr1'), null) ->> 'key');

reset role;
update guest_sessions set last_seen_at = now() - interval '20 minutes' where key_hash = authz.scramble(t_text_of('old'));

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('first', guest_scan(t_text_of('qr1'), null) ->> 'key');
select t_text((guest_send(t_text_of('first'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000011') ->> 'order_no'), '4', $l$a fake order from a photo of the code$l$);
select t_eq(jsonb_array_length(guest_orders(t_text_of('wait')) -> 'orders'), 1, $l$an active waiting phone joins$l$);
select t_fails($q$select guest_orders(t_text_of('old'))$q$, '42501', $l$one left from earlier does not$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_keep('o4', id::text) from orders where order_no = 4;
select t_text(reject_guest_order(t_id('o4'))::text, '{"started": 0, "table_freed": true}', $l$one tap cancels it and frees the table$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_send(t_text_of('first'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000012')$q$, '42501', $l$the phone cannot order again without a scan$l$);
select t_fails($q$select guest_orders(t_text_of('wait'))$q$, '42501', $l$and the others must scan again too$l$);
select t_keep_text('rep', guest_scan(t_text_of('qr1'), null) ->> 'key');

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((replace_table_qr_code('d2000000-0000-0000-0000-000000000001') is not null)::text, 'true', $l$the manager replaces the code$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_scan(t_text_of('qr1'))$q$, 'P0002', $l$the old code gives the same answer as an invented one$l$);
select t_fails($q$select guest_menu(t_text_of('rep'))$q$, '42501', $l$a phone that only scanned the old code is out$l$);
select t_keep_text('lim', guest_scan(t_text_of('qr2'), null) ->> 'key');
select t_fails($q$select guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 41}]', '5b000000-0000-0000-0000-000000000020')$q$, '22023', $l$41 dishes at once are too many$l$);
select t_fails($q$select guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000020')$q$, '22023', $l$so are 21 lines$l$);
select t_fails($q$select guest_quote(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}, {"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]')$q$, '22023', $l$and cannot even be priced$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 40}]', '5b000000-0000-0000-0000-000000000020') ->> 'order_no'), '5', $l$40 are fine, and no number was lost$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000021') ->> 'order_no'), '5', $l$Send number 2$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000022') ->> 'order_no'), '5', $l$Send number 3$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000023') ->> 'order_no'), '5', $l$Send number 4$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000024') ->> 'order_no'), '5', $l$Send number 5$l$);
select t_fails($q$select guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000025')$q$, '23514', $l$the sixth in 10 minutes is refused$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000024') ->> 'order_no'), '5', $l$repeating the last one is still answered$l$);

reset role;
insert into guest_sessions (customer_id, brand_id, branch_id, table_id, qr_code_id, key_hash) select customer_id, brand_id, branch_id, table_id, id, 'x' || n from table_qr_codes, generate_series(1, 60) n where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null;
update t_texts set value = (select code from table_qr_codes where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null) where name = 'qr1';

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_scan(t_text_of('qr1'))$q$, '23514', $l$the 61st phone in an hour is refused$l$);
reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_keep_text('qr1', replace_table_qr_code('d2000000-0000-0000-0000-000000000001')::text);
reset role;
update t_texts set value = (select code from table_qr_codes where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null) where name = 'qr1';
select set_config('request.jwt.claims', '', false);
set role anon;
select t_text(length(guest_scan(t_text_of('qr1')) ->> 'key')::text, '64', $l$and a new code works at once$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(pause_qr_ordering('a3000000-0000-0000-0000-000000000001', 30, 'Busy')::text, '', $l$paused$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_keep_text('p', guest_scan(t_text_of('qr2'), null) ->> 'key');
select t_fails($q$select guest_send(t_text_of('p'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000030')$q$, '23514', $l$no guest orders while paused$l$);
select t_eq(jsonb_array_length(guest_menu(t_text_of('p')) -> 'menus'), 1, $l$the menu stays visible$l$);
select t_text((guest_send(t_text_of('lim'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000024') ->> 'order_no'), '5', $l$a repeated Send is answered even now$l$);

reset role;
-- branchmgr
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text(resume_qr_ordering('a3000000-0000-0000-0000-000000000001')::text, '', $l$resumed$l$);

reset role;
-- waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((set_sold_out('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', null, true))::text, '', $l$coffee sells out$l$);

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_send(t_text_of('p'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000002", "quantity": 1}]', '5b000000-0000-0000-0000-000000000030')$q$, '23514', $l$and guests cannot order it$l$);

reset role;
-- owner
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((guest_send(t_text_of('p'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000031') ->> 'order_no'), '6', $l$the owner tries it on a signed-in phone$l$);

reset role;
select t_eq((select count(*) from orders where order_no = 6 and created_by is null), 1, $l$and is recorded as a guest$l$);
select t_eq((select count(*) from order_events where guest_session_id is not null and actor_user_id is not null), 0, $l$no event mixes a guest with a person$l$);
select t_eq((select count(*) from audit_log where action = 'order_item.cancelled' and new_values ->> 'by_guest' = 'true' and actor_user_id is null), 1, $l$a guest's cancellation is in the audit log$l$);
select t_text((select string_agg(coalesce(new_values::text, '') || coalesce(old_values::text, ''), '') ~ (select string_agg(value, '|') from t_texts where name in ('sara', 'qr2', 'lim')) from audit_log)::text, 'false', $l$keys and codes never are$l$);

reset role;
alter table orders disable trigger orders_protect;
update table_sessions set business_date = business_date - 1 where closed_at is null;
update orders set business_date = business_date - 1;
delete from order_counters;
alter table orders enable trigger orders_protect;

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_orders(t_text_of('p'))$q$, '42501', $l$yesterday's phones are out$l$);
select t_keep_text('today', guest_scan(t_text_of('qr2'), t_text_of('p')) ->> 'key');
select t_eq(jsonb_array_length(guest_orders(t_text_of('today')) -> 'orders'), 0, $l$and a new day starts empty$l$);

reset role;
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- a guest's phone
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select guest_send(t_text_of('today'), '[{"menu_id": "a7000000-0000-0000-0000-000000000001", "product_id": "a5000000-0000-0000-0000-000000000001", "quantity": 1, "option_ids": ["a8000000-0000-0000-0000-000000000001"]}]', '5b000000-0000-0000-0000-000000000040')$q$, '23514', $l$a suspended restaurant takes no orders$l$);

reset role;
select t_eq((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'authz') and p.proname not like 't\_%' and has_function_privilege('anon', p.oid, 'execute') and p.prosecdef), 23, $l$twenty-three functions are open without signing in: 5 for screens, 17 for guests, 1 for photos$l$);
