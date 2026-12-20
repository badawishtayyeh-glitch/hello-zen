-- Tests for migration 20261220210000_people_roles_and_access_rules.sql
-- Logs in as made-up people and checks that each one sees and changes
-- exactly what the spec says. Any failure stops the run with "FAIL: ...".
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

-- Run a statement that must fail with the given error code.
--   42501 = not allowed (permission / access rule)
--   23514 = broken rule (check),  23503 = broken link (foreign key)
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

-- Run an UPDATE and return how many rows it changed.
create function public.t_rows(stmt text) returns bigint
language plpgsql as $$
declare n bigint;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n;
end $$;

grant execute on function public.t_eq(bigint, bigint, text), public.t_fails(text, text, text),
  public.t_rows(text) to authenticated, anon;

-- Pretend to be a logged-in person. aal2 = logged in with two-step verification.
create function public.t_login(uid text, aal text default 'aal1') returns void
language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', uid, 'role', 'authenticated', 'aal', aal)::text, false);
$$;
grant execute on function public.t_login(text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Test data. Customer A: 1 legal entity, 2 brands (Burgers: A1, A2; Cafe: A3).
-- Customer B: 1 legal entity, 1 brand, 1 branch (B1).
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner.a@test'),
  ('00000000-0000-0000-0000-000000000002', 'admin.a@test'),
  ('00000000-0000-0000-0000-000000000003', 'groupmgr.a@test'),
  ('00000000-0000-0000-0000-000000000004', 'brandmgr.a@test'),
  ('00000000-0000-0000-0000-000000000005', 'branchmgr.a1@test'),
  ('00000000-0000-0000-0000-000000000006', 'sara@test'),
  ('00000000-0000-0000-0000-000000000007', 'owner.b@test'),
  ('00000000-0000-0000-0000-000000000008', 'super@hello-zen'),
  ('00000000-0000-0000-0000-000000000009', 'support@hello-zen'),
  ('00000000-0000-0000-0000-000000000010', 'owner2.a@test'),
  ('00000000-0000-0000-0000-000000000011', 'nobody@test');

insert into customers (id, name_en) values
  ('a0000000-0000-0000-0000-000000000000', 'Customer A'),
  ('b0000000-0000-0000-0000-000000000000', 'Customer B');
insert into legal_entities (id, customer_id, name_en) values
  ('a1000000-0000-0000-0000-000000000000', 'a0000000-0000-0000-0000-000000000000', 'A Co'),
  ('b1000000-0000-0000-0000-000000000000', 'b0000000-0000-0000-0000-000000000000', 'B Co');
insert into brands (id, customer_id, legal_entity_id, name_en) values
  ('a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a1000000-0000-0000-0000-000000000000', 'A Burgers'),
  ('a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', null, 'A Cafe'),
  ('b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'b1000000-0000-0000-0000-000000000000', 'B Grill');
insert into branches (id, brand_id, customer_id, name_en) values
  ('a3000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A1'),
  ('a3000000-0000-0000-0000-000000000002', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A2'),
  ('a3000000-0000-0000-0000-000000000003', 'a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'A3'),
  ('b3000000-0000-0000-0000-000000000001', 'b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'B1');

insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at) values
  ('00000000-0000-0000-0000-000000000001', 'customer_owner',         'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000002', 'customer_admin',         'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000003', 'customer_group_manager', 'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000004', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000005', 'branch_manager',         'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000006', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000006', 'waiter',                 'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000008', 'platform_super_admin',   'platform', null, null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000009', 'platform_support_admin', 'platform', null, null, null, now() - interval '1 day');

set client_min_messages = notice;

-- ---------------------------------------------------------------------------
-- Setup checks (as the database owner)
-- ---------------------------------------------------------------------------
select t_eq((select count(*) from user_profiles), 11, 'a profile is created automatically for every login');
select t_eq((select count(*) from roles), 12, '12 roles exist');
update auth.users set email = 'sara.new@test' where id = '00000000-0000-0000-0000-000000000006';
select t_eq((select count(*) from user_profiles where email = 'sara.new@test'), 1, 'profile email follows login email');

-- Assignment shape rules
select t_fails($$insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id)
  values ('00000000-0000-0000-0000-000000000011', 'brand_manager', 'brand', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '23514', 'a brand-level role cannot be given a branch');
select t_fails($$insert into assignments (user_id, role_id, scope_level, customer_id)
  values ('00000000-0000-0000-0000-000000000011', 'cashier', 'customer', 'a0000000-0000-0000-0000-000000000000')$$,
  '23503', 'a role cannot be used at the wrong level');
select t_fails($$insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id)
  values ('00000000-0000-0000-0000-000000000011', 'cashier', 'branch', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'b3000000-0000-0000-0000-000000000001')$$,
  '23503', 'an assignment cannot mix Customer A with a branch of Customer B');

-- ---------------------------------------------------------------------------
-- Customer A Owner
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq((select count(*) from customers), 1, 'Owner A sees only Customer A');
select t_eq((select count(*) from legal_entities), 1, 'Owner A sees only A legal entities');
select t_eq((select count(*) from brands), 2, 'Owner A sees both A brands');
select t_eq((select count(*) from branches), 3, 'Owner A sees all 3 A branches');
select t_eq((select count(*) from branches where customer_id = 'b0000000-0000-0000-0000-000000000000'), 0, 'Owner A sees no Customer B branch');
select t_eq((select count(*) from assignments), 7, 'Owner A sees all 7 Customer A assignments and no others');
select t_eq((select count(*) from user_profiles), 6, 'Owner A sees the 6 Customer A people only');
select t_eq((select count(*) from user_profiles where email like '%hello-zen'), 0, 'Owner A cannot see Platform staff');
select t_eq(t_rows($$insert into brands (customer_id, name_en) values ('a0000000-0000-0000-0000-000000000000', 'A Pizza')$$), 1, 'Owner A can create a brand');
select t_fails($$insert into brands (customer_id, name_en) values ('b0000000-0000-0000-0000-000000000000', 'Sneaky')$$,
  '42501', 'Owner A cannot create a brand in Customer B');
select t_eq(t_rows($$update branches set name_en = 'Sneaky' where customer_id = 'b0000000-0000-0000-0000-000000000000'$$), 0, 'Owner A cannot edit Customer B branches');
select t_fails($$insert into customers (name_en) values ('New customer')$$, '42501', 'Owner A cannot create customer accounts (Platform only)');
select t_fails($$update customers set status = 'active'$$, '42501', 'Owner A cannot change account status');
select t_eq(t_rows($$update customers set support_access_until = now() + interval '1 hour'$$), 1, 'Owner A can open a support window');
select t_eq(t_rows($$update customers set support_access_until = null$$), 1, 'Owner A can close the support window');
select t_eq(t_rows($$update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000003'$$), 1, 'Owner A can archive a branch');
select t_fails($$insert into assignments (user_id, role_id, scope_level, customer_id)
  values ('00000000-0000-0000-0000-000000000011', 'customer_admin', 'customer', 'a0000000-0000-0000-0000-000000000000')$$,
  '42501', 'nobody can grant roles directly from the app (server-side only)');
select t_fails($$delete from branches where id = 'a3000000-0000-0000-0000-000000000002'$$, '42501', 'nobody can delete rows from the app');
select t_fails($$update user_profiles set is_blocked = true where id = '00000000-0000-0000-0000-000000000006'$$, '42501', 'blocking is not possible from the app');
reset role;

-- ---------------------------------------------------------------------------
-- Customer A Group Manager: views all, edits nothing in the organization
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000003');
set role authenticated;
select t_eq((select count(*) from branches), 3, 'Group Manager sees all A branches');
select t_eq(t_rows($$update branches set name_en = 'x'$$), 0, 'Group Manager cannot edit branches');
select t_fails($$insert into brands (customer_id, name_en) values ('a0000000-0000-0000-0000-000000000000', 'x')$$, '42501', 'Group Manager cannot create brands');
select t_eq(t_rows($$update legal_entities set name_en = 'x'$$), 0, 'Group Manager cannot edit legal entities');
reset role;

-- ---------------------------------------------------------------------------
-- Brand Manager of A Burgers
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq((select count(*) from branches), 2, 'Brand Manager sees the 2 branches of their brand only');
select t_eq((select count(*) from brands), 1, 'Brand Manager sees only their brand');
select t_eq((select count(*) from customers), 1, 'Brand Manager sees their customer name');
select t_eq((select count(*) from legal_entities), 0, 'Brand Manager does not see legal entities');
select t_eq(t_rows($$update brands set name_ar = 'برجر'$$), 1, 'Brand Manager can edit their brand');
select t_eq(t_rows($$update brands set name_en = 'x' where id = 'a2000000-0000-0000-0000-000000000002'$$), 0, 'Brand Manager cannot edit the other brand');
select t_eq(t_rows($$update branches set phone = '0790000000'$$), 2, 'Brand Manager can edit their branches');
select t_fails($$update brands set archived_at = now()$$, '42501', 'Brand Manager cannot archive their brand');
select t_fails($$update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000001'$$, '42501', 'Brand Manager cannot archive a branch');
select t_eq(t_rows($$insert into branches (brand_id, customer_id, name_en) values
  ('a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A4')$$), 1, 'Brand Manager can open a branch in their brand');
select t_fails($$insert into branches (brand_id, customer_id, name_en) values
  ('a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'x')$$, '42501', 'Brand Manager cannot open a branch in another brand');
select t_fails($$update brands set legal_entity_id = 'b1000000-0000-0000-0000-000000000000'$$, '23503', 'a brand still cannot link to Customer B''s legal entity');
reset role;

-- ---------------------------------------------------------------------------
-- Branch Manager of A1
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq((select count(*) from branches), 1, 'Branch Manager A1 sees branch A1 only');
select t_eq((select count(*) from brands), 1, 'Branch Manager sees their brand name');
select t_eq(t_rows($$update branches set phone = '0791111111'$$), 1, 'Branch Manager can edit branch A1');
select t_eq(t_rows($$update branches set phone = 'x' where id = 'a3000000-0000-0000-0000-000000000002'$$), 0, 'Branch Manager cannot edit A2');
select t_eq(t_rows($$update brands set name_en = 'x'$$), 0, 'Branch Manager cannot edit the brand');
select t_fails($$update branches set brand_id = 'a2000000-0000-0000-0000-000000000002'$$, '42501', 'Branch Manager cannot move the branch to another brand');
select t_eq((select count(*) from assignments), 2, 'Branch Manager sees staff of A1 only (self + cashier)');
select t_eq((select count(*) from user_profiles), 2, 'Branch Manager sees the 2 people at A1');
reset role;

-- ---------------------------------------------------------------------------
-- Sara: Cashier at A1 and Waiter at A2 (one login, two assignments)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_eq((select count(*) from branches), 2, 'Sara sees exactly A1 and A2');
select t_eq((select count(*) from assignments), 2, 'Sara sees her own 2 assignments');
select t_eq(t_rows($$update branches set name_en = 'x'$$), 0, 'Cashier cannot edit a branch');
select t_eq(t_rows($$update user_profiles set name_ar = 'سارة' where id = '00000000-0000-0000-0000-000000000006'$$), 1, 'Sara can edit her own name');
select t_eq(t_rows($$update user_profiles set name_en = 'x' where id = '00000000-0000-0000-0000-000000000005'$$), 0, 'Sara cannot edit someone else''s profile');
reset role;

-- End Sara's Waiter job at A2: access to A2 disappears at her next action
update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000006' and role_id = 'waiter';
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_eq((select count(*) from branches), 1, 'after the Waiter job ends Sara sees only A1');
reset role;

-- Block the Branch Manager: all access disappears
update user_profiles set is_blocked = true, blocked_at = now() where id = '00000000-0000-0000-0000-000000000005';
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq((select count(*) from branches) + (select count(*) from brands) + (select count(*) from customers), 0, 'a blocked user sees nothing');
reset role;

-- ---------------------------------------------------------------------------
-- A logged-in person with no assignments
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000011');
set role authenticated;
select t_eq((select count(*) from customers) + (select count(*) from brands) + (select count(*) from branches)
          + (select count(*) from legal_entities) + (select count(*) from assignments), 0, 'a person with no assignments sees no organization data');
select t_eq((select count(*) from user_profiles), 1, 'a person with no assignments sees only their own profile');
select t_eq((select count(*) from roles), 12, 'any logged-in person can read the role list');
reset role;

-- ---------------------------------------------------------------------------
-- Platform Super Admin: needs two-step login
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000008', 'aal1');
set role authenticated;
select t_eq((select count(*) from customers), 0, 'Super Admin without two-step login sees nothing');
select t_fails($$insert into customers (name_en) values ('x')$$, '42501', 'Super Admin without two-step login cannot create customers');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select t_eq((select count(*) from customers), 2, 'Super Admin with two-step login sees all customers');
select t_eq(t_rows($$insert into customers (name_en) values ('Customer C')$$), 1, 'Super Admin can create a customer');
select t_eq(t_rows($$update customers set status = 'suspended' where id = 'b0000000-0000-0000-0000-000000000000'$$), 1, 'Super Admin can suspend a customer');
reset role;

-- ---------------------------------------------------------------------------
-- Platform Support Admin: only inside a customer-opened window, read-only
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
set role authenticated;
select t_eq((select count(*) from customers), 0, 'Support Admin sees nothing while no window is open');
reset role;
update customers set support_access_until = now() + interval '1 hour' where id = 'b0000000-0000-0000-0000-000000000000';
set role authenticated;
select t_eq((select count(*) from customers), 1, 'Support Admin sees Customer B once B opens a window');
select t_eq((select count(*) from branches), 1, 'Support Admin sees B branches, not A');
select t_eq((select count(*) from legal_entities), 1, 'Support Admin sees B legal entities');
select t_eq(t_rows($$update branches set name_en = 'x'$$), 0, 'Support Admin cannot change anything');
reset role;
update customers set support_access_until = now() - interval '1 second' where id = 'b0000000-0000-0000-0000-000000000000';
set role authenticated;
select t_eq((select count(*) from customers), 0, 'Support Admin access closes when the window expires');
reset role;

-- ---------------------------------------------------------------------------
-- Owner protection (applies even to server-side code)
-- ---------------------------------------------------------------------------
select t_fails($$update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000001'$$,
  '23514', 'the last Owner of Customer A cannot be ended');
select t_fails($$update assignments set role_id = 'customer_admin' where user_id = '00000000-0000-0000-0000-000000000001'$$,
  '23514', 'the last Owner cannot be downgraded');
select t_fails($$update user_profiles set is_blocked = true where id = '00000000-0000-0000-0000-000000000001'$$,
  '23514', 'the last Owner cannot be blocked');
select t_fails($$delete from assignments where user_id = '00000000-0000-0000-0000-000000000007'$$,
  '23514', 'the last Owner of Customer B cannot be deleted');
insert into assignments (user_id, role_id, scope_level, customer_id, starts_at)
  values ('00000000-0000-0000-0000-000000000010', 'customer_owner', 'customer', 'a0000000-0000-0000-0000-000000000000', now() - interval '1 hour');
select t_eq(t_rows($$update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000001'$$), 1,
  'with a second Owner, the first Owner can step down');
select t_fails($$update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000010'$$,
  '23514', 'the remaining Owner is protected again');

\o
\echo 'ALL TESTS PASSED'
