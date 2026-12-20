-- Tests for migration 20261220200000_create_organization_tables.sql
-- Each block raises an error (and stops the run) if a rule does not hold.
\set ON_ERROR_STOP on
set client_min_messages = warning;

-- Test data: Customer A (1 legal entity, 2 brands, 3 branches), Customer B.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000aa');
insert into customers (id, name_en, name_ar) values
  ('a0000000-0000-0000-0000-000000000000', 'Customer A', 'العميل أ'),
  ('b0000000-0000-0000-0000-000000000000', 'Customer B', null);
insert into legal_entities (id, customer_id, name_en, tax_number) values
  ('a1000000-0000-0000-0000-000000000000', 'a0000000-0000-0000-0000-000000000000', 'A Co', '123'),
  ('b1000000-0000-0000-0000-000000000000', 'b0000000-0000-0000-0000-000000000000', 'B Co', '456');
insert into brands (id, customer_id, legal_entity_id, name_en) values
  ('a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a1000000-0000-0000-0000-000000000000', 'A Burgers'),
  ('a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', null, 'A Cafe'),
  ('b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', null, 'B Grill');
insert into branches (id, brand_id, customer_id, name_ar) values
  ('a3000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'عبدون'),
  ('a3000000-0000-0000-0000-000000000002', 'a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'الصويفية'),
  ('a3000000-0000-0000-0000-000000000003', 'a2000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'Cafe 1'),
  ('b3000000-0000-0000-0000-000000000001', 'b2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'B Main');

-- Helper: run a statement and require it to fail.
create function pg_temp.expect_error(stmt text, label text) returns void language plpgsql as $$
begin
  begin
    execute stmt;
  exception when others then
    -- Only integrity errors (SQLSTATE class 23) count; a typo or missing
    -- table must not be mistaken for a working rule.
    if sqlstate not like '23%' then
      raise exception 'FAIL: % (wrong error %: %)', label, sqlstate, sqlerrm;
    end if;
    raise notice 'PASS: %', label;
    return;
  end;
  raise exception 'FAIL: % (statement succeeded but should have failed)', label;
end $$;

set client_min_messages = notice;
\o /dev/null

-- Rule 1: brand cannot link to another customer's legal entity
select pg_temp.expect_error($$insert into brands (customer_id, legal_entity_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'b1000000-0000-0000-0000-000000000000', 'Bad')$$,
  'brand cannot use another customer''s legal entity (insert)');
select pg_temp.expect_error($$update brands set legal_entity_id = 'b1000000-0000-0000-0000-000000000000'
  where id = 'a2000000-0000-0000-0000-000000000002'$$,
  'brand cannot use another customer''s legal entity (update)');

-- Rule 2: branch customer must match its brand's customer
select pg_temp.expect_error($$insert into branches (brand_id, customer_id, name_en)
  values ('a2000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'Bad')$$,
  'branch cannot claim a different customer than its brand');
select pg_temp.expect_error($$update branches set brand_id = 'b2000000-0000-0000-0000-000000000001'
  where id = 'a3000000-0000-0000-0000-000000000001'$$,
  'branch cannot move to a brand of another customer');

-- Rule 3: customer_id is locked
select pg_temp.expect_error($$update brands set customer_id = 'b0000000-0000-0000-0000-000000000000'
  where id = 'a2000000-0000-0000-0000-000000000002'$$, 'brand customer_id cannot change');
select pg_temp.expect_error($$update legal_entities set customer_id = 'b0000000-0000-0000-0000-000000000000'
  where id = 'a1000000-0000-0000-0000-000000000000'$$, 'legal entity customer_id cannot change');
select pg_temp.expect_error($$update branches set customer_id = 'b0000000-0000-0000-0000-000000000000'
  where id = 'a3000000-0000-0000-0000-000000000003'$$, 'branch customer_id cannot change');

-- Rule 4: at least one name
select pg_temp.expect_error($$insert into customers (name_en, name_ar) values (null, '  ')$$,
  'customer needs a name in at least one language');
select pg_temp.expect_error($$insert into brands (customer_id) values ('a0000000-0000-0000-0000-000000000000')$$,
  'brand needs a name');

-- Rule 5: no deleting parents that have children
select pg_temp.expect_error($$delete from customers where id = 'a0000000-0000-0000-0000-000000000000'$$,
  'customer with brands cannot be deleted');
select pg_temp.expect_error($$delete from brands where id = 'a2000000-0000-0000-0000-000000000001'$$,
  'brand with branches cannot be deleted');
select pg_temp.expect_error($$delete from legal_entities where id = 'a1000000-0000-0000-0000-000000000000'$$,
  'legal entity used by a brand cannot be deleted');

-- Value checks
select pg_temp.expect_error($$update branches set time_zone = 'Mars/Olympus' where id = 'a3000000-0000-0000-0000-000000000001'$$,
  'invalid time zone rejected');
select pg_temp.expect_error($$update customers set status = 'deleted' where id = 'b0000000-0000-0000-0000-000000000000'$$,
  'unknown customer status rejected');
select pg_temp.expect_error($$update customers set default_currency = 'jd' where id = 'b0000000-0000-0000-0000-000000000000'$$,
  'bad currency code rejected');

-- updated_at changes on update (separate statements = separate times)
create temp table ts as select updated_at as before_ts from brands where id = 'a2000000-0000-0000-0000-000000000002';
select pg_sleep(0.01);
update brands set name_ar = 'مقهى' where id = 'a2000000-0000-0000-0000-000000000002';
do $$
begin
  if not exists (select 1 from brands b, ts where b.id = 'a2000000-0000-0000-0000-000000000002' and b.updated_at > ts.before_ts) then
    raise exception 'FAIL: updated_at did not change';
  end if;
  raise notice 'PASS: updated_at is refreshed on every change';
end $$;

-- created_by is filled from the logged-in user
do $$
declare who uuid;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000aa', true);
  insert into customers (name_en) values ('Created by user') returning created_by into who;
  if who is distinct from '00000000-0000-0000-0000-0000000000aa' then
    raise exception 'FAIL: created_by not filled from auth.uid(), got %', who;
  end if;
  raise notice 'PASS: created_by records who created the row';
end $$;

-- Archiving (soft delete) is allowed
update branches set archived_at = now() where id = 'a3000000-0000-0000-0000-000000000003';
\echo 'PASS: archiving a branch works'

-- Security: RLS on for every table
do $$
declare t text;
begin
  for t in select unnest(array['customers','legal_entities','brands','branches']) loop
    if not (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass) then
      raise exception 'FAIL: RLS is off on %', t;
    end if;
  end loop;
  raise notice 'PASS: RLS is on for all 4 tables';
end $$;

-- Security: browser roles (anon = logged out, authenticated = logged in) see nothing
do $$
declare r text; t text;
begin
  foreach r in array array['anon','authenticated'] loop
    foreach t in array array['customers','legal_entities','brands','branches'] loop
      execute format('set local role %I', r);
      begin
        execute format('select count(*) from public.%I', t);
        reset role;
        raise exception 'FAIL: role % could read %', r, t;
      exception when insufficient_privilege then
        reset role;
      end;
      execute format('set local role %I', r);
      begin
        execute format('delete from public.%I', t);
        reset role;
        raise exception 'FAIL: role % could delete from %', r, t;
      exception when insufficient_privilege then
        reset role;
      end;
    end loop;
  end loop;
  raise notice 'PASS: logged-out and logged-in users cannot read or change any table';
end $$;

\echo 'ALL TESTS PASSED'
