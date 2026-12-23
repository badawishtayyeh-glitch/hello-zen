-- Tests for migration 20261224080000_service_charge_and_tax_rates.sql
-- Checks rates with start dates, the approved Jordan calculation and presets
-- (docs/phase-3/restaurant-setup-spec.md). All branches are in Amman.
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

set client_min_messages = notice;

reset role;
-- Owner of Customer A
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_text((select service_charge || ' ' || tax || ' ' || total from calculate_charges(10.000, 10, 16))::text, '1.000 1.760 12.760', $l$10.000 with 10% and 16% is exactly 12.760$l$);
select t_text((select service_charge || ' ' || tax || ' ' || total from calculate_charges(4.750, 5, 8))::text, '0.238 0.399 5.387', $l$fils are rounded half up$l$);
select t_text((select total from calculate_charges(10, 0, 0))::text, '10.000', $l$0% adds nothing$l$);
select t_eq((select count(*) from branch_rates_on('a3000000-0000-0000-0000-000000000001')), 0, $l$a new branch has no rates, so it is not ready$l$);
select t_eq(t_rows($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16, null)$q$), 1, $l$Owner sets rates from today$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '10/16', $l$they count today$l$);
select t_eq((select count(*) from branch_rates_on('a3000000-0000-0000-0000-000000000001', (now() at time zone 'Asia/Amman')::date - 1)), 0, $l$but not yesterday$l$);
select t_eq(t_rows($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 5, 8, (now() at time zone 'Asia/Amman')::date + 30)$q$), 1, $l$Owner plans a change in 30 days$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '10/16', $l$today's rate does not change$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', (now() at time zone 'Asia/Amman')::date + 29))::text, '10/16', $l$nor the day before the change$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', (now() at time zone 'Asia/Amman')::date + 30))::text, '5/8', $l$the change counts from its start date$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 7, 7, (now() at time zone 'Asia/Amman')::date + 30)$q$, '23514', $l$one planned change per date$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10, 16, (now() at time zone 'Asia/Amman')::date - 1)$q$, '22023', $l$rates cannot start in the past$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', -1, 16, null)$q$, '22023', $l$a rate cannot be negative$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 101, 16, null)$q$, '22023', $l$a rate cannot pass 100%$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 10.1234, 16, null)$q$, '22023', $l$a rate has at most 3 decimals$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', null, 16, null)$q$, '22023', $l$a rate cannot be empty$l$);
select t_eq(t_rows($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 0, 7.5, null)$q$), 1, $l$a mistake can be corrected the same day$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '0/7.5', $l$the newest line of today counts$l$);
select t_eq((select count(*) from branch_charge_rates where starts_on = (now() at time zone 'Asia/Amman')::date), 2, $l$both lines stay visible$l$);
select t_fails($q$select cancel_branch_charge_rates((select id from branch_charge_rates where tax_percent = 16))$q$, '22023', $l$a started line cannot be cancelled$l$);
select t_fails($q$update branch_charge_rates set tax_percent = 1$q$, '42501', $l$a line cannot be edited$l$);

reset role;
-- Administrator of Customer A
select t_login('00000000-0000-0000-0000-000000000002', 'aal1');
set role authenticated;
select t_eq(t_rows($q$select cancel_branch_charge_rates((select id from branch_charge_rates where tax_percent = 8))$q$), 1, $l$Administrator cancels the planned change$l$);
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', (now() at time zone 'Asia/Amman')::date + 30))::text, '0/7.5', $l$then the current rate continues$l$);
select t_fails($q$select cancel_branch_charge_rates((select id from branch_charge_rates where tax_percent = 8))$q$, '22023', $l$it cannot be cancelled twice$l$);
select t_eq(t_rows($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 6, 8, (now() at time zone 'Asia/Amman')::date + 30)$q$), 1, $l$the date is free again$l$);

reset role;
-- Brand Manager
select t_login('00000000-0000-0000-0000-000000000004', 'aal1');
set role authenticated;
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '0/7.5', $l$Brand Manager sees the rates$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$Brand Manager cannot change them$l$);

reset role;
-- Branch Manager
select t_login('00000000-0000-0000-0000-000000000005', 'aal1');
set role authenticated;
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '0/7.5', $l$Branch Manager sees the rates$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$Branch Manager cannot change them$l$);

reset role;
-- Waiter
select t_login('00000000-0000-0000-0000-000000000013', 'aal1');
set role authenticated;
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '0/7.5', $l$Waiter sees the rates$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$Waiter cannot change them$l$);

reset role;
-- Group Manager
select t_login('00000000-0000-0000-0000-000000000003', 'aal1');
set role authenticated;
select t_text((select service_percent || '/' || tax_percent from branch_rates_on('a3000000-0000-0000-0000-000000000001', null))::text, '0/7.5', $l$Group Manager sees the rates$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$Group Manager cannot change them$l$);
select t_fails($q$select cancel_branch_charge_rates((select id from branch_charge_rates where service_percent = 6))$q$, '42501', $l$or cancel a planned change$l$);

reset role;
-- Cashier of another brand
select t_login('00000000-0000-0000-0000-000000000012', 'aal1');
set role authenticated;
select t_eq((select count(*) from branch_charge_rates), 0, $l$staff of another brand see no rates$l$);

reset role;
-- Owner of Customer B
select t_login('00000000-0000-0000-0000-000000000007', 'aal1');
set role authenticated;
select t_eq((select count(*) from branch_charge_rates), 0, $l$Customer B sees none of Customer A's rates$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, 'P0002', $l$and cannot set them$l$);

-- Presets
select t_fails($q$insert into charge_rate_presets (country, name_en, service_percent, tax_percent, source, confirmed_on) values ('JO', 'Mine', 10, 16, 'me', current_date)$q$, '42501', $l$a customer cannot add presets$l$);

reset role;
-- Platform Super Admin without the second login step
select t_login('00000000-0000-0000-0000-000000000009', 'aal1');
set role authenticated;
select t_fails($q$insert into charge_rate_presets (country, name_en, service_percent, tax_percent, source, confirmed_on) values ('JO', 'X', 10, 16, 'x', current_date)$q$, '42501', $l$presets need the second login step$l$);

reset role;
-- Platform Super Admin
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_eq(t_rows($q$insert into charge_rate_presets (country, name_en, service_percent, tax_percent, source, confirmed_on) values ('JO', 'Draft', 10, 16, null, null)$q$), 1, $l$Super Admin prepares a preset$l$);
select t_eq(t_rows($q$insert into charge_rate_presets (country, name_en, service_percent, tax_percent, source, confirmed_on) values ('JO', 'Confirmed', 10, 16, 'Accountant letter', current_date)$q$), 1, $l$and a confirmed one$l$);
select t_fails($q$insert into charge_rate_presets (country, name_en, service_percent, tax_percent, source, confirmed_on) values ('JO', 'Bad', 10, 16, null, current_date)$q$, '23514', $l$a confirmed preset needs its source$l$);
select t_eq((select count(*) from charge_rate_presets), 2, $l$Super Admin sees both$l$);

reset role;
-- Owner of Customer A
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_eq((select count(*) from charge_rate_presets), 1, $l$restaurants see only the confirmed preset$l$);
select t_eq(t_rows($q$update charge_rate_presets set tax_percent = 1$q$), 0, $l$and cannot change it$l$);

reset role;
-- Platform Super Admin
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_eq(t_rows($q$update charge_rate_presets set tax_percent = 99 where name_en = 'Confirmed'$q$), 1, $l$Super Admin changes a preset$l$);

reset role;
select t_eq((select count(*) from branch_charge_rates where tax_percent = 99), 0, $l$no branch changes by itself$l$);
select t_fails($q$delete from branch_charge_rates$q$, '42501', $l$not even the database owner deletes a line$l$);
select t_fails($q$update branch_charge_rates set service_percent = 50$q$, '42501', $l$or edits one$l$);
select t_eq((select count(*) from audit_log where action = 'charge_rate.set'), 4, $l$each new line is recorded$l$);
select t_eq((select count(*) from audit_log where action = 'charge_rate.cancelled' and actor_user_id = '00000000-0000-0000-0000-000000000002'), 1, $l$the cancellation is recorded, with who did it$l$);
select t_eq((select count(*) from audit_log where action = 'charge_rate_preset.updated'), 1, $l$preset changes are recorded$l$);

update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- Owner of the suspended Customer A
select t_login('00000000-0000-0000-0000-000000000001', 'aal1');
set role authenticated;
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$a suspended customer cannot change rates$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select * from branch_charge_rates$q$, '42501', $l$visitors who are not signed in cannot read branch_charge_rates$l$);
select t_fails($q$select * from charge_rate_presets$q$, '42501', $l$visitors who are not signed in cannot read charge_rate_presets$l$);
select t_fails($q$select set_branch_charge_rates('a3000000-0000-0000-0000-000000000001', 1, 1, null)$q$, '42501', $l$or set rates$l$);
reset role;
