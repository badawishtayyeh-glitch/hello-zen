-- Tests for migration 20261221120000_invitations_audit_log_and_staff_tools.sql
-- Invites, staff tools, the audit log and read-only suspended customers.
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


-- Short names used below:
--   Customer A a000…, brand A Burgers a2…01 (branches A1 a3…01, A2 a3…02),
--   brand A Cafe a2…02 (branch A3 a3…03). Customer B b000…, brand b2…01, branch B1 b3…01.
--   People: 01 Owner A, 02 Admin A, 03 Group Manager A, 04 Brand Manager (Burgers),
--   05 Branch Manager A1, 06 Sara (Cashier A1 + Waiter A2), 07 Owner B,
--   08 Super Admin, 09 Support Admin, 10 spare login, 11 nobody.

-- ---------------------------------------------------------------------------
-- Invitations: who may invite whom, where (no-escalation rule)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');   -- Branch Manager A1
set role authenticated;
select invite_staff('New.Cashier@Test ', 'cashier', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001');
select t_eq((select count(*) from invitations where email = 'new.cashier@test'), 1, 'Branch Manager can invite a Cashier to their branch (email stored in lower case)');
select t_fails($$select invite_staff('x@test', 'brand_manager', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001')$$,
  '42501', 'Branch Manager cannot invite a Brand Manager');
select t_fails($$select invite_staff('x@test', 'branch_manager', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '42501', 'Branch Manager cannot invite another Branch Manager');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002')$$,
  '42501', 'Branch Manager cannot invite staff to another branch');
select t_fails($$select invite_staff('new.cashier@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '23505', 'the same invite cannot be sent twice');
select t_fails($$select invite_staff('sara.at.test', 'waiter', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '22023', 'an invalid email is refused');
select t_fails($$select invite_staff('sara@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '23505', 'cannot invite someone to a role they already hold there');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null)$$,
  '42501', 'Branch Manager cannot give a branch-level role at brand level');
select t_fails($$insert into invitations (email, role_id, scope_level, customer_id, brand_id, branch_id) values
  ('x@test', 'cashier', 'branch', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '42501', 'invites cannot be written directly from the app');
reset role;

select t_login('00000000-0000-0000-0000-000000000006');   -- Sara, Cashier
set role authenticated;
select t_fails($$select invite_staff('x@test', 'waiter', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '42501', 'a Cashier cannot invite anyone');
select t_eq((select count(*) from invitations), 0, 'a Cashier cannot see invites');
reset role;

select t_login('00000000-0000-0000-0000-000000000003');   -- Group Manager
set role authenticated;
select invite_staff('bm.a2@test', 'branch_manager', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002');
select t_eq((select count(*) from invitations), 2, 'Group Manager can invite a Branch Manager and sees all A invites');
select t_fails($$select invite_staff('x@test', 'brand_manager', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002')$$,
  '42501', 'Group Manager cannot invite a Brand Manager');
reset role;

select t_login('00000000-0000-0000-0000-000000000002');   -- Administrator
set role authenticated;
select t_fails($$select invite_staff('x@test', 'customer_owner', 'a0000000-0000-0000-0000-000000000000')$$,
  '42501', 'Administrator cannot invite an Owner');
select invite_staff('admin2@test', 'customer_admin', 'a0000000-0000-0000-0000-000000000000');
reset role;

select t_login('00000000-0000-0000-0000-000000000001');   -- Owner A
set role authenticated;
select invite_staff('nobody@test', 'waiter', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000003');
select t_fails($$select invite_staff('x@test', 'cashier', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'b3000000-0000-0000-0000-000000000001')$$,
  '42501', 'Owner A cannot invite anyone into Customer B');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'b3000000-0000-0000-0000-000000000001')$$,
  '23503', 'Owner A cannot mix Customer A with a Customer B branch');
select t_fails($$select invite_staff('x@test', 'platform_support_admin')$$,
  '42501', 'Owner A cannot invite Platform staff');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null)$$,
  '23514', 'a branch-level role needs a branch');
reset role;

select t_login('00000000-0000-0000-0000-000000000007');   -- Owner B
set role authenticated;
select t_eq((select count(*) from invitations), 0, 'Owner B sees none of Customer A''s invites');
reset role;

-- Logged-out visitors cannot use the staff tools at all.
set role anon;
select t_fails($$select accept_my_invitations()$$, '42501', 'a logged-out visitor cannot call the staff tools');
reset role;

-- Cancelling
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select invite_staff('cancel.me@test', 'cashier', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002');
reset role;
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_fails($$select cancel_invitation((select id from invitations where email = 'cancel.me@test'))$$,
  'P0002', 'Branch Manager A1 cannot cancel an invite for A2');
reset role;
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select cancel_invitation((select id from invitations where email = 'cancel.me@test'));
select t_eq((select count(*) from invitations where email = 'cancel.me@test' and cancelled_at is not null), 1, 'Owner can cancel an invite');
reset role;

-- ---------------------------------------------------------------------------
-- Accepting invites
-- ---------------------------------------------------------------------------
-- A brand-new person: Supabase creates their login when they accept the email.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000020', 'new.cashier@test'),
  ('00000000-0000-0000-0000-000000000021', 'cancel.me@test');

select t_login('00000000-0000-0000-0000-000000000020');
set role authenticated;
select t_eq((select count(*) from invitations), 1, 'the invited person sees their own invite');
select t_eq((select count(*) from branches), 0, 'before accepting they see no branch');
select t_eq((select accept_my_invitations()), 1, 'after login their invite is accepted');
select t_eq((select count(*) from branches where id = 'a3000000-0000-0000-0000-000000000001'), 1, 'and they now see branch A1');
select t_eq((select count(*) from branches), 1, 'and nothing else');
select t_eq((select accept_my_invitations()), 0, 'accepting again does nothing');
reset role;
select t_eq((select count(*) from assignments where user_id = '00000000-0000-0000-0000-000000000020'
  and granted_by = '00000000-0000-0000-0000-000000000005'), 1, 'the new assignment records who invited them');

select t_login('00000000-0000-0000-0000-000000000021');
set role authenticated;
select t_eq((select accept_my_invitations()), 0, 'a cancelled invite cannot be accepted');
reset role;

-- An existing login: the role is added to the same account (no second login).
select t_login('00000000-0000-0000-0000-000000000011');
set role authenticated;
select t_eq((select accept_my_invitations()), 1, 'an existing login accepts the new role');
select t_eq((select count(*) from branches), 1, 'and now sees branch A3');
reset role;
select t_eq((select count(*) from auth.users where email = 'nobody@test'), 1, 'still only one login for that email');

-- An expired invite does nothing.
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select invite_staff('late@test', 'cashier', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001');
reset role;
update invitations set expires_at = now() - interval '1 second' where email = 'late@test';
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000022', 'late@test');
select t_login('00000000-0000-0000-0000-000000000022');
set role authenticated;
select t_eq((select accept_my_invitations()), 0, 'an expired invite cannot be accepted');
reset role;

-- ---------------------------------------------------------------------------
-- Granting a role to existing staff
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');   -- Branch Manager A1
set role authenticated;
select grant_role('00000000-0000-0000-0000-000000000006', 'waiter', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001');
select t_eq((select count(*) from assignments where user_id = '00000000-0000-0000-0000-000000000006'
  and role_id = 'waiter' and branch_id = 'a3000000-0000-0000-0000-000000000001'), 1, 'Branch Manager can give Sara a Waiter role at A1');
select t_fails($$select grant_role('00000000-0000-0000-0000-000000000006', 'waiter', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$, '23505', 'the same role cannot be given twice');
select t_fails($$select grant_role('00000000-0000-0000-0000-000000000006', 'branch_manager', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$, '42501', 'Branch Manager cannot promote Sara to Branch Manager');
select t_fails($$select grant_role('00000000-0000-0000-0000-000000000005', 'brand_manager', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001')$$, '42501', 'Branch Manager cannot promote themselves');
select t_fails($$select grant_role('00000000-0000-0000-0000-000000000007', 'cashier', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$, 'P0002', 'cannot give a role to someone outside your staff');
reset role;

-- ---------------------------------------------------------------------------
-- Ending roles
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select end_assignment((select id from assignments where user_id = '00000000-0000-0000-0000-000000000006'
  and role_id = 'waiter' and branch_id = 'a3000000-0000-0000-0000-000000000001'));
select t_eq((select count(*) from assignments where user_id = '00000000-0000-0000-0000-000000000006'
  and role_id = 'waiter' and branch_id = 'a3000000-0000-0000-0000-000000000001' and ends_at is not null), 1, 'Branch Manager can end the Waiter role they gave');
reset role;
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_fails($$select end_assignment((select id from assignments where user_id = '00000000-0000-0000-0000-000000000004'))$$,
  'P0002', 'Branch Manager cannot end the Brand Manager''s role');
reset role;
select t_login('00000000-0000-0000-0000-000000000002');   -- Administrator
set role authenticated;
select t_fails($$select end_assignment((select id from assignments where user_id = '00000000-0000-0000-0000-000000000001'))$$,
  'P0002', 'Administrator cannot end the Owner''s role');
reset role;
select t_login('00000000-0000-0000-0000-000000000001');   -- Owner A (the only Owner)
set role authenticated;
select t_fails($$select end_assignment((select id from assignments where user_id = '00000000-0000-0000-0000-000000000001'))$$,
  '23514', 'the only Owner cannot step down');
-- Remove "nobody" from Customer A: all their A roles end.
select t_eq((select remove_person_from_customer('00000000-0000-0000-0000-000000000011', 'a0000000-0000-0000-0000-000000000000')), 1,
  'Owner can remove a person from the customer');
reset role;
select t_login('00000000-0000-0000-0000-000000000011');
set role authenticated;
select t_eq((select count(*) from branches), 0, 'the removed person no longer sees anything');
reset role;

-- ---------------------------------------------------------------------------
-- Blocking a login (Platform only)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($$select set_user_blocked('00000000-0000-0000-0000-000000000006', true)$$,
  '42501', 'an Owner cannot block a login everywhere');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal1');
set role authenticated;
select t_fails($$select set_user_blocked('00000000-0000-0000-0000-000000000006', true)$$,
  '42501', 'Super Admin without two-step login cannot block');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select set_user_blocked('00000000-0000-0000-0000-000000000006', true);
select t_fails($$select set_user_blocked('00000000-0000-0000-0000-000000000007', true)$$,
  '23514', 'the last Owner of Customer B cannot be blocked');
reset role;
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_eq((select count(*) from branches), 0, 'a blocked person sees nothing');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select set_user_blocked('00000000-0000-0000-0000-000000000006', false);
reset role;
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_eq((select count(*) from branches), 2, 'after unblocking, Sara sees A1 and A2 again');
reset role;

-- An invite stops working if the person who sent it loses that right.
select t_login('00000000-0000-0000-0000-000000000004');   -- Brand Manager
set role authenticated;
select invite_staff('orphan@test', 'kitchen_staff', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002');
reset role;
update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000004';
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000023', 'orphan@test');
select t_login('00000000-0000-0000-0000-000000000023');
set role authenticated;
select t_eq((select accept_my_invitations()), 0, 'an invite from someone who lost their role cannot be accepted');
reset role;

-- ---------------------------------------------------------------------------
-- Audit log
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
update branches set phone = '0795555555' where id = 'a3000000-0000-0000-0000-000000000001';
select t_eq((select count(*) from audit_log), 0, 'a Branch Manager cannot read the audit log');
reset role;
select t_eq((select count(*) from audit_log
  where action = 'branch.updated' and actor_user_id = '00000000-0000-0000-0000-000000000005'
    and branch_id = 'a3000000-0000-0000-0000-000000000001'
    and new_values = '{"phone": "0795555555"}' and old_values = '{"phone": null}'), 1,
  'editing a branch records who, where, and the before/after values of only the changed field');
select t_eq((select count(*) from audit_log where action = 'assignment.granted'
  and actor_user_id = '00000000-0000-0000-0000-000000000020'), 1, 'accepting an invite is recorded');
select t_eq((select count(*) from audit_log where action = 'invitation.created'), 7, 'every invite is recorded');
select t_eq((select count(*) from audit_log where action = 'invitation.cancelled'), 1, 'cancelling an invite is recorded');
select t_eq((select count(*) from audit_log where action = 'assignment.ended'
  and actor_user_id = '00000000-0000-0000-0000-000000000005'), 1, 'ending a role is recorded with who did it');
select t_eq((select count(*) from audit_log where action in ('user.blocked', 'user.unblocked')
  and actor_user_id = '00000000-0000-0000-0000-000000000008'), 2, 'blocking and unblocking are recorded');

select t_login('00000000-0000-0000-0000-000000000001');   -- Owner A
set role authenticated;
update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000003';
select t_eq((select count(*) from audit_log where action = 'branch.archived'), 1, 'archiving a branch is recorded');
select t_eq((select count(*) from audit_log where customer_id is distinct from 'a0000000-0000-0000-0000-000000000000'), 0, 'Owner A sees only Customer A entries');
select t_eq(((select count(*) from audit_log) > 10)::int, 1, 'Owner A can read their customer''s log');
select t_fails($$update audit_log set action = 'x'$$, '42501', 'Owner cannot edit the audit log');
select t_fails($$delete from audit_log$$, '42501', 'Owner cannot delete from the audit log');
select t_fails($$insert into audit_log (action, table_name, row_id) values ('fake', 'x', 'x')$$, '42501', 'Owner cannot write fake entries');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000003')$$,
  '22023', 'cannot invite staff to an archived branch');
reset role;

select t_login('00000000-0000-0000-0000-000000000007');   -- Owner B
set role authenticated;
select t_eq((select count(*) from audit_log where customer_id = 'a0000000-0000-0000-0000-000000000000'), 0, 'Owner B sees no Customer A entries');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select t_eq((select count(*) from audit_log where customer_id is null and action = 'user.blocked'), 1, 'Super Admin can read entries with no customer (blocking)');
select t_eq(((select count(*) from audit_log where customer_id = 'a0000000-0000-0000-0000-000000000000') > 0)::int, 1, 'Super Admin can read every customer''s entries');
reset role;
-- Not even server-side code can change history.
select t_fails($$update audit_log set action = 'x'$$, '42501', 'server-side code cannot edit the audit log');
select t_fails($$delete from audit_log$$, '42501', 'server-side code cannot delete from the audit log');
select t_fails($$truncate audit_log$$, '42501', 'server-side code cannot empty the audit log');

-- ---------------------------------------------------------------------------
-- Suspended customer = read-only (owner decision, Dec 21, 2026)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select invite_staff('waiting@test', 'cashier', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select t_eq(t_rows($$update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000'$$), 1, 'Super Admin suspends Customer A');
reset role;

select t_login('00000000-0000-0000-0000-000000000001');   -- Owner A
set role authenticated;
select t_eq((select count(*) from branches), 3, 'suspended: Owner still sees all branches');
select t_eq(((select count(*) from audit_log) > 0)::int, 1, 'suspended: Owner still reads the audit log');
select t_eq(t_rows($$update branches set phone = '1'$$), 0, 'suspended: Owner cannot edit branches');
select t_eq(t_rows($$update customers set support_access_until = now() + interval '1 hour'$$), 0, 'suspended: Owner cannot change account settings');
select t_fails($$insert into brands (customer_id, name_en) values ('a0000000-0000-0000-0000-000000000000', 'x')$$, '42501', 'suspended: Owner cannot create brands');
select t_fails($$select invite_staff('x@test', 'cashier', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$,
  '42501', 'suspended: Owner cannot invite staff');
select t_fails($$select grant_role('00000000-0000-0000-0000-000000000006', 'waiter', 'a0000000-0000-0000-0000-000000000000',
  'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001')$$, '42501', 'suspended: Owner cannot give roles');
reset role;
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq(t_rows($$update branches set phone = '1'$$), 0, 'suspended: Branch Manager cannot edit their branch');
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000024', 'waiting@test');
select t_login('00000000-0000-0000-0000-000000000024');
set role authenticated;
select t_eq((select accept_my_invitations()), 0, 'suspended: invites wait until the account is reactivated');
reset role;
select t_login('00000000-0000-0000-0000-000000000007');   -- Owner B is not affected
set role authenticated;
select t_eq(t_rows($$update branches set phone = '2'$$), 1, 'another customer is not affected');
reset role;
select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
set role authenticated;
select t_eq(t_rows($$update branches set phone = '3' where id = 'a3000000-0000-0000-0000-000000000001'$$), 1, 'Platform staff can still fix data of a suspended customer');
select t_eq(t_rows($$update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000'$$), 1, 'Super Admin reactivates Customer A');
reset role;
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq(t_rows($$update branches set phone = '4' where id = 'a3000000-0000-0000-0000-000000000001'$$), 1, 'after reactivation the Owner can edit again');
reset role;
select t_login('00000000-0000-0000-0000-000000000024');
set role authenticated;
select t_eq((select accept_my_invitations()), 1, 'after reactivation the waiting invite works');
reset role;
select t_eq((select count(*) from audit_log where action = 'customer.status_changed'), 2, 'suspending and reactivating are recorded');

\o
\echo 'ALL TESTS PASSED'
