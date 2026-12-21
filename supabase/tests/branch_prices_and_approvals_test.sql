-- Tests for migration 20261221220000_branch_prices_and_approvals.sql
-- Sold-out switches, price requests, approvals, the threshold rule and
-- delegation (docs/phase-2/menus-and-prices-spec.md sections 5 and 6).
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

-- Price of an item at a branch today (NULL = brand price). Test helper.
create function public.t_price(branch text, product text, option text default null) returns text
language sql as $$
  select coalesce(public.branch_override_price(branch::uuid, product::uuid, option::uuid,
                    (now() at time zone 'Asia/Amman')::date)::text, 'brand');
$$;
grant execute on function public.t_price(text, text, text) to authenticated;

-- Make a request and return its id as text (fails the test if refused).
create function public.t_request(branch text, product text, option text, price numeric, reason text default 'Higher rent')
returns text language sql as $$
  select public.request_branch_price(branch::uuid, product::uuid, option::uuid, price, null, reason)::text;
$$;
grant execute on function public.t_request(text, text, text, numeric, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Test data
-- Customer A: "A Burgers" (A1, A2) and "A Cafe" (A3). Customer B: B1.
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner.a@test'),
  ('00000000-0000-0000-0000-000000000002', 'admin.a@test'),
  ('00000000-0000-0000-0000-000000000003', 'groupmgr.a@test'),
  ('00000000-0000-0000-0000-000000000004', 'brandmgr.burgers@test'),
  ('00000000-0000-0000-0000-000000000005', 'branchmgr.a1@test'),
  ('00000000-0000-0000-0000-000000000006', 'cashier.a1@test'),
  ('00000000-0000-0000-0000-000000000007', 'owner.b@test'),
  ('00000000-0000-0000-0000-000000000013', 'brandmgr.cafe@test'),
  ('00000000-0000-0000-0000-000000000014', 'both.roles@test'),
  ('00000000-0000-0000-0000-000000000015', 'supervisor.burgers@test');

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
  ('00000000-0000-0000-0000-000000000003', 'customer_group_manager', 'customer', 'a0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000004', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000005', 'branch_manager',         'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000006', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000013', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000014', 'branch_manager',         'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000002', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000014', 'brand_manager',          'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000015', 'brand_supervisor',       'brand',    'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', null, now() - interval '1 day');

insert into menu_categories (id, customer_id, brand_id, name_en) values
  ('a4000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Burgers'),
  ('a4000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'Hot drinks');
insert into products (id, customer_id, brand_id, category_id, name_en, price) values
  ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Classic Burger', 5.000),
  ('a5000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a4000000-0000-0000-0000-000000000002', 'Latte', 2.250);
insert into option_groups (id, customer_id, brand_id, name_en, min_choices, max_choices) values
  ('a6000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Size', 1, 1);
insert into options (id, customer_id, brand_id, option_group_id, name_en, price) values
  ('a8000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 'Large', 1.500);

-- Request ids are kept here between steps (test-only).
create table public.t_ids (name text primary key, id uuid);
grant select, insert, update on public.t_ids to authenticated;
create function public.t_keep(name text, id text) returns void language sql as $$
  insert into public.t_ids values (name, id::uuid) on conflict (name) do update set id = excluded.id;
$$;
create function public.t_id(name text) returns uuid language sql stable as $$
  select id from public.t_ids where t_ids.name = t_id.name;
$$;
grant execute on function public.t_keep(text, text), public.t_id(text) to authenticated;

set client_min_messages = notice;

-- ---------------------------------------------------------------------------
-- Sold out and hidden (decision Q7)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq(t_rows($$insert into branch_item_states (customer_id, brand_id, branch_id, product_id, sold_out)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', true)$$), 1,
  'Branch Manager A1 marks the Classic Burger sold out at A1');
select t_eq(t_rows($$update branch_item_states set sold_out = false, hidden = true
  where branch_id = 'a3000000-0000-0000-0000-000000000001'$$), 1, 'Branch Manager A1 hides it instead');
select t_eq(t_rows($$insert into branch_item_states (customer_id, brand_id, branch_id, option_id, sold_out)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a3000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000002', true)$$), 1,
  'Branch Manager A1 marks the Large size sold out');
select t_fails($$insert into branch_item_states (customer_id, brand_id, branch_id, option_id, sold_out)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a3000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000002', false)$$,
  '23505', 'one switch row per item per branch');
select t_fails($$update branch_item_states set hidden = true where option_id is not null$$,
  '23514', 'single options cannot be hidden, only sold out');
select t_fails($$insert into branch_item_states (customer_id, brand_id, branch_id, product_id, sold_out)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', true)$$,
  '42501', 'Branch Manager A1 cannot switch items at A2');

select t_login('00000000-0000-0000-0000-000000000006');
select t_eq(t_rows($$update branch_item_states set sold_out = false$$), 0, 'a Cashier cannot change sold-out switches yet');
select t_eq((select count(*) from branch_item_states), 2, 'a Cashier can see the switches of the brand');

select t_login('00000000-0000-0000-0000-000000000004');
select t_eq(t_rows($$insert into branch_item_states (customer_id, brand_id, branch_id, product_id, sold_out)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', true)$$), 1,
  'the Brand Manager can switch items at any branch of the brand');
reset role;
select t_eq((select count(*) from branch_item_states where updated_by = '00000000-0000-0000-0000-000000000005'
             and branch_id = 'a3000000-0000-0000-0000-000000000001' and product_id is not null), 1,
  'each switch records who last changed it');
select t_eq((select count(*) from audit_log where action like 'branch_item_state.%'), 4, 'switches are in the audit log');

-- ---------------------------------------------------------------------------
-- Price requests: who may ask, and what is refused
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.500)$$,
  '42501', 'a Cashier cannot ask for a branch price');

select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('classic', t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.500));
select t_eq((select count(*) from price_requests where status = 'pending'), 1, 'Branch Manager A1 asks for 5.500 at A1');
select t_text((select change_percent::text from price_requests where id = t_id('classic')), '10.00',
  'the request shows the change in percent');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.600)$$,
  '23505', 'only one open request per item per branch');
select t_keep('large', t_request('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002', 2.000));
select t_eq((select count(*) from price_requests where option_id is not null), 1, 'options can be requested too (decision Q4)');
select t_fails($$select request_branch_price('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', null, 6, null, 'x')$$,
  '42501', 'Branch Manager A1 cannot ask for A2');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000004', null, 3)$$,
  '22023', 'a Cafe product cannot be requested at a Burgers branch');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000002', 3)$$,
  '22023', 'a request is for one product or one option');
reset role;
update price_requests set status = 'cancelled' where id = t_id('classic');
set role authenticated;
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.500, '  ')$$,
  '22023', 'a reason is required');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.0001)$$,
  '22023', 'a price with 4 decimals is refused');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 5.000)$$,
  '22023', 'asking for the current price is refused');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, null)$$,
  '22023', 'going back to the brand price is refused when there is no branch price');
select t_fails($$select request_branch_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 6,
  (now() at time zone 'Asia/Amman')::date - 1, 'Late')$$, '22023', 'a start date in the past is refused');
reset role;
update price_requests set status = 'pending' where id = t_id('classic');

select t_fails($$insert into price_requests (customer_id, brand_id, branch_id, product_id, brand_price, current_price,
  requested_price, change_percent, starts_on, reason, requested_by) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001',
   'a5000000-0000-0000-0000-000000000001', 5, 5, 1, -80, current_date, 'x', '00000000-0000-0000-0000-000000000005')$$,
  '23505', '(setup) the database itself refuses a second open request');
set role authenticated;
select t_fails($$insert into branch_price_overrides (customer_id, brand_id, branch_id, product_id, price, starts_on, price_request_id)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001',
          'a5000000-0000-0000-0000-000000000001', 1, current_date, t_id('classic'))$$,
  '42501', 'nobody can write a branch price directly, only through an approval');
select t_fails($$update price_requests set status = 'approved'$$, '42501', 'nobody can approve by editing the request');

-- ---------------------------------------------------------------------------
-- Who may decide (decision Q5)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000003');
select t_fails($$select decide_price_request(t_id('classic'), true)$$, '42501', 'a Group Manager cannot approve');
select t_login('00000000-0000-0000-0000-000000000013');
select t_fails($$select decide_price_request(t_id('classic'), true)$$, '42501', 'the Cafe Brand Manager cannot approve Burgers requests');
select t_login('00000000-0000-0000-0000-000000000007');
select t_fails($$select decide_price_request(t_id('classic'), true)$$, '42501', 'Owner B cannot approve Customer A requests');
select t_eq((select count(*) from price_requests) + (select count(*) from branch_price_overrides)
            + (select count(*) from branch_item_states), 0, 'Owner B sees none of Customer A''s requests, prices or switches');

select t_login('00000000-0000-0000-0000-000000000004');
select t_fails($$select decide_price_request(t_id('classic'), false)$$, '22023', 'a rejection needs a reason');
select t_text(decide_price_request(t_id('classic'), true, 'OK for A1'), 'approved', 'the Brand Manager approves');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), '5.500',
  'A1 now charges 5.500');
select t_text(t_price('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001'), 'brand',
  'A2 still uses the brand price');
select t_text((select price::text from products where id = 'a5000000-0000-0000-0000-000000000001'), '5.000',
  'the brand price is unchanged');
select t_fails($$select decide_price_request(t_id('classic'), true)$$, '22023', 'a closed request cannot be decided again');
select t_text(decide_price_request(t_id('large'), false, 'Keep 1.500'), 'rejected', 'the Brand Manager rejects the Large request');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002'), 'brand',
  'a rejected request changes nothing');

-- No self-approval, even with two roles
select t_login('00000000-0000-0000-0000-000000000014');
select t_keep('a2', t_request('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001', null, 4.500, 'Students nearby'));
select t_fails($$select decide_price_request(t_id('a2'), true)$$, '42501',
  'someone who is both Branch Manager and Brand Manager cannot approve their own request');
select t_login('00000000-0000-0000-0000-000000000004');
select t_text(decide_price_request(t_id('a2'), true), 'approved', 'another Brand Manager approves it');
select t_text(t_price('a3000000-0000-0000-0000-000000000002', 'a5000000-0000-0000-0000-000000000001'), '4.500',
  'A2 now charges 4.500 (a lower price works too)');

-- Cancelling
select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('large2', t_request('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002', 1.750));
select t_login('00000000-0000-0000-0000-000000000004');
select t_fails($$select cancel_price_request(t_id('large2'))$$, '42501', 'only the requester can cancel');
select t_login('00000000-0000-0000-0000-000000000005');
select cancel_price_request(t_id('large2'));
select t_eq((select count(*) from price_requests where id = t_id('large2') and status = 'cancelled'), 1, 'the requester cancels');
select t_fails($$select cancel_price_request(t_id('classic'))$$, '22023', 'an approved request cannot be cancelled');

-- ---------------------------------------------------------------------------
-- Threshold rule (decision Q6) and who may change it
-- ---------------------------------------------------------------------------
select t_eq((select count(*) from approval_rules), 0, 'by default there is no rule row (threshold off)');
select t_login('00000000-0000-0000-0000-000000000002');
select t_fails($$insert into approval_rules (customer_id, threshold_enabled, threshold_percent)
  values ('a0000000-0000-0000-0000-000000000000', true, 20)$$, '42501', 'an Administrator cannot set approval rules by default');
select t_login('00000000-0000-0000-0000-000000000001');
select t_eq(t_rows($$insert into approval_rules (customer_id, threshold_enabled, threshold_percent)
  values ('a0000000-0000-0000-0000-000000000000', true, 20)$$), 1, 'the Owner turns on the 20% threshold rule');
select t_fails($$update approval_rules set threshold_percent = 0$$, '23514', 'the threshold must be above 0%');

select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('big', t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 7.000));
select t_text((select change_percent::text from price_requests where id = t_id('big')), '27.27', 'from 5.500 to 7.000 is +27.27%');
select t_login('00000000-0000-0000-0000-000000000004');
select t_text(decide_price_request(t_id('big'), true), 'awaiting_final', 'the Brand Manager''s approval is not enough above 20%');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), '5.500',
  'nothing changes while it waits');
select t_fails($$select decide_price_request(t_id('big'), true)$$, '42501', 'a Brand Manager cannot give the second approval');
select t_login('00000000-0000-0000-0000-000000000002');
select t_text(decide_price_request(t_id('big'), true), 'approved', 'an Administrator gives the second approval');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), '7.000',
  'A1 now charges 7.000');
select t_eq((select count(*) from branch_price_overrides where branch_id = 'a3000000-0000-0000-0000-000000000001'
             and product_id is not null and ends_on is null), 1, 'the older A1 branch price was ended');

select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('small', t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 7.100));
select t_login('00000000-0000-0000-0000-000000000004');
select t_text(decide_price_request(t_id('small'), true), 'approved', 'a small change needs only the Brand Manager');

select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('owner', t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 9.000));
select t_login('00000000-0000-0000-0000-000000000001');
select t_text(decide_price_request(t_id('owner'), true), 'approved', 'when the Owner approves first, one approval is enough');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), '9.000',
  'A1 now charges 9.000');

-- Owner lets the Administrator change rules
select t_eq(t_rows($$insert into approval_rule_managers (customer_id, user_id)
  values ('a0000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002')$$), 1,
  'the Owner lets the Administrator change approval rules');
select t_fails($$insert into approval_rule_managers (customer_id, user_id)
  values ('a0000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003')$$,
  '23514', 'only an Administrator can be given that right');
select t_login('00000000-0000-0000-0000-000000000002');
select t_eq(t_rows($$update approval_rules set threshold_percent = 25$$), 1, 'the Administrator can now change the rule');
select t_fails($$insert into approval_rule_managers (customer_id, user_id)
  values ('a0000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002')$$,
  '42501', 'an Administrator cannot hand out that right');
select t_login('00000000-0000-0000-0000-000000000001');
select t_eq(t_rows($$update approval_rule_managers set ended_at = now()$$), 1, 'the Owner takes the right back');
select t_login('00000000-0000-0000-0000-000000000002');
select t_eq(t_rows($$update approval_rules set threshold_percent = 30$$), 0, 'then the Administrator cannot change rules');
select t_login('00000000-0000-0000-0000-000000000004');
select t_eq(t_rows($$update approval_rules set threshold_enabled = false$$), 0, 'a Brand Manager cannot change rules');
select t_eq((select count(*) from approval_rules), 1, 'but can read them');

-- Going back to the brand price
select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('back', t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, null, 'Rent went down'));
select t_login('00000000-0000-0000-0000-000000000001');
select t_text(decide_price_request(t_id('back'), true), 'approved', 'the Owner approves going back to the brand price');
select t_text(t_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001'), 'brand',
  'A1 uses the brand price again');

-- ---------------------------------------------------------------------------
-- Delegation (decision Q8)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
select t_fails($$insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, ends_at)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000015', now() + interval '31 days')$$,
  '23514', 'a delegation can last at most 30 days');
select t_fails($$insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, ends_at)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000006', now() + interval '7 days')$$,
  '23514', 'you cannot delegate to branch staff');
select t_fails($$insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, ends_at)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000015', now() + interval '7 days')$$,
  '42501', 'you can only lend your own approval power');
select t_fails($$insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, ends_at)
  values ('a0000000-0000-0000-0000-000000000000', null,
          '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000002', now() + interval '7 days')$$,
  '42501', 'a Brand Manager cannot lend power over the whole customer');
select t_eq(t_rows($$insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, ends_at, reason)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000015', now() + interval '7 days', 'Holiday')$$), 1,
  'the Brand Manager lends approval power to the Brand Supervisor for 7 days');

select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('deleg', t_request('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002', 1.600));
select t_login('00000000-0000-0000-0000-000000000015');
select t_eq((select count(*) from price_requests where id = t_id('deleg')), 1, 'the stand-in can see the request');
select t_fails($$select decide_price_request(t_id('deleg'), true)$$, '42501', 'the stand-in has no approval power of their own');
select t_text(decide_price_request(t_id('deleg'), true, null, '00000000-0000-0000-0000-000000000004'), 'approved',
  'the stand-in approves on behalf of the Brand Manager');
select t_eq((select count(*) from price_requests where id = t_id('deleg')
             and decided_by = '00000000-0000-0000-0000-000000000015'
             and decided_on_behalf_of = '00000000-0000-0000-0000-000000000004'), 1,
  'the decision records both names');
reset role;
update assignments set ends_at = now() where user_id = '00000000-0000-0000-0000-000000000015';
set role authenticated;
select t_fails($$select decide_price_request(t_id('deleg'), true, null, '00000000-0000-0000-0000-000000000004')$$,
  '42501', 'a stand-in who no longer works at the brand cannot use the delegation');
reset role;
update assignments set ends_at = null where user_id = '00000000-0000-0000-0000-000000000015';
set role authenticated;
select t_fails($$select decide_price_request(t_id('deleg'), true, null, '00000000-0000-0000-0000-000000000001')$$,
  '42501', 'the stand-in cannot act for someone who did not delegate');

select t_login('00000000-0000-0000-0000-000000000004');
select t_fails($$update approval_delegations set ends_at = now() + interval '20 days'$$, '42501',
  'a delegation''s dates cannot be changed from the app');
select t_eq(t_rows($$update approval_delegations set ended_early_at = now()$$), 1, 'the Brand Manager ends the delegation early');
select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('deleg2', t_request('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002', 1.700));
select t_login('00000000-0000-0000-0000-000000000015');
select t_fails($$select decide_price_request(t_id('deleg2'), true, null, '00000000-0000-0000-0000-000000000004')$$,
  '42501', 'after it ends, the stand-in cannot approve');
reset role;
-- A delegation that ran out by itself (made in the past by the database owner).
insert into approval_delegations (customer_id, brand_id, from_user_id, to_user_id, starts_at, ends_at)
values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000015',
        now() - interval '10 days', now() - interval '1 minute');
set role authenticated;
select t_fails($$select decide_price_request(t_id('deleg2'), true, null, '00000000-0000-0000-0000-000000000004')$$,
  '42501', 'an expired delegation gives no power, with no job needed to end it');

-- ---------------------------------------------------------------------------
-- Expiry after 14 days
-- ---------------------------------------------------------------------------
reset role;
update price_requests set expires_at = now() - interval '1 minute' where id = t_id('deleg2');
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_fails($$select decide_price_request(t_id('deleg2'), true)$$, '22023', 'an expired request cannot be approved');
select t_login('00000000-0000-0000-0000-000000000005');
select t_keep('again', t_request('a3000000-0000-0000-0000-000000000001', null, 'a8000000-0000-0000-0000-000000000002', 1.700));
select t_eq((select count(*) from price_requests where id = t_id('deleg2') and status = 'expired'), 1,
  'sending it again closes the old one as expired');

-- ---------------------------------------------------------------------------
-- Who sees requests
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000006');
select t_eq((select count(*) from price_requests), 0, 'a Cashier does not see price requests');
select t_eq(((select count(*) from branch_price_overrides where branch_id = 'a3000000-0000-0000-0000-000000000001') > 0)::int, 1, 'a Cashier sees the branch prices');
select t_login('00000000-0000-0000-0000-000000000003');
select t_eq(((select count(*) from price_requests) > 5)::int, 1, 'a Group Manager sees the requests (view only)');
select t_login('00000000-0000-0000-0000-000000000013');
select t_eq((select count(*) from price_requests), 0, 'the Cafe Brand Manager sees no Burgers requests');

-- ---------------------------------------------------------------------------
-- Suspended customer: read-only
-- ---------------------------------------------------------------------------
reset role;
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($$select decide_price_request(t_id('again'), true)$$, '42501', 'a suspended Owner cannot approve');
select t_login('00000000-0000-0000-0000-000000000005');
select t_fails($$select t_request('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 8)$$,
  '42501', 'a suspended Branch Manager cannot ask');
select t_eq(t_rows($$update branch_item_states set hidden = false$$), 0, 'a suspended Branch Manager cannot switch items');
select t_eq(((select count(*) from price_requests) > 0)::int, 1, 'but can still see their requests');
reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

-- ---------------------------------------------------------------------------
-- Audit log and logged-out visitors
-- ---------------------------------------------------------------------------
select t_eq((select count(*) from audit_log where action = 'price_request.created'), 11, 'every request is in the audit log');
select t_eq((select count(*) from audit_log where action = 'price_request.status_changed'
             and new_values ->> 'status' = 'approved'), 7, 'every approval is in the audit log');
select t_eq((select count(*) from audit_log where action = 'branch_price_override.created'), 6,
  'every new branch price is in the audit log');
select t_eq((select count(*) from audit_log where action = 'approval_rule.created'
             and actor_user_id = '00000000-0000-0000-0000-000000000001'), 1, 'turning on the rule is in the audit log');
select t_eq((select count(*) from audit_log where action like 'approval_delegation.%'), 3, 'delegations are in the audit log');

set role anon;
select t_fails($$select request_branch_price('a3000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', null, 6, null, 'x')$$,
  '42501', 'a logged-out visitor cannot ask for prices');
select t_fails($$select count(*) from branch_price_overrides$$, '42501', 'a logged-out visitor cannot read branch prices');
reset role;

\o
select 'branch_prices_and_approvals_test: all checks passed' as result;
