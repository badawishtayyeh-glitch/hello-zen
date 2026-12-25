-- Tests for migration 20261221200000_menu_catalogue.sql
-- Logs in as made-up people and checks the catalogue rules from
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

-- Test-only shortcut: let the test choose row ids so later checks can name
-- rows. The real app never sets ids (the migration does not grant this).
grant insert (id) on menu_categories, products, option_groups, product_option_groups to authenticated;

set client_min_messages = notice;

-- ---------------------------------------------------------------------------
-- Setup checks
-- ---------------------------------------------------------------------------
select t_eq((select count(*) from permissions where id in
  ('menu.view', 'catalogue.manage', 'menu.publish', 'price.request', 'price.approve', 'branch_menu.manage')),
  6, 'the six Phase 2 permissions exist');
select t_eq((select count(*) from role_permissions
             where role_id = 'customer_group_manager' and permission_id <> 'menu.view'
               and permission_id in ('catalogue.manage', 'menu.publish', 'price.request', 'price.approve', 'branch_menu.manage')),
  0, 'Group Manager gets no Phase 2 power beyond viewing (decision Q5)');
select t_eq((select count(*) from role_permissions
             where role_id in ('waiter', 'kitchen_staff', 'cashier') and permission_id = 'branch_menu.manage'),
  0, 'staff below Branch Manager cannot mark sold out yet (decision Q7)');
select t_eq((select count(*) from permissions p
             where not exists (select 1 from role_permissions rp
                               where rp.role_id = 'platform_super_admin' and rp.permission_id = p.id)
               and p.id not in ('review_cases.manage', 'review_settings.manage', 'reviews.hand_over')),
  0, 'Platform Super Admin holds every permission, except the review work (Phase 6 plan: they only see reviews)');

-- ---------------------------------------------------------------------------
-- Customer A Owner builds the Burgers catalogue
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq(t_rows($$insert into menu_categories (id, customer_id, brand_id, name_en, name_ar)
  values ('a4000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'Burgers', 'برغر')$$), 1, 'Owner A creates a category');
select t_eq(t_rows($$insert into products (id, customer_id, brand_id, category_id, name_en, name_ar, price, dietary_tags, sku)
  values ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001',
          'Classic Burger', 'برغر كلاسيك', 4.750, '{spicy}', 'BRG-001')$$), 1, 'Owner A creates a product');
select t_text((select price::text from products where id = 'a5000000-0000-0000-0000-000000000001'),
  '4.750', 'a 3-decimal price (4.750 JOD) is stored exactly');
select t_eq(t_rows($$insert into option_groups (id, customer_id, brand_id, name_en, min_choices, max_choices)
  values ('a6000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'Size', 1, 1)$$), 1, 'Owner A creates an option group');
select t_eq(t_rows($$insert into options (customer_id, brand_id, option_group_id, name_en, price, is_default)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a6000000-0000-0000-0000-000000000001', 'Regular', 0, true),
         ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a6000000-0000-0000-0000-000000000001', 'Large', 1.500, false)$$), 2, 'Owner A adds two options');
select t_eq(t_rows($$insert into product_option_groups (id, customer_id, brand_id, product_id, option_group_id)
  values ('a7000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001',
          'a6000000-0000-0000-0000-000000000001')$$), 1, 'Owner A attaches Size to the burger');
select t_eq(t_rows($$insert into menu_categories (id, customer_id, brand_id, name_en)
  values ('a4000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000002', 'Hot drinks')$$), 1, 'Owner A creates a category in A Cafe');
select t_eq(t_rows($$insert into products (id, customer_id, brand_id, category_id, name_en, price)
  values ('a5000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000002', 'a4000000-0000-0000-0000-000000000002', 'Latte', 2.250)$$),
  1, 'Owner A creates a product in A Cafe');
select t_eq((select count(*) from products), 2, 'Owner A sees both A products and not B''s');

-- Data rules
select t_fails($$insert into products (customer_id, brand_id, category_id, name_en, price)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a4000000-0000-0000-0000-000000000002', 'Wrong', 1)$$,
  '23503', 'a product cannot use a category of another brand');
select t_fails($$insert into product_option_groups (customer_id, brand_id, product_id, option_group_id)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002',
          'a5000000-0000-0000-0000-000000000002', 'a6000000-0000-0000-0000-000000000001')$$,
  '23503', 'a product cannot offer an option group of another brand');
select t_fails($$insert into products (customer_id, brand_id, category_id, name_en, price)
  values ('b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001',
          'b4000000-0000-0000-0000-000000000001', 'Sneaky', 1)$$,
  '42501', 'Owner A cannot add a product to Customer B''s brand');
select t_fails($$update products set price = -1 where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '23514', 'a price cannot be negative');
select t_fails($$update products set price = 4.7505 where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '23514', 'a price with 4 decimals is refused, not rounded');
select t_fails($$update options set price = 0.0001 where name_en = 'Large'$$,
  '23514', 'an option price with 4 decimals is refused');
select t_fails($$update products set name_en = ' ', name_ar = null where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '23514', 'a product needs a name in at least one language');
select t_fails($$update products set dietary_tags = '{halal-ish}' where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '23514', 'dietary tags come from the fixed list');
select t_fails($$update option_groups set min_choices = 2, max_choices = 1 where id = 'a6000000-0000-0000-0000-000000000001'$$,
  '23514', 'an option group cannot require more picks than it allows');
select t_fails($$update option_groups set max_choices = 0 where id = 'a6000000-0000-0000-0000-000000000001'$$,
  '23514', 'an option group must allow at least one pick');
select t_fails($$insert into products (customer_id, brand_id, category_id, name_en, price, sku)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a4000000-0000-0000-0000-000000000001', 'Copy', 1, 'BRG-001')$$,
  '23505', 'a SKU is unique within its brand');
select t_fails($$update menu_categories set archived_at = now() where id = 'a4000000-0000-0000-0000-000000000001'$$,
  '23514', 'a category with active products cannot be archived');
select t_fails($$update products set brand_id = 'a2000000-0000-0000-0000-000000000002' where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '42501', 'a product cannot be moved to another brand from the app');
select t_fails($$delete from products where id = 'a5000000-0000-0000-0000-000000000001'$$,
  '42501', 'products are archived, never deleted');

-- Archive the Cafe category properly: product first, then category.
select t_eq(t_rows($$update products set archived_at = now() where id = 'a5000000-0000-0000-0000-000000000002'$$),
  1, 'Owner A archives the Latte');
select t_eq(t_rows($$update menu_categories set archived_at = now() where id = 'a4000000-0000-0000-0000-000000000002'$$),
  1, 'then the empty category can be archived');
select t_fails($$update products set archived_at = null where id = 'a5000000-0000-0000-0000-000000000002'$$,
  '23514', 'a product cannot come back into an archived category');

-- Price change is audited with the old and new price.
select t_eq(t_rows($$update products set price = 5.000 where id = 'a5000000-0000-0000-0000-000000000001'$$),
  1, 'Owner A changes the brand price');
reset role;
select t_eq((select count(*) from audit_log
             where action = 'product.price_changed'
               and row_id = 'a5000000-0000-0000-0000-000000000001'
               and actor_user_id = '00000000-0000-0000-0000-000000000001'
               and brand_id = 'a2000000-0000-0000-0000-000000000001'
               and (old_values ->> 'price')::numeric = 4.750
               and (new_values ->> 'price')::numeric = 5.000), 1, 'the price change is in the audit log with old and new price');
select t_eq((select count(*) from audit_log where action in
  ('menu_category.created', 'product.created', 'option_group.created', 'option.created', 'product_option_group.created')
  and customer_id = 'a0000000-0000-0000-0000-000000000000'), 8, 'every new catalogue row is in the audit log');
select t_eq((select count(*) from audit_log where action in ('product.archived', 'menu_category.archived')), 2,
  'archiving is in the audit log');

-- ---------------------------------------------------------------------------
-- Brand Manager of A Burgers
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq((select count(*) from products), 1, 'Brand Manager sees only the Burgers catalogue');
select t_eq(t_rows($$insert into products (customer_id, brand_id, category_id, name_en, price)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a4000000-0000-0000-0000-000000000001', 'Cheese Burger', 5.250)$$), 1, 'Brand Manager adds a Burgers product');
select t_eq(t_rows($$update options set price = 1.750 where name_en = 'Large'$$), 1, 'Brand Manager changes an option price');
select t_fails($$insert into menu_categories (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'Cold drinks')$$,
  '42501', 'Brand Manager cannot add to another brand''s catalogue');

-- ---------------------------------------------------------------------------
-- Branch Manager of A1 and Cashier of A1: view only
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq((select count(*) from products), 2, 'Branch Manager A1 sees the Burgers catalogue');
select t_eq((select count(*) from options), 2, 'Branch Manager A1 sees the Burgers options');
select t_eq((select count(*) from products where brand_id = 'a2000000-0000-0000-0000-000000000002'), 0,
  'Branch Manager A1 does not see the Cafe catalogue');
select t_eq(t_rows($$update products set price = 1 where brand_id = 'a2000000-0000-0000-0000-000000000001'$$), 0,
  'Branch Manager cannot change brand prices');
select t_fails($$insert into menu_categories (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Specials')$$,
  '42501', 'Branch Manager cannot add categories');
select t_eq(t_rows($$delete from product_option_groups$$), 0, 'Branch Manager cannot remove option links');

select t_login('00000000-0000-0000-0000-000000000006');
select t_eq((select count(*) from products), 2, 'Cashier A1 sees the Burgers catalogue');
select t_eq(t_rows($$update products set name_en = 'Hacked' where brand_id = 'a2000000-0000-0000-0000-000000000001'$$), 0,
  'Cashier cannot edit products');

select t_login('00000000-0000-0000-0000-000000000012');
select t_eq((select count(*) from products), 1, 'Cashier A3 sees only the Cafe catalogue (archived Latte included)');
select t_eq((select count(*) from menu_categories where brand_id = 'a2000000-0000-0000-0000-000000000001'), 0,
  'Cashier A3 sees no Burgers categories');

-- ---------------------------------------------------------------------------
-- Group Manager: sees all of A, changes nothing (decision Q5)
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000003');
select t_eq((select count(*) from products), 3, 'Group Manager sees every A product');
select t_eq(t_rows($$update products set price = 9 where customer_id = 'a0000000-0000-0000-0000-000000000000'$$), 0,
  'Group Manager cannot change prices');
select t_fails($$insert into option_groups (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Extras')$$,
  '42501', 'Group Manager cannot add option groups');

-- ---------------------------------------------------------------------------
-- Customer B Owner: nothing of Customer A
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000007');
select t_eq((select count(*) from products), 1, 'Owner B sees only B''s product');
select t_eq((select count(*) from menu_categories where customer_id = 'a0000000-0000-0000-0000-000000000000'), 0,
  'Owner B sees no Customer A categories');
select t_eq((select count(*) from options where customer_id = 'a0000000-0000-0000-0000-000000000000'), 0,
  'Owner B sees no Customer A options');
select t_eq((select count(*) from product_option_groups where customer_id = 'a0000000-0000-0000-0000-000000000000'), 0,
  'Owner B sees no Customer A option links');
select t_eq(t_rows($$update products set price = 0 where customer_id = 'a0000000-0000-0000-0000-000000000000'$$), 0,
  'Owner B cannot change Customer A prices');
select t_fails($$insert into product_option_groups (customer_id, brand_id, product_id, option_group_id)
  values ('b0000000-0000-0000-0000-000000000000', 'b2000000-0000-0000-0000-000000000001',
          'b5000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001')$$,
  '23503', 'Owner B cannot link Customer A''s option group to a B product');

-- ---------------------------------------------------------------------------
-- Platform staff
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000009', 'aal2');
select t_eq((select count(*) from products), 0, 'Support Admin sees nothing without a support window');
reset role;
update customers set support_access_until = now() + interval '1 hour'
  where id = 'a0000000-0000-0000-0000-000000000000';
set role authenticated;
select t_eq((select count(*) from products), 3, 'Support Admin sees Customer A''s catalogue during its support window');
select t_eq(t_rows($$update products set price = 1 where customer_id = 'a0000000-0000-0000-0000-000000000000'$$), 0,
  'Support Admin cannot change anything');

select t_login('00000000-0000-0000-0000-000000000008', 'aal2');
select t_eq((select count(*) from products), 4, 'Super Admin (with two-step login) sees every catalogue');
select t_login('00000000-0000-0000-0000-000000000008', 'aal1');
select t_eq((select count(*) from products), 0, 'Super Admin without two-step login sees nothing');

-- ---------------------------------------------------------------------------
-- Removing an option link is allowed and audited
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
select t_eq(t_rows($$delete from product_option_groups where id = 'a7000000-0000-0000-0000-000000000001'$$), 1,
  'Brand Manager removes Size from the burger');
reset role;
select t_eq((select count(*) from audit_log
             where action = 'product_option_group.removed'
               and row_id = 'a7000000-0000-0000-0000-000000000001'
               and customer_id = 'a0000000-0000-0000-0000-000000000000'
               and new_values is null and old_values ->> 'option_group_id' = 'a6000000-0000-0000-0000-000000000001'),
  1, 'the removal is in the audit log with what was removed');

-- ---------------------------------------------------------------------------
-- Suspended customer is read-only
-- ---------------------------------------------------------------------------
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';
select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_eq((select count(*) from products), 3, 'a suspended Owner can still see the catalogue');
select t_eq(t_rows($$update products set price = 6 where customer_id = 'a0000000-0000-0000-0000-000000000000'$$), 0,
  'a suspended Owner cannot change prices');
select t_fails($$insert into menu_categories (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Desserts')$$,
  '42501', 'a suspended Owner cannot add categories');
reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

-- ---------------------------------------------------------------------------
-- Logged-out visitors and the audit log itself
-- ---------------------------------------------------------------------------
set role anon;
select t_fails($$select count(*) from products$$, '42501', 'a logged-out visitor cannot read products');
select t_fails($$select count(*) from options$$, '42501', 'a logged-out visitor cannot read options');
reset role;

select t_login('00000000-0000-0000-0000-000000000001');
set role authenticated;
select t_fails($$delete from audit_log where action = 'product.price_changed'$$, '42501',
  'nobody can delete the price history');
reset role;

\o
select 'menu_catalogue_test: all checks passed' as result;
