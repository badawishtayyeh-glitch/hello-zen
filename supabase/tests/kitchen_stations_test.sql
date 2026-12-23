-- Tests for migration 20261223220000_kitchen_stations.sql
-- Checks stations, routing rules, the main station and copying a setup
-- (docs/phase-3/restaurant-setup-spec.md).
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
  ('00000000-0000-0000-0000-000000000003', 'customer_group_manager', 'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000004', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000005', 'branch_manager',         'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000012', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000003', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000013', 'waiter',                 'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day');

insert into menu_categories (id, customer_id, brand_id, name_en) values
  ('a4000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Burgers'),
  ('a4000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Hot drinks'),
  ('a4000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'Cafe drinks');
insert into products (id, customer_id, brand_id, category_id, name_en, price) values
  ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Classic Burger', 4.750),
  ('a5000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Ice Cream Burger', 3.500),
  ('a5000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000002', 'Tea', 1.000),
  ('a5000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a4000000-0000-0000-0000-000000000003', 'Latte', 2.250);

-- Test-only shortcut: let the test choose row ids (the app never can).
grant insert (id) on kitchen_stations to authenticated;

set client_min_messages = notice;
select t_eq((select count(*) from kitchen_stations where is_main and name_en = 'Main Kitchen' and name_ar is not null), 4, $l$every new branch gets one main station$l$);

reset role;
-- Branch Manager of A1
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001')), 'Main Kitchen', $l$with no rules, a dish goes to the main station$l$);
select t_eq(t_rows($q$insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values ('d3000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Grill')$q$), 1, $l$Branch Manager adds Grill$l$);
select t_eq(t_rows($q$insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values ('d3000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Desserts')$q$), 1, $l$Branch Manager adds Desserts$l$);
select t_eq(t_rows($q$insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values ('d3000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Bar')$q$), 1, $l$Branch Manager adds Bar$l$);
select t_eq(t_rows($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001')$q$), 1, $l$a category rule: Burgers to Grill$l$);
select t_eq(t_rows($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, product_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000002')$q$), 1, $l$a dish exception: Ice Cream Burger to Desserts$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001')), 'Grill', $l$a dish without its own rule follows its category$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002')), 'Desserts', $l$a dish's own rule wins over its category$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000003')), 'Main Kitchen', $l$everything else goes to the main station$l$);
select t_eq((select count(station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000004'))), 0, $l$a dish of another brand has no station here$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003', 'a4000000-0000-0000-0000-000000000001')$q$, '23505', $l$one rule per category$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, product_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003', 'a5000000-0000-0000-0000-000000000002')$q$, '23505', $l$one rule per dish$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id, product_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003', 'a4000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000003')$q$, '23514', $l$a rule is for a category or a dish, not both$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003')$q$, '23514', $l$a rule needs a category or a dish$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003', 'a4000000-0000-0000-0000-000000000003')$q$, '23503', $l$a rule cannot use another brand's category$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, product_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000003', 'a5000000-0000-0000-0000-000000000004')$q$, '23503', $l$a rule cannot use another brand's dish$l$);
select t_fails($q$insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values ('d3000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', ' ')$q$, '23514', $l$a station needs a name$l$);
select t_fails($q$insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en) values ('d3000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'Grill')$q$, '42501', $l$Branch Manager cannot add stations to another branch$l$);
select t_fails($q$update kitchen_stations set is_main = true where id = 'd3000000-0000-0000-0000-000000000001'$q$, '42501', $l$the main switch cannot be edited directly$l$);
select t_fails($q$delete from kitchen_stations where id = 'd3000000-0000-0000-0000-000000000003'$q$, '42501', $l$stations cannot be deleted$l$);
select t_fails($q$update kitchen_stations set archived_at = now() where id = 'd3000000-0000-0000-0000-000000000001'$q$, '23514', $l$a station with rules cannot be archived$l$);
select t_fails($q$update kitchen_stations set archived_at = now() where is_main$q$, '23514', $l$the main station cannot be archived$l$);
select t_eq(t_rows($q$select set_main_station('d3000000-0000-0000-0000-000000000003')$q$), 1, $l$Branch Manager makes Bar the main station$l$);
select t_eq((select count(*) from kitchen_stations where is_main and id = 'd3000000-0000-0000-0000-000000000003'), 1, $l$Bar is main$l$);
select t_eq((select count(*) from kitchen_stations where is_main), 1, $l$and it is the only one$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000003')), 'Bar', $l$dishes without a rule follow the new main station$l$);
select t_eq(t_rows($q$update kitchen_stations set archived_at = now() where name_en = 'Main Kitchen'$q$), 1, $l$the old main station can now be archived$l$);
select t_fails($q$select set_main_station((select id from kitchen_stations where name_en = 'Main Kitchen'))$q$, '22023', $l$an archived station cannot become main$l$);
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) select customer_id, brand_id, branch_id, id, 'a4000000-0000-0000-0000-000000000002' from kitchen_stations where name_en = 'Main Kitchen'$q$, '23514', $l$a rule cannot point to an archived station$l$);
select t_fails($q$select copy_station_setup('a3000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$Branch Manager cannot copy into a branch they cannot see$l$);

reset role;
-- Brand Manager of A Burgers
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_fails($q$insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'd3000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001')$q$, '23503', $l$a rule cannot use another branch's station$l$);
select t_fails($q$select copy_station_setup('a3000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$q$, '22023', $l$a branch cannot be copied to itself$l$);
select t_fails($q$select copy_station_setup('a3000000-0000-0000-0000-000000000003', 'a3000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$a branch of a brand you cannot see cannot be copied$l$);
select t_eq((select copy_station_setup('a3000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002')), 2, $l$copying brings both rules$l$);
select t_eq((select count(*) from kitchen_stations where branch_id = 'a3000000-0000-0000-0000-000000000002' and archived_at is null), 3, $l$and the three active stations$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001')), 'Grill', $l$the copied category rule works$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000002')), 'Desserts', $l$the copied dish rule works$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000003')), 'Bar', $l$the copied main station works$l$);
select t_eq((select count(*) from station_routes r join kitchen_stations s on s.id = r.station_id where r.branch_id = 'a3000000-0000-0000-0000-000000000002' and s.branch_id = 'a3000000-0000-0000-0000-000000000002'), 2, $l$copied rules use the branch's own stations$l$);
select t_fails($q$select copy_station_setup('a3000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002')$q$, '22023', $l$copying never overwrites an existing setup$l$);
select t_eq(t_rows($q$delete from station_routes where branch_id = 'a3000000-0000-0000-0000-000000000001' and product_id = 'a5000000-0000-0000-0000-000000000002'$q$), 1, $l$a rule can be removed$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002')), 'Grill', $l$then the dish follows its category again$l$);

reset role;
-- Owner of Customer A
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($q$select copy_station_setup('a3000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000003')$q$, '22023', $l$a setup cannot be copied to another brand$l$);

reset role;
-- Waiter of A1
select t_login('00000000-0000-0000-0000-000000000013');
set role authenticated;
select t_eq((select count(distinct branch_id) from kitchen_stations), 1, $l$Waiter sees only their own branch's stations$l$);
select t_text((select name_en from kitchen_stations where id = station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001')), 'Grill', $l$Waiter can see where a dish goes$l$);
select t_eq(t_rows($q$update kitchen_stations set name_en = 'X'$q$), 0, $l$Waiter cannot edit stations$l$);
select t_eq(t_rows($q$delete from station_routes$q$), 0, $l$Waiter cannot remove rules$l$);
select t_fails($q$select set_main_station('d3000000-0000-0000-0000-000000000001')$q$, '42501', $l$Waiter cannot change the main station$l$);

reset role;
-- Group Manager
select t_login('00000000-0000-0000-0000-000000000003');
set role authenticated;
select t_eq(t_rows($q$update kitchen_stations set name_en = 'X'$q$), 0, $l$Group Manager is view-only$l$);

reset role;
-- Owner of Customer B
select t_login('00000000-0000-0000-0000-000000000007');
set role authenticated;
select t_eq((select count(*) from kitchen_stations), 1, $l$Customer B sees only its own main station$l$);
select t_eq((select count(*) from station_routes), 0, $l$and none of Customer A's rules$l$);
select t_fails($q$select set_main_station('d3000000-0000-0000-0000-000000000001')$q$, 'P0002', $l$Customer B cannot touch Customer A's stations$l$);

reset role;
-- Audit log
select t_eq((select count(*) from audit_log where action = 'station_route.removed'), 1, $l$removing a rule is recorded$l$);
select t_eq((select count(*) from audit_log where action = 'station_route.created'), 4, $l$new and copied rules are recorded$l$);
select t_eq((select count(*) from audit_log where action = 'kitchen_station.updated' and actor_user_id = '00000000-0000-0000-0000-000000000005' and new_values ? 'is_main'), 2, $l$moving the main role is recorded on both stations$l$);

update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- Owner of the suspended Customer A
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq(t_rows($q$update kitchen_stations set name_en = 'X'$q$), 0, $l$a suspended customer cannot change stations$l$);
select t_fails($q$select set_main_station('d3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or move the main role$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select * from kitchen_stations$q$, '42501', $l$visitors who are not signed in cannot read kitchen_stations$l$);
select t_fails($q$select * from station_routes$q$, '42501', $l$visitors who are not signed in cannot read station_routes$l$);
select t_fails($q$select station_for_product('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001')$q$, '42501', $l$or ask where a dish goes$l$);
reset role;
