-- Tests for migration 20261221210000_menus_and_publishing.sql
-- Checks menus, publishing, frozen versions and which version each branch
-- shows (docs/phase-2/menus-and-prices-spec.md section 4).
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
  ('00000000-0000-0000-0000-000000000007', 'customer_owner',         'customer', 'b0000000-0000-0000-0000-000000000000', null, null, now() - interval '1 day');

-- Burgers catalogue: two active burgers, one archived, a Size choice.
insert into menu_categories (id, customer_id, brand_id, name_en, sort_order) values
  ('a4000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Burgers', 1),
  ('a4000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'Hot drinks', 1);
insert into products (id, customer_id, brand_id, category_id, name_en, name_ar, price, sort_order) values
  ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Classic Burger', 'برغر كلاسيك', 4.750, 1),
  ('a5000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Cheese Burger', null, 5.250, 2),
  ('a5000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a4000000-0000-0000-0000-000000000001', 'Old Burger', null, 3.000, 3),
  ('a5000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'a4000000-0000-0000-0000-000000000002', 'Latte', null, 2.250, 1);
update products set archived_at = now() where id = 'a5000000-0000-0000-0000-000000000003';
insert into option_groups (id, customer_id, brand_id, name_en, min_choices, max_choices) values
  ('a6000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Size', 1, 1);
insert into options (id, customer_id, brand_id, option_group_id, name_en, price, is_default, sort_order) values
  ('a8000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 'Regular', 0, true, 1),
  ('a8000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001', 'Large', 1.500, false, 2);
insert into product_option_groups (customer_id, brand_id, product_id, option_group_id) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 'a6000000-0000-0000-0000-000000000001');

-- Test-only shortcut: let the test choose row ids so later checks can name
-- rows. The real app never sets ids (the migration does not grant this).
grant insert (id) on menus, menu_items to authenticated;

set client_min_messages = notice;

-- ---------------------------------------------------------------------------
-- Decision Q2: one currency per brand
-- ---------------------------------------------------------------------------
select t_fails($$insert into branches (brand_id, customer_id, name_en, currency)
  values ('a2000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000', 'A Dubai', 'AED')$$,
  '23514', 'a brand''s branches cannot use two currencies');
select t_fails($$update branches set currency = 'USD' where id = 'a3000000-0000-0000-0000-000000000002'$$,
  '23514', 'a branch cannot switch to a different currency from its brand''s other branches');

-- ---------------------------------------------------------------------------
-- Brand Manager builds the "All day" menu
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000004');
set role authenticated;
select t_eq(t_rows($$insert into menus (id, customer_id, brand_id, name_en, name_ar)
  values ('a9000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'All day', 'طوال اليوم')$$), 1, 'Brand Manager creates a menu');
select t_eq(t_rows($$insert into menu_items (customer_id, brand_id, menu_id, product_id, sort_order) values
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a9000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000002', 1),
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a9000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', 2),
  ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'a9000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000003', 3)$$),
  3, 'Brand Manager puts three burgers on it (one is archived)');
select t_eq(t_rows($$insert into menus (id, customer_id, brand_id, name_en, active_days, starts_at, ends_at)
  values ('a9000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000000',
          'a2000000-0000-0000-0000-000000000001', 'Breakfast', '{5,6}', '07:00', '11:30')$$),
  1, 'Brand Manager creates a Friday-Saturday breakfast menu');

-- Menu rules
select t_fails($$insert into menus (customer_id, brand_id, name_en, active_days)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Bad days', '{0}')$$,
  '23514', 'menu days must be 1 (Monday) to 7 (Sunday)');
select t_fails($$insert into menus (customer_id, brand_id, name_en, starts_at)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'Half hours', '07:00')$$,
  '23514', 'a menu needs both a start and an end time, or neither');
select t_fails($$insert into menu_items (customer_id, brand_id, menu_id, product_id)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a9000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000004')$$,
  '23503', 'a Cafe product cannot go on a Burgers menu');
select t_fails($$insert into menu_items (customer_id, brand_id, menu_id, product_id)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001',
          'a9000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001')$$,
  '23505', 'a product is on a menu only once');
select t_fails($$insert into menus (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000002', 'Cafe menu')$$,
  '42501', 'Brand Manager cannot create a menu for another brand');

-- Publishing checks before the first publish
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000002')$$,
  '23514', 'an empty menu cannot be published');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001', '{a3000000-0000-0000-0000-000000000003}')$$,
  '22023', 'only branches of this brand can be left out');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000099')$$,
  'P0002', 'publishing an unknown menu says not found');

-- First publish, leaving A2 out
select t_eq((select count(*) from (select publish_menu('a9000000-0000-0000-0000-000000000001',
  '{a3000000-0000-0000-0000-000000000002}', 'Opening menu')) x), 1, 'Brand Manager publishes, leaving A2 out');
select t_eq((select count(*) from menu_versions), 1, 'one version exists');
select t_eq((select version_no from menu_versions), 1, 'it is version 1');
select t_eq((select product_count from menu_versions), 2, 'the archived burger is left out of the version');
select t_text((select currency from menu_versions), 'JOD', 'the version records the brand''s currency');
select t_eq((select count(*) from branch_menus), 1, 'only one branch got the menu');
select t_eq((select count(*) from branch_menus where branch_id = 'a3000000-0000-0000-0000-000000000001'), 1,
  'A1 shows the menu');
select t_eq((select count(*) from branch_menus where branch_id = 'a3000000-0000-0000-0000-000000000002'), 0,
  'A2, left out, shows nothing yet');
select t_text((select content #>> '{sections,0,items,0,name_en}' from menu_versions), 'Cheese Burger',
  'products are in the menu''s own order');
select t_text((select content #>> '{sections,0,items,1,price}' from menu_versions), '4.750',
  'the frozen price is exactly 4.750');
select t_text((select content #>> '{sections,0,items,1,name_ar}' from menu_versions), 'برغر كلاسيك',
  'Arabic names are frozen too');
select t_eq((select jsonb_array_length(content #> '{sections,0,items,1,option_groups,0,options}') from menu_versions), 2,
  'the burger''s Size choice is frozen with both options');
select t_text((select content #>> '{menu,name_ar}' from menu_versions), 'طوال اليوم', 'the menu name is frozen');

-- Editing the catalogue does not change what branches show
select t_eq(t_rows($$update products set price = 5.000 where id = 'a5000000-0000-0000-0000-000000000001'$$), 1,
  'Brand Manager raises the Classic Burger price');
select t_text((select v.content #>> '{sections,0,items,1,price}'
               from branch_menus bm join menu_versions v on v.id = bm.menu_version_id
               where bm.branch_id = 'a3000000-0000-0000-0000-000000000001'), '4.750',
  'A1 still shows the old price until the next publish');

-- Second publish, all branches
select t_eq((select count(*) from (select publish_menu('a9000000-0000-0000-0000-000000000001')) x), 1,
  'Brand Manager publishes again to every branch');
select t_eq((select count(*) from branch_menus bm join menu_versions v on v.id = bm.menu_version_id
             where v.version_no = 2), 2, 'A1 and A2 both show version 2');
select t_text((select content #>> '{sections,0,items,1,price}' from menu_versions where version_no = 2), '5.000',
  'version 2 has the new price');
select t_text((select content #>> '{sections,0,items,1,price}' from menu_versions where version_no = 1), '4.750',
  'version 1 still has the old price');

-- Third publish leaving A2 out: A2 keeps version 2 (decision Q3)
select t_eq(t_rows($$update products set price = 5.500 where id = 'a5000000-0000-0000-0000-000000000002'$$), 1,
  'Brand Manager changes the Cheese Burger price');
select t_eq((select count(*) from (select publish_menu('a9000000-0000-0000-0000-000000000001',
  '{a3000000-0000-0000-0000-000000000002}')) x), 1, 'Brand Manager publishes version 3 without A2');
select t_eq((select v.version_no from branch_menus bm join menu_versions v on v.id = bm.menu_version_id
             where bm.branch_id = 'a3000000-0000-0000-0000-000000000001'), 3, 'A1 shows version 3');
select t_eq((select v.version_no from branch_menus bm join menu_versions v on v.id = bm.menu_version_id
             where bm.branch_id = 'a3000000-0000-0000-0000-000000000002'), 2, 'A2, left out, keeps version 2');

-- Versions and branch_menus are read-only for the app
select t_fails($$update menu_versions set note = 'changed'$$, '42501', 'the app cannot change a version');
select t_fails($$delete from menu_versions$$, '42501', 'the app cannot delete a version');
select t_fails($$insert into branch_menus (customer_id, brand_id, branch_id, menu_id, menu_version_id)
  select customer_id, brand_id, 'a3000000-0000-0000-0000-000000000002', menu_id, id from menu_versions where version_no = 3$$,
  '42501', 'the app cannot point a branch at a version directly');

-- Option groups must be possible to fill
reset role;
update option_groups set min_choices = 2, max_choices = 2 where id = 'a6000000-0000-0000-0000-000000000001';
update options set archived_at = now() where id = 'a8000000-0000-0000-0000-000000000002';
set role authenticated;
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$,
  '23514', 'a menu cannot be published when a required choice has too few options');
reset role;
update options set archived_at = null where id = 'a8000000-0000-0000-0000-000000000002';
update option_groups set min_choices = 1, max_choices = 1 where id = 'a6000000-0000-0000-0000-000000000001';

-- Even the database owner cannot rewrite history
select t_fails($$update menu_versions set note = 'rewritten'$$, '42501', 'nobody can change a published version');
select t_fails($$delete from menu_versions$$, '42501', 'nobody can delete a published version');

-- Audit log
select t_eq((select count(*) from audit_log where action = 'menu.published'), 3, 'each publish is in the audit log');
select t_eq((select count(*) from audit_log where action = 'menu.published'
             and actor_user_id = '00000000-0000-0000-0000-000000000004'
             and new_values ->> 'version_no' = '1'
             and new_values -> 'branches_excluded' ? 'a3000000-0000-0000-0000-000000000002'
             and new_values -> 'branches_updated' ? 'a3000000-0000-0000-0000-000000000001'
             and new_values ->> 'note' = 'Opening menu'), 1,
  'the audit entry says who published, which branches got it and which were left out');
select t_eq((select count(*) from audit_log where action = 'menu.created'), 2, 'new menus are in the audit log');
select t_eq((select count(*) from audit_log where action = 'menu_item.created'), 3, 'products put on menus are in the audit log');

-- ---------------------------------------------------------------------------
-- Who else may publish or see
-- ---------------------------------------------------------------------------
select t_login('00000000-0000-0000-0000-000000000005');
set role authenticated;
select t_eq((select count(*) from menu_versions), 3, 'Branch Manager A1 sees the Burgers versions');
select t_eq((select count(*) from branch_menus), 2, 'Branch Manager A1 sees what Burgers branches show');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$,
  '42501', 'Branch Manager cannot publish');
select t_fails($$insert into menus (customer_id, brand_id, name_en)
  values ('a0000000-0000-0000-0000-000000000000', 'a2000000-0000-0000-0000-000000000001', 'My menu')$$,
  '42501', 'Branch Manager cannot create menus');
select t_eq(t_rows($$delete from menu_items$$), 0, 'Branch Manager cannot take products off menus');

select t_login('00000000-0000-0000-0000-000000000003');
select t_eq((select count(*) from menus), 2, 'Group Manager sees the menus');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$,
  '42501', 'Group Manager cannot publish (decision Q5)');

select t_login('00000000-0000-0000-0000-000000000012');
select t_eq((select count(*) from menus), 0, 'Cashier at the Cafe sees no Burgers menus');
select t_eq((select count(*) from menu_versions), 0, 'Cashier at the Cafe sees no Burgers versions');

select t_login('00000000-0000-0000-0000-000000000007');
select t_eq((select count(*) from menus) + (select count(*) from menu_items) + (select count(*) from menu_versions)
            + (select count(*) from branch_menus), 0, 'Owner B sees nothing of Customer A''s menus');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$,
  '42501', 'Owner B cannot publish Customer A''s menu');

-- Owner A can publish too
select t_login('00000000-0000-0000-0000-000000000001');
select t_eq((select count(*) from (select publish_menu('a9000000-0000-0000-0000-000000000001')) x), 1,
  'Owner A can publish');

-- Removing a product from a menu is audited
select t_eq(t_rows($$delete from menu_items where product_id = 'a5000000-0000-0000-0000-000000000003'$$), 1,
  'Owner A takes the archived burger off the menu');
reset role;
select t_eq((select count(*) from audit_log where action = 'menu_item.removed'
             and old_values ->> 'product_id' = 'a5000000-0000-0000-0000-000000000003'), 1,
  'taking a product off a menu is in the audit log');

-- Suspended customer: read-only
update customers set status = 'suspended' where id = 'a0000000-0000-0000-0000-000000000000';
set role authenticated;
select t_eq((select count(*) from menu_versions), 4, 'a suspended Owner still sees the versions');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$,
  '42501', 'a suspended Owner cannot publish');
reset role;
update customers set status = 'active' where id = 'a0000000-0000-0000-0000-000000000000';

-- Archived menu
set role authenticated;
select t_eq(t_rows($$update menus set archived_at = now() where id = 'a9000000-0000-0000-0000-000000000002'$$), 1,
  'Owner A archives the breakfast menu');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000002')$$,
  '22023', 'an archived menu cannot be published');
reset role;

-- Logged-out visitors
set role anon;
select t_fails($$select count(*) from menus$$, '42501', 'a logged-out visitor cannot read menus');
select t_fails($$select publish_menu('a9000000-0000-0000-0000-000000000001')$$, '42501',
  'a logged-out visitor cannot publish');
reset role;

\o
select 'menus_and_publishing_test: all checks passed' as result;
