-- Tests for migration 20261223230000_opening_hours_and_qr_switch.sql
-- Checks opening hours, special days, last orders and the QR ordering switch
-- (docs/phase-3/restaurant-setup-spec.md). Dec 24, 2026 is a Thursday; all
-- branches are in Amman (UTC+3).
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

set client_min_messages = notice;
select t_eq((select count(*) from branch_ordering_settings where not qr_ordering_on and last_order_minutes = 30), 4, $l$every branch starts with QR ordering off and 30 minutes last order$l$);

reset role;
-- Branch Manager of A1
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-24 12:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$a branch without hours is closed$l$);
select t_eq(t_rows($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 4, "opens_at": "12:00", "closes_at": "16:00"}, {"weekday": 4, "opens_at": "18:00", "closes_at": "01:00"}, {"weekday": 5, "opens_at": "13:00", "closes_at": "23:00"}, {"weekday": 7, "opens_at": "20:00", "closes_at": "02:00"}]')$q$), 1, $l$Branch Manager saves the week$l$);
select t_eq((select count(*) from opening_hours), 4, $l$four periods saved$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-24 11:59+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$closed one minute before opening$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-24 12:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-24 16:00', $l$open from the opening minute$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-24 16:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$closed from the closing minute$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-24 19:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-25 01:00', $l$an evening period ends the next day$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-25 00:30+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-25 01:00', $l$00:30 still counts as open$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-25 01:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$closed at 01:00$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-28 01:30+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-28 02:00', $l$Sunday night runs into Monday$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-26 14:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$a weekday with no period is closed$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 4, "opens_at": "12:00", "closes_at": "16:00"}, {"weekday": 4, "opens_at": "15:00", "closes_at": "20:00"}]')$q$, '23514', $l$periods cannot overlap$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 4, "opens_at": "18:00", "closes_at": "02:00"}, {"weekday": 5, "opens_at": "01:00", "closes_at": "05:00"}]')$q$, '23514', $l$not even across midnight$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 7, "opens_at": "18:00", "closes_at": "02:00"}, {"weekday": 1, "opens_at": "01:00", "closes_at": "05:00"}]')$q$, '23514', $l$or from Sunday into Monday$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 8, "opens_at": "18:00", "closes_at": "20:00"}]')$q$, '22023', $l$weekdays go from 1 to 7$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"opens_at": "18:00", "closes_at": "20:00"}]')$q$, '22023', $l$a normal period needs a weekday$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', null)$q$, '22023', $l$hours cannot be empty text$l$);
select t_eq((select count(*) from opening_hours), 4, $l$a refused save changes nothing$l$);

-- Special days
select t_eq(t_rows($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Holiday', null, '2026-12-25', '2026-12-25', true, '[]')$q$), 1, $l$a closed day$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-25 14:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$a closed special day replaces normal hours$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-25 00:30+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-25 01:00', $l$but Thursday's evening still ends at 01:00$l$);
select t_eq(t_rows($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Ramadan', null, '2027-02-08', '2027-03-09', false, '[{"opens_at": "18:00", "closes_at": "02:00"}]')$q$), 1, $l$a range with its own hours$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2027-02-11 13:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), null, $l$normal hours do not count during the range$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2027-02-10 19:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '02-11 02:00', $l$the special hours do, on every day of it$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2027-03-10 01:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '03-10 02:00', $l$the last night runs past midnight$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2027-03-11 13:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '03-11 16:00', $l$normal hours return after the range$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Clash', null, '2027-03-09', '2027-03-12', true, '[]')$q$, '23514', $l$two special days cannot share a date$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Bad', null, '2027-05-02', '2027-05-01', true, '[]')$q$, '23514', $l$a range cannot end before it starts$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Bad', null, '2027-05-01', '2027-05-01', false, '[]')$q$, '22023', $l$an open special day needs hours$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, ' ', null, '2027-05-01', '2027-05-01', true, '[]')$q$, '23514', $l$a special day needs a name$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000001', null, 'Bad', null, '2027-05-01', '2027-05-03', false, '[{"opens_at": "18:00", "closes_at": "02:00"}, {"opens_at": "01:00", "closes_at": "03:00"}]')$q$, '23514', $l$special periods cannot overlap the next night$l$);
select t_eq(t_rows($q$select save_special_day('a3000000-0000-0000-0000-000000000001', (select id from special_days where name_en = 'Ramadan'), 'Ramadan', null, '2027-02-08', '2027-03-08', false, '[{"opens_at": "19:00", "closes_at": "02:00"}]')$q$), 1, $l$a special day can be changed, keeping its own dates$l$);
select t_eq((select count(*) from opening_hours where special_day_id = (select id from special_days where name_en = 'Ramadan') and opens_at = '19:00'), 1, $l$its hours were replaced$l$);
select t_eq(t_rows($q$select remove_special_day((select id from special_days where name_en = 'Holiday'))$q$), 1, $l$a special day can be removed$l$);
select t_text(to_char(branch_open_until('a3000000-0000-0000-0000-000000000001', '2026-12-25 14:00+03') at time zone 'Asia/Amman', 'MM-DD HH24:MI'), '12-25 23:00', $l$then normal hours count again$l$);

-- The switch
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 13:00+03'), 'off', $l$QR ordering is off until someone turns it on$l$);
select t_fails($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000001', 30)$q$, '22023', $l$what is off cannot be paused$l$);
select t_eq(t_rows($q$select set_qr_ordering('a3000000-0000-0000-0000-000000000001', true)$q$), 1, $l$Branch Manager turns it on$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 13:00+03'), 'open', $l$open during opening hours$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 15:29+03'), 'open', $l$31 minutes before closing: open$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 15:30+03'), 'last_order_passed', $l$30 minutes before closing: last order passed$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 17:00+03'), 'closed', $l$closed between periods$l$);
select t_eq(t_rows($q$select set_last_order_minutes('a3000000-0000-0000-0000-000000000001', 0)$q$), 1, $l$last order time can be 0$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 15:59+03'), 'open', $l$then guests can order until closing$l$);
select t_fails($q$select set_last_order_minutes('a3000000-0000-0000-0000-000000000001', 241)$q$, '22023', $l$at most 240 minutes$l$);
select t_eq(t_rows($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[{"weekday": 1, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 2, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 3, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 4, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 5, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 6, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 7, "opens_at": "00:00", "closes_at": "00:00"}]')$q$), 1, $l$a branch can be open day and night$l$);
select t_eq(t_rows($q$select set_last_order_minutes('a3000000-0000-0000-0000-000000000001', 30)$q$), 1, $l$with 30 minutes last order$l$);
select t_text(qr_ordering_status('a3000000-0000-0000-0000-000000000001', '2026-12-24 23:45+03'), 'open', $l$a branch that never closes has no last order at midnight$l$);
select t_fails($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000001', 20)$q$, '22023', $l$only 15, 30 or 60 minutes$l$);
select t_eq(t_rows($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000001', 30, ' Kitchen is full ')$q$), 1, $l$pause for 30 minutes$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001'))::text, 'paused', $l$paused now$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001', now() + interval '29 minutes'))::text, 'paused', $l$still paused after 29 minutes$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001', now() + interval '30 minutes'))::text, 'open', $l$the pause ends by itself$l$);
select t_eq(t_rows($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000001')$q$), 1, $l$pause until resumed$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001', now() + interval '3 days'))::text, 'paused', $l$an open-ended pause does not end by itself$l$);
select t_eq(t_rows($q$select resume_qr_ordering('a3000000-0000-0000-0000-000000000001')$q$), 1, $l$resume$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001'))::text, 'open', $l$open again$l$);
select t_fails($q$update branch_ordering_settings set qr_ordering_on = false$q$, '42501', $l$the settings cannot be edited directly$l$);
select t_fails($q$delete from opening_hours$q$, '42501', $l$nor the hours$l$);
select t_fails($q$select set_qr_ordering('a3000000-0000-0000-0000-000000000002', true)$q$, 'P0002', $l$Branch Manager cannot touch another branch$l$);
select t_fails($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000002', 15)$q$, 'P0002', $l$or pause it$l$);

reset role;
-- Waiter of A1
select t_login('00000000-0000-0000-0000-000000000013');
set role authenticated;
select t_eq((select count(*) from branch_ordering_settings), 1, $l$Waiter sees the settings of their own branch only$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001'))::text, 'open', $l$Waiter can see whether QR ordering is open$l$);
select t_fails($q$select pause_qr_ordering('a3000000-0000-0000-0000-000000000001', 15)$q$, '42501', $l$Waiter cannot pause$l$);
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000001', '[]')$q$, '42501', $l$Waiter cannot change hours$l$);
select t_fails($q$select remove_special_day((select id from special_days where name_en = 'Ramadan'))$q$, '42501', $l$or remove a special day$l$);

reset role;
-- Group Manager
select t_login('00000000-0000-0000-0000-000000000003');
set role authenticated;
select t_fails($q$select set_last_order_minutes('a3000000-0000-0000-0000-000000000001', 10)$q$, '42501', $l$Group Manager is view-only$l$);

reset role;
-- Brand Manager of A Burgers
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq(t_rows($q$select set_opening_hours('a3000000-0000-0000-0000-000000000002', '[{"weekday": 1, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 2, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 3, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 4, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 5, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 6, "opens_at": "00:00", "closes_at": "00:00"}, {"weekday": 7, "opens_at": "00:00", "closes_at": "00:00"}]')$q$), 1, $l$Brand Manager sets hours of another branch of the brand$l$);
select t_fails($q$select save_special_day('a3000000-0000-0000-0000-000000000002', (select id from special_days where name_en = 'Ramadan'), 'X', null, '2027-01-01', '2027-01-01', true)$q$, 'P0002', $l$a special day cannot be changed through another branch$l$);

reset role;
-- Owner of Customer B
select t_login('00000000-0000-0000-0000-000000000007');
set role authenticated;
select t_eq((select (select count(*) from opening_hours) + (select count(*) from special_days)), 0, $l$Customer B sees none of Customer A's hours$l$);
select t_text((select qr_ordering_status('a3000000-0000-0000-0000-000000000001'))::text, null, $l$and gets no status for Customer A's branch$l$);
select t_fails($q$select set_qr_ordering('a3000000-0000-0000-0000-000000000001', false)$q$, 'P0002', $l$and cannot switch it off$l$);

reset role;
-- Audit log
select t_eq((select count(*) from audit_log where action = 'opening_hours.updated'), 3, $l$opening_hours.updated recorded$l$);
select t_eq((select count(*) from audit_log where action = 'opening_hours.last_order_changed'), 2, $l$opening_hours.last_order_changed recorded$l$);
select t_eq((select count(*) from audit_log where action = 'special_day.created'), 2, $l$special_day.created recorded$l$);
select t_eq((select count(*) from audit_log where action = 'special_day.updated'), 1, $l$special_day.updated recorded$l$);
select t_eq((select count(*) from audit_log where action = 'special_day.removed'), 1, $l$special_day.removed recorded$l$);
select t_eq((select count(*) from audit_log where action = 'qr_ordering.turned_on'), 1, $l$qr_ordering.turned_on recorded$l$);
select t_eq((select count(*) from audit_log where action = 'qr_ordering.paused'), 2, $l$qr_ordering.paused recorded$l$);
select t_eq((select count(*) from audit_log where action = 'qr_ordering.resumed'), 1, $l$qr_ordering.resumed recorded$l$);
select t_eq((select count(*) from audit_log where action = 'qr_ordering.paused' and actor_user_id = '00000000-0000-0000-0000-000000000005' and new_values ->> 'reason' = 'Kitchen is full'), 1, $l$the log shows who paused and why$l$);

update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';

reset role;
-- Owner of the suspended Customer A
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($q$select set_qr_ordering('a3000000-0000-0000-0000-000000000001', false)$q$, '42501', $l$a suspended customer is read-only$l$);

reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';
update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000002';

reset role;
-- Owner, with branch A2 archived
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($q$select set_opening_hours('a3000000-0000-0000-0000-000000000002', '[]')$q$, '22023', $l$an archived branch cannot be changed$l$);

reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t_fails($q$select * from special_days$q$, '42501', $l$visitors who are not signed in cannot read special_days$l$);
select t_fails($q$select * from opening_hours$q$, '42501', $l$visitors who are not signed in cannot read opening_hours$l$);
select t_fails($q$select * from branch_ordering_settings$q$, '42501', $l$visitors who are not signed in cannot read branch_ordering_settings$l$);
select t_fails($q$select qr_ordering_status('a3000000-0000-0000-0000-000000000001')$q$, '42501', $l$or ask for the status$l$);
select t_fails($q$select set_qr_ordering('a3000000-0000-0000-0000-000000000001', false)$q$, '42501', $l$or use the switch$l$);
reset role;
