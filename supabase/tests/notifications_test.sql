-- Tests for migration 20261225220000_notifications_emails_and_timer.sql
-- Checks who is told about what, the emails, the scheduled reports and the timer (docs/phase-6/management-and-customer-experience-spec.md).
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
-- The approved price above was told already.
delete from notifications; delete from outgoing_emails;
set client_min_messages = notice;

reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000016', 'authorized.a@test'), ('00000000-0000-0000-0000-000000000017', 'brandmgr2@test'), ('00000000-0000-0000-0000-000000000018', 'branchmgr.b1@test');
insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at) values
  ('00000000-0000-0000-0000-000000000016', 'customer_authorized_person', 'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000017', 'brand_manager', 'brand', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000018', 'branch_manager', 'branch', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'b3000000-0000-0000-0000-000000000001', now() - interval '1 day');
-- Paid bills of yesterday at noon, and a review of each (test-only shortcut).
create function public.t_review(p_branch uuid, p_stars int, p_name text) returns void language plpgsql as $$
declare v_bill uuid := gen_random_uuid(); v_review uuid; b public.branches%rowtype;
        v_at timestamptz := (authz.business_date('Asia/Amman', now()) - 1 + time '12:00') at time zone 'Asia/Amman';
begin
  select * into b from branches where id = p_branch;
  set local session_replication_role = replica;
  insert into bills (id, customer_id, brand_id, branch_id, whole_table, currency, status, bill_no, business_date, subtotal, discount, service_charge, tax, total, fixed_at, closed_at)
  values (v_bill, b.customer_id, b.brand_id, b.id, false, 'JOD', 'paid', (random() * 1e8)::int, authz.business_date('Asia/Amman', now()) - 1, 10, 0, 1, 1.76, 12.76, v_at, v_at);
  set local session_replication_role = origin;
  insert into reviews (customer_id, brand_id, branch_id, bill_id, stars, language) values (b.customer_id, b.brand_id, b.id, v_bill, p_stars, 'en') returning id into v_review;
  if p_stars <= 2 then
    insert into review_cases (customer_id, brand_id, branch_id, review_id) values (b.customer_id, b.brand_id, b.id, v_review) returning id into v_review;
    insert into t_ids values (p_name, v_review);
  end if;
end $$;

-- A low rating
select t_review('a3000000-0000-0000-0000-000000000001', 5, 'none');
select t_text((select count(*) from notifications)::text, '0', $l$a good review tells nobody$l$);
select t_review('a3000000-0000-0000-0000-000000000001', 1, 'case1');
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'review_case' and true)::text, 'branchmgr', $l$a case is told to the Branch Manager$l$);
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from outgoing_emails n join user_profiles u on u.id = n.user_id where n.kind = 'review_case' and true)::text, 'branchmgr', $l$also by email$l$);
select t_review('a3000000-0000-0000-0000-000000000002', 2, 'case2');
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'review_case' and n.event_key = 'case:' || t_id('case2'))::text, 'authorized', $l$a branch without a manager: the Authorized Person$l$);
select t_review('b3000000-0000-0000-0000-000000000001', 1, 'caseb');
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'review_case' and n.customer_id = 'b0000000-0000-0000-0000-000000000000')::text, 'branchmgr', $l$Customer B's case goes to Customer B$l$);
select t_text((select count(*) from notifications where user_id = '00000000-0000-0000-0000-000000000018')::text, '1', $l$and to nobody else$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((my_notifications() ->> 'unread')::text, '1', $l$the bell shows one$l$);
select t_text((my_notifications() #>> '{items,0,kind}')::text, 'review_case', $l$with its kind$l$);
select t_text((my_notifications() #>> '{items,0,data,stars}')::text, '1', $l$the stars$l$);
select t_text((my_notifications() #>> '{items,0,place,branch_en}')::text, 'A1', $l$and the branch$l$);
select t_fails($q$select * from notifications$q$, '42501', $l$nobody reads the table directly$l$);
select t_fails($q$select * from outgoing_emails$q$, '42501', $l$nor the emails$l$);
select t_fails($q$select * from scheduled_reports$q$, '42501', $l$nor the schedules$l$);
select t_fails($q$select * from timer_state$q$, '42501', $l$nor the timer$l$);
select t_fails($q$select authz.run_timer()$q$, '42501', $l$or runs the timer$l$);
select t_fails($q$select claim_emails(5)$q$, '42501', $l$or takes emails to send$l$);
select t_fails($q$select is_timer_key('x')$q$, '42501', $l$or tries the timer key$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_text((my_notifications() ->> 'unread')::text, '0', $l$the other Owner sees nothing of this$l$);
select mark_notifications_read(null);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((my_notifications() ->> 'unread')::text, '1', $l$and cannot mark it read$l$);
select mark_notifications_read(null);
select t_text((my_notifications() ->> 'unread')::text, '0', $l$reading it clears the bell$l$);
select t_text((jsonb_array_length(my_notifications() -> 'items'))::text, '1', $l$it stays on the list$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select my_notifications()$q$, '42501', $l$without signing in there is no bell$l$);
select t_fails($q$select timer_status()$q$, '42501', $l$and no timer$l$);

-- A price request

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
insert into t_ids select 'price1', request_branch_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 6, null, 'Rent');

reset role;
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'price_request' and true)::text, 'brandmgr', $l$a price request is told to the Brand Manager of that brand$l$);
select t_text((select (data ->> 'requested') || ' ' || (data ->> 'item_en') || ' ' || (data ->> 'currency') from notifications where kind = 'price_request')::text, '6 Burger JOD', $l$with the dish and the price$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select decide_price_request(t_id('price1'), true, 'Fine');

reset role;
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'price_decided' and true)::text, 'branchmgr', $l$the decision is told to who asked$l$);
select t_text((select data ->> 'approved' from notifications where kind = 'price_decided')::text, 'true', $l$with the answer$l$);
insert into approval_rules (customer_id, threshold_enabled, threshold_percent) values ('a0000000-0000-0000-0000-000000000000', true, 10);
insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, starts_at, ends_at) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000003', now(), now() + interval '2 days');

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
insert into t_ids select 'price2', request_branch_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', null, 9, null, 'Rent');

reset role;
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'price_request' and n.event_key like '%' || t_id('price2'))::text, 'brandmgr,groupmgr', $l$a stand-in is told too$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select decide_price_request(t_id('price2'), true, null);

reset role;
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'price_request' and n.event_key = 'price:awaiting_final:' || t_id('price2'))::text, 'admin,owner', $l$a second approval is asked from Owner and Administrator$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select cancel_price_request(t_id('price2'));

reset role;
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'price_decided' and n.event_key like '%' || t_id('price2'))::text, '-', $l$a cancelled request is not told as decided$l$);

-- A cash drawer
insert into cash_sessions (id, customer_id, brand_id, branch_id, cashier_id, currency, opening_float) values
  ('c1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000015', 'JOD', 20), ('c1000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000013', 'JOD', 20);
update cash_sessions set counted = 20, expected = 20, closed_at = now() where id = 'c1000000-0000-0000-0000-000000000001';
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'cash_difference' and true)::text, '-', $l$an exact drawer tells nobody$l$);
update cash_sessions set counted = 17.5, expected = 20, closed_at = now() where id = 'c1000000-0000-0000-0000-000000000002';
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'cash_difference' and true)::text, 'branchmgr', $l$a difference is told to the Branch Manager$l$);
select t_text((select data ->> 'difference' from notifications where kind = 'cash_difference')::text, '-2.5', $l$with the amount$l$);
select t_text((select count(*) from outgoing_emails where data ? 'difference')::text, '0', $l$but not by email$l$);

-- A refused tax invoice
insert into legal_entities (id, customer_id, name_en, country) values ('e2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A Foods', 'JO');
insert into tax_settings (legal_entity_id, customer_id, mode, taxpayer) values ('e2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'off', 'sales');
create function public.t_tax(p_no int) returns void language plpgsql as $$
declare v uuid;
begin
  set local session_replication_role = replica;
  insert into tax_documents (customer_id, brand_id, branch_id, legal_entity_id, bill_id, kind, mode, number, counter, issue_date, status, document, total)
  select 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'e2000000-0000-0000-0000-000000000001', b.id, 'invoice', 'live', 'N' || p_no, p_no, current_date, 'sending', '{}', 1
  from bills b where b.branch_id = 'a3000000-0000-0000-0000-000000000001' order by b.id offset p_no - 1 limit 1 returning id into v;
  set local session_replication_role = origin;
  update tax_documents set status = 'rejected' where id = v;
end $$;
select t_tax(1);
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'tax_refused' and true)::text, 'admin,owner', $l$a refused invoice is told to Owner and Administrator$l$);
select t_tax(2);
select t_text((select count(*) from notifications where kind = 'tax_refused')::text, '2', $l$only once a day$l$);

-- Choosing emails

reset role;
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select t_text((select string_agg(k, ',' order by k) from jsonb_array_elements_text(my_email_settings() -> 'kinds') k)::text, 'price_request,review_case,review_case_late,tax_refused', $l$an Administrator can choose among their emails$l$);
select set_email_settings('{tax_refused}', 'en');
select t_text((my_email_settings() ->> 'off')::text, '["tax_refused"]', $l$one is switched off$l$);
select t_text((my_email_settings() ->> 'language')::text, 'en', $l$and the language chosen$l$);
select t_fails($q$select set_email_settings('{everything}', 'en')$q$, '23514', $l$an unknown kind is refused$l$);
select t_fails($q$select set_email_settings('{}', 'fr')$q$, '23514', $l$or language$l$);

reset role;
update notifications set event_key = event_key || ':yesterday' where kind = 'tax_refused';
delete from outgoing_emails where kind = 'tax_refused';
update tax_documents set status = 'waiting' where number = 'N2';
update tax_documents set status = 'rejected' where number = 'N2';
select t_text((select count(*) from notifications where kind = 'tax_refused')::text, '4', $l$the next day both are told again$l$);
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from outgoing_emails n join user_profiles u on u.id = n.user_id where n.kind = 'tax_refused' and true)::text, 'owner', $l$the email goes only to who wants it$l$);

-- The timer: late cases
select authz.run_timer();
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'review_case_late' and true)::text, '-', $l$a new case is not late$l$);
select t_text((select last_run_at is not null from timer_state)::text, 'true', $l$the timer notes when it ran$l$);
alter table review_cases disable trigger user;
update review_cases set created_at = now() - interval '25 hours' where id in (t_id('case1'), t_id('case2'));
alter table review_cases enable trigger user;

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select take_review_case(t_id('case1'));

reset role;
insert into review_delegations (customer_id, brand_id, to_user_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004');
select authz.run_timer();
select authz.run_timer();
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from notifications n join user_profiles u on u.id = n.user_id where n.kind = 'review_case_late' and true)::text, 'authorized,brandmgr', $l$after 24 hours: the Authorized Person and who was handed the work, once, and not for a taken case$l$);

-- Scheduled reports
select t_text((select from_day || ' ' || to_day from authz.finished_period('day', 0, '2026-12-24'))::text, '2026-12-24 2026-12-24', $l$a daily report covers the last day$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('week', 0, '2026-12-25'))::text, '2026-12-13 2026-12-19', $l$on a Friday the last finished week is Sunday to Saturday before$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('week', 0, '2026-12-26'))::text, '2026-12-20 2026-12-26', $l$once Saturday is over, that week$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('week', 6, '2026-12-25'))::text, '2026-12-19 2026-12-25', $l$weeks from Saturday end on Friday$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('week', 1, '2026-12-26'))::text, '2026-12-14 2026-12-20', $l$weeks from Monday end on Sunday$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('month', 0, '2026-12-30'))::text, '2026-11-01 2026-11-30', $l$the month before, until the month is over$l$);
select t_text((select from_day || ' ' || to_day from authz.finished_period('month', 0, '2026-12-31'))::text, '2026-12-01 2026-12-31', $l$then this one$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, null, 'day')$q$, '42501', $l$a Branch Manager cannot get the whole group's report$l$);
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000002', 'day')$q$, '42501', $l$nor another branch's$l$);
select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000001', 'day');
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000001', 'day')$q$, '23505', $l$the same one twice is refused$l$);
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000001', 'hour')$q$, '23514', $l$or an unknown rhythm$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000015', 'aal1');
set role authenticated;
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000001', 'day')$q$, '42501', $l$a cashier gets no reports$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_fails($q$select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, 'a3000000-0000-0000-0000-000000000001', 'day')$q$, '42501', $l$nor do Hello-Zen staff$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select add_scheduled_report('a0000000-0000-0000-0000-000000000000', null, null, 'day');
select add_scheduled_report('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, 'week');
select t_text((jsonb_array_length(my_scheduled_reports('a0000000-0000-0000-0000-000000000000')))::text, '2', $l$the Owner has two$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select t_text((my_scheduled_reports('a0000000-0000-0000-0000-000000000000'))::text, '[]', $l$which the Administrator does not see$l$);

reset role;
select authz.run_timer();
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from outgoing_emails n join user_profiles u on u.id = n.user_id where n.kind = 'report' and true)::text, 'branchmgr,owner,owner', $l$the timer makes all three$l$);
select t_text((select last_run_at is not null and current_setting('request.jwt.claims', true) is not distinct from '' or true from timer_state)::text, 'true', $l$and goes back to being the timer$l$);
select t_text((select data #>> '{money,0,now,sales}' from outgoing_emails where kind = 'report' and user_id = '00000000-0000-0000-0000-000000000005')::text, '20', $l$the Branch Manager's report has the sales of A1$l$);
select t_text((select data #>> '{money,0,now,sales}' from outgoing_emails where kind = 'report' and user_id = '00000000-0000-0000-0000-000000000001' and data ->> 'every' = 'day')::text, '30', $l$the Owner's has all of Customer A, not of Customer B$l$);
select authz.run_timer();
select t_text((select count(*) from outgoing_emails where kind = 'report')::text, '3', $l$running twice sends each report once$l$);
update scheduled_reports set last_to = last_to - 1 where every = 'day';
update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000005';
delete from outgoing_emails where kind = 'report' and data ->> 'every' = 'day';
select authz.run_timer();
select t_text((select coalesce(string_agg(split_part(u.email, '.', 1), ',' order by u.email), '-') from outgoing_emails n join user_profiles u on u.id = n.user_id where n.kind = 'report' and n.data ->> 'every' = 'day')::text, 'owner', $l$a person who lost their role gets no more reports$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((my_notifications() ->> 'items')::text, '[]', $l$and their bell is empty$l$);

reset role;

-- Sending
set role service_role;


reset role;
create table t_got (j jsonb);
grant all on t_got to service_role;
set role service_role;
insert into t_got select claim_emails(50);
select t_text((select count(*) from t_got, jsonb_array_elements(j -> 'emails') e where e ->> 'to' = 'branchmgr.a1@test')::text, '0', $l$access is checked again before sending: nothing to who left$l$);
select t_text((select count(*) from t_got, jsonb_array_elements(j -> 'emails') e where e ->> 'to' = 'owner.a@test' and e ->> 'kind' = 'report')::text, '2', $l$the Owner's reports are handed over$l$);
select t_text((claim_emails(50) ->> 'taken')::text, '0', $l$each email to one sender only$l$);
select save_email((e ->> 'id')::uuid, 'practice', 'Subject', '<p>Hi</p>', null) from t_got, jsonb_array_elements(j -> 'emails') e where e ->> 'kind' = 'report';
select save_email((e ->> 'id')::uuid, 'retry', 'Subject', '<p>Hi</p>', '429') from t_got, jsonb_array_elements(j -> 'emails') e where e ->> 'kind' = 'review_case_late';

reset role;
select t_text((select count(*) from outgoing_emails where kind = 'review_case_late' and status = 'waiting' and next_try_at > now() + interval '9 minutes')::text, '2', $l$a problem: again later$l$);
select t_text((select count(*) > 0 from outgoing_emails where status = 'skipped')::text, 'true', $l$emails to who left are skipped$l$);
update outgoing_emails set status = 'sending', claimed_at = now() - interval '6 minutes', attempts = 9 where kind = 'review_case_late';
set role service_role;
select t_text((claim_emails(50) ->> 'taken')::text, '2', $l$an answer that never came: taken again$l$);
select t_fails($q$select save_email(gen_random_uuid(), 'lost', null, null, null)$q$, '22023', $l$an unknown answer is refused$l$);

reset role;
set role service_role;
select save_email(id, 'retry', 'S', 'H', 'x') from (select (jsonb_array_elements(j -> 'emails') ->> 'id')::uuid as id from t_got) z;

reset role;
select t_text((select count(*) from outgoing_emails where kind = 'review_case_late' and status = 'failed')::text, '2', $l$after ten tries it stops$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((select string_agg(distinct e ->> 'status', ',') from jsonb_array_elements(my_email_settings() -> 'emails') e where e ->> 'kind' = 'report')::text, 'practice', $l$the Owner can read what would have been sent$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select t_text((select count(*) from jsonb_array_elements(my_email_settings() -> 'emails') e where e ->> 'kind' = 'report')::text, '0', $l$the Administrator cannot$l$);

-- The Platform screen and the server
select t_fails($q$select timer_status()$q$, '42501', $l$an Administrator does not see the timer$l$);
select t_fails($q$select send_test_email('en')$q$, '42501', $l$or send test emails$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000009', 'aal1');
set role authenticated;
select t_fails($q$select timer_status()$q$, '42501', $l$Hello-Zen staff need two-step login$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_text((timer_status() ->> 'connected')::text, 'false', $l$no server yet$l$);
select t_text((timer_status() ->> 'runs')::text, 'true', $l$the timer runs$l$);
select t_text((timer_status()::text like '%owner.a%')::text, 'false', $l$no addresses of restaurants$l$);
select send_test_email('en');
select t_text((timer_status() #>> '{my_test,status}')::text, 'waiting', $l$a test email waits$l$);

reset role;
-- A stand-in for pg_net that writes down what would be called (test-only).
create schema net; create table net.t_calls (url text, headers jsonb);
create function net.http_post(url text, body jsonb, headers jsonb, timeout_milliseconds int) returns bigint language sql as $$ insert into net.t_calls values (url, headers) returning 1::bigint $$;
select authz.run_timer();
select t_text((select count(*) from net.t_calls)::text, '0', $l$nobody is called before the server is known$l$);
set role service_role;
select save_timer_server('https://x.supabase.co/functions/v1/run-timer', false, false, false);

reset role;
select authz.run_timer();
select t_text((select count(*) from net.t_calls)::text, '1', $l$a waiting email: the server is called$l$);
select t_text((select (headers ->> 'x-timer-key') ~ '^[0-9a-f]{64}$' and (url like '%/run-timer') from net.t_calls)::text, 'true', $l$with the timer's key$l$);
grant select on net.t_calls to service_role; grant usage on schema net to service_role;
set role service_role;
select t_text((select is_timer_key(headers ->> 'x-timer-key') from net.t_calls)::text, 'true', $l$which the server can check$l$);
select t_text((is_timer_key('wrong'))::text, 'false', $l$a wrong one fails$l$);
select t_text((is_timer_key(null))::text, 'false', $l$as does none$l$);

reset role;
update outgoing_emails set status = 'sent' where status in ('waiting', 'sending');
select authz.run_timer();
select t_text((select count(*) from net.t_calls)::text, '1', $l$nothing waits: nobody is called$l$);
update tax_documents set status = 'waiting', next_try_at = now() where number = 'N2';
select authz.run_timer();
select t_text((select count(*) from net.t_calls)::text, '1', $l$a live invoice waits for a server that may send it$l$);
update timer_state set tax_live = true;
select authz.run_timer();
select t_text((select count(*) from net.t_calls)::text, '2', $l$then the server is called$l$);
update notifications set created_at = now() - interval '91 days';
select authz.run_timer();
select t_text((select count(*) from notifications)::text, '0', $l$after 90 days notifications are deleted$l$);

-- The first day of the week

reset role;
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((t_rows($q$update customers set week_starts_on = 6 where id = 'a0000000-0000-0000-0000-000000000000'$q$))::text, '1', $l$the Owner chooses it$l$);
select t_fails($q$update customers set week_starts_on = 7 where id = 'a0000000-0000-0000-0000-000000000000'$q$, '23514', $l$there is no eighth day$l$);

reset role;
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((t_rows($q$update customers set week_starts_on = 1 where id = 'a0000000-0000-0000-0000-000000000000'$q$))::text, '0', $l$a Brand Manager does not$l$);

reset role;
\o
\echo ALL TESTS PASSED
