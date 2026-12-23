-- Tests for migration 20261223210000_areas_tables_and_qr_codes.sql
-- Checks areas, tables, their QR codes and who may see or change them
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

-- Test-only shortcut: let the test choose row ids (the app never can).
grant insert (id) on dining_areas, dining_tables to authenticated;
-- Test-only peek at codes, whoever is signed in.
create function public.t_code(p uuid) returns text language sql security definer as $$
  select code from public.table_qr_codes where table_id = p and replaced_at is null $$;
create table public.t_memo (k text primary key, v text);
grant select, insert on public.t_memo to authenticated;

set client_min_messages = notice;
select t_eq((select count(*) from role_permissions where permission_id = 'setup.view'), 12, $l$all 12 roles can view the setup$l$);
select t_eq((select count(*) from role_permissions where permission_id = 'charges.manage' and role_id not in ('platform_super_admin','customer_owner','customer_admin')), 0, $l$only Owner and Administrators (and Super Admin) manage rates$l$);

reset role;
-- Branch Manager of A1 sets up the branch
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq(t_rows($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Terrace')$q$), 1, $l$Branch Manager adds an area$l$);
select t_eq(t_rows($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Hall')$q$), 1, $l$and a second one$l$);
select t_eq(t_rows($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '1', 4)$q$), 1, $l$Branch Manager adds a table$l$);
select t_eq(t_rows($q$insert into dining_tables (customer_id, brand_id, branch_id, area_id, name, seats) select 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000002', 'T' || n, 4 from generate_series(1, 20) n$q$), 20, $l$20 tables can be added at once$l$);
select t_eq((select count(*) from table_qr_codes where replaced_at is null), 21, $l$every table got one code by itself$l$);
select t_eq((select count(distinct code) from table_qr_codes where code ~ '^[0-9a-f]{32}$'), 21, $l$all codes are different and well formed$l$);
select t_fails($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 't4 ', 4)$q$, '23505', $l$T4 and t4 are the same name$l$);
select t_fails($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '  ', 4)$q$, '23514', $l$a table needs a name$l$);
select t_fails($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '50', 0)$q$, '23514', $l$a table needs at least one seat$l$);
select t_fails($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', ' ')$q$, '23514', $l$an area needs a name$l$);
select t_fails($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'Hall')$q$, '42501', $l$Branch Manager cannot add an area to another branch$l$);
select t_fails($q$insert into table_qr_codes (customer_id, brand_id, branch_id, table_id) values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001')$q$, '42501', $l$nobody writes codes directly$l$);
select t_fails($q$update table_qr_codes set replaced_at = now()$q$, '42501', $l$nobody edits codes directly$l$);
select t_fails($q$delete from dining_tables where id = 'd2000000-0000-0000-0000-000000000001'$q$, '42501', $l$tables cannot be deleted$l$);
select t_fails($q$update dining_tables set branch_id = 'a3000000-0000-0000-0000-000000000002' where id = 'd2000000-0000-0000-0000-000000000001'$q$, '42501', $l$a table cannot move to another branch$l$);
insert into t_memo values ('first', t_code('d2000000-0000-0000-0000-000000000001'));
select t_eq(t_rows($q$update dining_tables set name = 'Window', area_id = 'd1000000-0000-0000-0000-000000000002', is_in_use = false where id = 'd2000000-0000-0000-0000-000000000001'$q$), 1, $l$a table can be renamed, moved and put out of use$l$);
select t_text(t_code('d2000000-0000-0000-0000-000000000001'), (select v from t_memo where k = 'first'), 'renaming and moving keep the same code');
select t_eq(t_rows($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000001')$q$), 1, $l$Branch Manager replaces a code$l$);
select t_eq((select count(*) from table_qr_codes where table_id = 'd2000000-0000-0000-0000-000000000001' and replaced_at is null and code <> (select v from t_memo where k = 'first')), 1, $l$one new current code$l$);
select t_eq((select count(*) from table_qr_codes where code = (select v from t_memo where k = 'first') and replaced_at is not null and replaced_by = '00000000-0000-0000-0000-000000000005'), 1, $l$the old code is marked replaced, with who did it$l$);
select t_fails($q$update dining_areas set archived_at = now() where id = 'd1000000-0000-0000-0000-000000000002'$q$, '23514', $l$an area with active tables cannot be archived$l$);
select t_eq(t_rows($q$update dining_areas set archived_at = now() where id = 'd1000000-0000-0000-0000-000000000001'$q$), 1, $l$an empty area can be archived$l$);
select t_fails($q$update dining_tables set area_id = 'd1000000-0000-0000-0000-000000000001' where id = 'd2000000-0000-0000-0000-000000000001'$q$, '23514', $l$an active table cannot move to an archived area$l$);
select t_fails($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '50', 4)$q$, '23514', $l$a new table cannot go in an archived area$l$);
select t_eq(t_rows($q$update dining_tables set archived_at = now() where id = 'd2000000-0000-0000-0000-000000000001'$q$), 1, $l$a table can be archived$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000001')$q$, '22023', $l$an archived table gets no new code$l$);
select t_eq(t_rows($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000002', 'Window', 4)$q$), 1, $l$an archived table's name can be used again$l$);
select t_fails($q$update dining_tables set archived_at = null where id = 'd2000000-0000-0000-0000-000000000001'$q$, '23505', $l$unarchiving cannot create two tables with one name$l$);

reset role;
-- Brand Manager of A Burgers
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq(t_rows($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'Hall')$q$), 1, $l$Brand Manager sets up another branch of the brand$l$);
select t_eq(t_rows($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000003', 'T1', 4)$q$), 1, $l$two branches can both have a table T1$l$);
select t_fails($q$insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats) values ('d2000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000002', '50', 4)$q$, '23503', $l$a table cannot use another branch's area$l$);

reset role;
-- Waiter of A1
select t_login('00000000-0000-0000-0000-000000000013');
set role authenticated;
select t_eq((select count(*) from dining_tables), 22, $l$Waiter sees the tables of their own branch only$l$);
select t_eq((select count(*) from table_qr_codes), 0, $l$Waiter cannot read QR codes$l$);
select t_eq(t_rows($q$update dining_tables set seats = 2$q$), 0, $l$Waiter cannot edit tables$l$);
select t_fails($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Roof')$q$, '42501', $l$Waiter cannot add areas$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000002')$q$, '42501', $l$Waiter cannot replace a code$l$);

reset role;
-- Cashier of another brand
select t_login('00000000-0000-0000-0000-000000000012');
set role authenticated;
select t_eq((select count(*) from dining_tables), 0, $l$staff of another brand see no tables$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$a table you cannot see looks like it does not exist$l$);

reset role;
-- Group Manager
select t_login('00000000-0000-0000-0000-000000000003');
set role authenticated;
select t_eq((select count(*) from dining_tables), 23, $l$Group Manager sees every branch's tables$l$);
select t_eq(t_rows($q$update dining_areas set name_en = 'X'$q$), 0, $l$Group Manager is view-only$l$);
select t_eq((select count(*) from table_qr_codes), 0, $l$Group Manager cannot read QR codes$l$);

reset role;
-- Owner of Customer B
select t_login('00000000-0000-0000-0000-000000000007');
set role authenticated;
select t_eq((select (select count(*) from dining_areas) + (select count(*) from dining_tables) + (select count(*) from table_qr_codes)), 0, $l$Customer B sees nothing of Customer A$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000002')$q$, 'P0002', $l$Customer B cannot replace Customer A's code$l$);
select t_fails($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000050', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Sneaky')$q$, '42501', $l$Customer B cannot add to Customer A$l$);
select t_fails($q$insert into dining_areas (id, customer_id, brand_id, branch_id, name_en) values ('d1000000-0000-0000-0000-000000000050', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', 'Mixed')$q$, '23503', $l$an area cannot mix two customers$l$);

reset role;
-- Audit log
select t_eq((select count(*) from audit_log where action = 'dining_table.created'), 23, $l$each new table is recorded$l$);
select t_eq((select count(*) from audit_log where action = 'dining_area.archived'), 1, $l$archiving an area is recorded$l$);
select t_eq((select count(*) from audit_log where action = 'dining_table.qr_code_replaced' and branch_id = 'a3000000-0000-0000-0000-000000000001'), 1, $l$replacing a code is recorded once$l$);
select t_eq((select count(*) from audit_log a join table_qr_codes q on coalesce(a.old_values::text,'') || coalesce(a.new_values::text,'') like '%' || q.code || '%'), 0, $l$no code ever appears in the audit log$l$);

-- Suspended customer: read-only
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- Owner of the suspended Customer A
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq((select count(*) from dining_tables), 23, $l$a suspended customer still sees its tables$l$);
select t_eq(t_rows($q$update dining_tables set seats = 2$q$), 0, $l$but cannot change them$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000002')$q$, '42501', $l$or replace a code$l$);

reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';
update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000002';

reset role;
-- Owner, with branch A2 archived
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000003')$q$, '22023', $l$no new codes in an archived branch$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select * from dining_areas$q$, '42501', $l$visitors who are not signed in cannot read dining_areas$l$);
select t_fails($q$select * from dining_tables$q$, '42501', $l$visitors who are not signed in cannot read dining_tables$l$);
select t_fails($q$select * from table_qr_codes$q$, '42501', $l$visitors who are not signed in cannot read table_qr_codes$l$);
select t_fails($q$select replace_table_qr_code('d2000000-0000-0000-0000-000000000002')$q$, '42501', $l$or replace a code$l$);
reset role;
