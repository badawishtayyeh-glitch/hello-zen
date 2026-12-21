-- Tests for migration 20261221230000_product_photos.sql
-- Logs in as made-up people and checks the product photo rules from
-- docs/phase-2/menus-and-prices-spec.md. Any failure stops the run with "FAIL: ...".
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
-- Customer A: brand "A Burgers" (branches A1, A2) and brand "A Cafe" (A3).
-- Customer B: brand "B Grill" (B1).
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner.a@test'),
  ('00000000-0000-0000-0000-000000000003', 'groupmgr.a@test'),
  ('00000000-0000-0000-0000-000000000004', 'brandmgr.burgers@test'),
  ('00000000-0000-0000-0000-000000000005', 'branchmgr.a1@test'),
  ('00000000-0000-0000-0000-000000000006', 'cashier.a1@test'),
  ('00000000-0000-0000-0000-000000000007', 'owner.b@test'),
  ('00000000-0000-0000-0000-000000000008', 'super@hello-zen'),
  ('00000000-0000-0000-0000-000000000009', 'support@hello-zen'),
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
  ('00000000-0000-0000-0000-000000000006', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000012', 'cashier',                'branch',   'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000003', now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000008', 'platform_super_admin',   'platform', null, null, null, now() - interval '1 day'),
  ('00000000-0000-0000-0000-000000000009', 'platform_support_admin', 'platform', null, null, null, now() - interval '1 day');

-- Customer B's catalogue (made by the database owner).
insert into menu_categories (id, customer_id, brand_id, name_en) values
  ('b4000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'B Mains');
insert into products (id, customer_id, brand_id, category_id, name_en, price) values
  ('b5000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001',
   'b4000000-0000-0000-0000-000000000001', 'B Steak', 12.500);
insert into option_groups (id, customer_id, brand_id, name_en) values
  ('b6000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001', 'B Sauce');
-- Short names for the photo folders used below.
create function public.t_a(file text) returns text language sql immutable as
  $$ select 'a0000000-0000-0000-0000-000000000000/a2000000-0000-0000-0000-000000000001/' || file $$;
create function public.t_b(file text) returns text language sql immutable as
  $$ select 'b0000000-0000-0000-0000-000000000000/b2000000-0000-0000-0000-000000000001/' || file $$;
grant execute on function public.t_a(text), public.t_b(text) to authenticated, anon;

-- One photo already in Customer B's folder (put there by the database owner).
insert into storage.objects (bucket_id, name) values ('product-photos', t_b('steak.jpg'));
-- A file in some other bucket that these rules must not open up.
insert into storage.buckets (id, name) values ('other', 'other');
insert into storage.objects (bucket_id, name) values ('other', t_a('x.jpg'));

set client_min_messages = notice;

-- ---------------------------------------------------------------------------
-- The bucket
-- ---------------------------------------------------------------------------
select t_eq((select count(*) from storage.buckets
             where id = 'product-photos' and public = false and file_size_limit = 5242880
               and allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']),
  1, 'product-photos bucket is private, 5 MB, pictures only');

-- ---------------------------------------------------------------------------
-- Brand Manager of A Burgers
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq(t_rows(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_a('burger.jpg'))), 1,
  'Brand Manager uploads a photo to their brand folder');
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$,
  'a0000000-0000-0000-0000-000000000000/a2000000-0000-0000-0000-000000000002/cake.jpg'),
  '42501', 'Brand Manager cannot upload to another brand (A Cafe)');
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_b('mine.jpg')),
  '42501', 'Brand Manager cannot upload to another customer');
select t_fails($$insert into storage.objects (bucket_id, name) values ('product-photos', 'burger.jpg')$$,
  '42501', 'a photo outside any brand folder is refused');
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_a('deep/burger.jpg')),
  '42501', 'a photo in a sub-folder is refused');
select t_fails($$insert into storage.objects (bucket_id, name) values ('product-photos', 'not-an-id/also-not/x.jpg')$$,
  '42501', 'a folder name that is not an id is refused (no crash)');
select t_eq((select count(*) from storage.objects where bucket_id = 'product-photos'), 1,
  'Brand Manager sees only their brand''s photo');
select t_eq((select count(*) from storage.objects where bucket_id = 'other'), 0,
  'these rules do not open other buckets');
select t_eq(t_rows(format($$update storage.objects set metadata = '{"v":2}' where name = %L$$, t_a('burger.jpg'))), 1,
  'Brand Manager can replace their photo');
reset role;

-- ---------------------------------------------------------------------------
-- Branch staff and others
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000006');
set role authenticated;
select t_eq((select count(*) from storage.objects where name = t_a('burger.jpg')), 1,
  'a cashier of A Burgers can see the brand''s photos');
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_a('c.jpg')),
  '42501', 'a cashier cannot upload photos');
select t_eq(t_rows(format($$delete from storage.objects where name = %L$$, t_a('burger.jpg'))), 0,
  'a cashier cannot delete photos');
reset role;

select t_login('00000000-0000-0000-0000-000000000012');
set role authenticated;
select t_eq((select count(*) from storage.objects where bucket_id = 'product-photos'), 0,
  'a cashier of A Cafe cannot see A Burgers photos');
reset role;

select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_a('m.jpg')),
  '42501', 'a Branch Manager cannot upload photos (catalogue is brand-level)');
reset role;

select t_login('00000000-0000-0000-0000-000000000007');
set role authenticated;
select t_eq((select count(*) from storage.objects where bucket_id = 'product-photos'), 1,
  'Owner B sees only Customer B''s photo');
select t_eq(t_rows(format($$delete from storage.objects where name = %L$$, t_a('burger.jpg'))), 0,
  'Owner B cannot delete Customer A''s photo');
reset role;

set role anon;
select t_eq((select count(*) from storage.objects where bucket_id = 'product-photos'), 0,
  'a logged-out visitor sees no photos');
reset role;

-- ---------------------------------------------------------------------------
-- Product photo path must be in the product's own brand folder
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
insert into menu_categories (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Burgers');
select t_eq(t_rows(format($$insert into products (customer_id, brand_id, category_id, name_en, price, photo_path)
  select customer_id, brand_id, id, 'Burger', 5, %L from menu_categories where name_en = 'Burgers'$$, t_a('burger.jpg'))), 1,
  'a product can use a photo from its own brand folder');
select t_fails(format($$update products set photo_path = %L where name_en = 'Burger'$$, t_b('steak.jpg')),
  '23514', 'a product cannot point at another customer''s photo');
reset role;

-- ---------------------------------------------------------------------------
-- Suspended customer is read-only
-- ---------------------------------------------------------------------------
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq((select count(*) from storage.objects where name = t_a('burger.jpg')), 1,
  'a suspended Owner can still see photos');
select t_fails(format($$insert into storage.objects (bucket_id, name) values ('product-photos', %L)$$, t_a('new.jpg')),
  '42501', 'a suspended Owner cannot upload photos');
select t_eq(t_rows(format($$delete from storage.objects where name = %L$$, t_a('burger.jpg'))), 0,
  'a suspended Owner cannot delete photos');
reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq(t_rows(format($$delete from storage.objects where name = %L$$, t_a('burger.jpg'))), 1,
  'the Owner (active again) can delete a photo');
reset role;

\o
select 'product_photos_test: all checks passed' as result;
