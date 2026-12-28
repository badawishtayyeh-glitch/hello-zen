-- =============================================================================
-- Sample data for testing Hello-Zen. DEVELOPMENT ONLY, never production.
-- =============================================================================
-- Fills hello-zen-dev with three made-up restaurant groups: people, menus,
-- tables, 5 weeks of orders, bills, payments and reviews, and a restaurant
-- that is busy right now. How to run it, and what is inside: README.md here.
--
-- Safe to run again: it first removes its own three groups (and everything
-- you changed inside them), then builds them fresh. Every other group, and
-- your own login, stay as they are. It is all or nothing: if anything fails,
-- nothing changes.
--
-- How it works: almost everything is done by calling the app's own database
-- functions, signed in as the right sample person, so the numbers follow the
-- same rules as real work. Then the times are moved into the past, and that
-- week is copied (a little different each time) to make the 4 weeks before.
-- =============================================================================
begin;
set local statement_timeout = '10min';
set local jit = off;
set local search_path = public, extensions;
set local client_min_messages = warning;

-- -----------------------------------------------------------------------------
-- 1. Stop if this is the wrong place
-- -----------------------------------------------------------------------------
do $$
begin
  if to_regclass('public.review_cases') is null or to_regprocedure('public.timer_status()') is null then
    raise exception 'STOPPED, nothing was changed: this database does not have all Hello-Zen tables yet. Run "npx supabase db push --remote" first, and check that you are in hello-zen-dev';
  end if;
  if exists (select 1 from public.tax_settings where mode = 'live')
     or exists (select 1 from public.online_payment_settings where mode = 'live') then
    raise exception 'STOPPED, nothing was changed: a company here uses live tax invoices or live payments, so this is not a test database';
  end if;
end $$;

-- Every sample row that needs a fixed id gets it from its name.
create or replace function pg_temp.sid(p_name text) returns uuid language sql immutable as $$
  select md5('hello-zen-sample:' || p_name)::uuid;
$$;
-- From here on, act as this sample person (null = a guest without a login).
create or replace function pg_temp.act_as(p_person text) returns void language sql as $$
  select set_config('request.jwt.claims', case when p_person is null then ''
    else json_build_object('sub', pg_temp.sid('user:' || p_person), 'role', 'authenticated', 'aal', 'aal1')::text end, true);
$$;

-- -----------------------------------------------------------------------------
-- 2. Remove the sample groups of an earlier run
-- -----------------------------------------------------------------------------
do $$
declare
  v_customers  uuid[] := array[pg_temp.sid('customer:qamar'), pg_temp.sid('customer:sahel'), pg_temp.sid('customer:zaman')];
  v_secrets    uuid[];
  t            text;
begin
  select array_agg(id) into v_secrets from (
    select keys_id as id from public.tax_settings where customer_id = any (v_customers) and keys_id is not null
    union all select test_key_id from public.online_payment_settings where customer_id = any (v_customers) and test_key_id is not null) x;
  -- Sent orders, bills and history may never be deleted. Only here, and only
  -- for the sample groups, those locks are off until this block ends.
  execute 'set local session_replication_role = replica';
  delete from public.bill_counters where branch_id in (select id from public.branches where customer_id = any (v_customers));
  delete from public.order_counters where branch_id in (select id from public.branches where customer_id = any (v_customers));
  for t in select c.table_name from information_schema.columns c join information_schema.tables x using (table_schema, table_name)
           where c.table_schema = 'public' and c.column_name = 'customer_id' and x.table_type = 'BASE TABLE' loop
    execute format('delete from public.%I where customer_id = any ($1)', t) using v_customers;
  end loop;
  delete from public.customers where id = any (v_customers);
  execute 'set local session_replication_role = origin';
  if v_secrets is not null then
    delete from vault.secrets where id = any (v_secrets);
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 3. People. All share one new random password, shown at the end.
-- -----------------------------------------------------------------------------
drop table if exists pg_temp.person, pg_temp.place, pg_temp.dish, pg_temp.visit, pg_temp.words, pg_temp.facts, pg_temp.moment;
create temp table facts as
select 'zen-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10) as password,
       authz.business_date('Asia/Amman', now()) as today, 7 as days, 4 as weeks_before, 0::bigint as setup_audit_id;

create temp table person (key text primary key, name_en text, name_ar text, role_id text, customer text, brand text, branch text, language text, sort serial);
insert into person (key, name_en, name_ar, role_id, customer, brand, branch, language) values
  ('owner',            'Rania Haddad',    'رانيا حداد',     'customer_owner',             'qamar', null, null, 'en'),
  ('admin',            'Yousef Nasser',   'يوسف ناصر',      'customer_admin',             'qamar', null, null, 'en'),
  ('group',            'Dina Khoury',     'دينا خوري',      'customer_group_manager',     'qamar', null, null, 'en'),
  ('reviews',          'Samir Qasem',     'سمير قاسم',      'customer_authorized_person', 'qamar', null, null, 'ar'),
  ('brand.bayt',       'Laila Mansour',   'ليلى منصور',     'brand_manager',              'qamar', 'bayt', null, 'en'),
  ('brand.coffee',     'Omar Saleh',      'عمر صالح',       'brand_manager',              'qamar', 'coffee', null, 'en'),
  ('supervisor',       'Hala Issa',       'هالة عيسى',      'brand_supervisor',           'qamar', 'bayt', null, 'ar'),
  ('manager.abdoun',   'Tariq Awad',      'طارق عوض',       'branch_manager',             'qamar', 'bayt', 'abdoun', 'en'),
  ('manager.irbid',    'Nour Bani',       'نور بني',        'branch_manager',             'qamar', 'bayt', 'irbid', 'ar'),
  ('manager.rainbow',  'Kareem Odeh',     'كريم عودة',      'branch_manager',             'qamar', 'coffee', 'rainbow', 'en'),
  ('manager.khalda',   'Salma Rabie',     'سلمى ربيع',      'branch_manager',             'qamar', 'coffee', 'khalda', 'ar'),
  ('cashier.abdoun',   'Maya Shaheen',    'مايا شاهين',     'cashier',                    'qamar', 'bayt', 'abdoun', 'en'),
  ('cashier.irbid',    'Fadi Zoubi',      'فادي زعبي',      'cashier',                    'qamar', 'bayt', 'irbid', 'ar'),
  ('cashier.rainbow',  'Reem Halabi',     'ريم حلبي',       'cashier',                    'qamar', 'coffee', 'rainbow', 'en'),
  ('cashier.khalda',   'Ziad Amer',       'زياد عامر',      'cashier',                    'qamar', 'coffee', 'khalda', 'ar'),
  ('waiter.abdoun',    'Ahmad Khalil',    'أحمد خليل',      'waiter',                     'qamar', 'bayt', 'abdoun', 'ar'),
  ('waiter.irbid',     'Lina Darwish',    'لينا درويش',     'waiter',                     'qamar', 'bayt', 'irbid', 'ar'),
  ('kitchen.abdoun',   'Hassan Najjar',   'حسن نجار',       'kitchen_staff',              'qamar', 'bayt', 'abdoun', 'ar'),
  ('kitchen.irbid',    'Mona Tal',        'منى تل',         'kitchen_staff',              'qamar', 'bayt', 'irbid', 'ar'),
  ('kitchen.rainbow',  'Jad Sami',        'جاد سامي',       'kitchen_staff',              'qamar', 'coffee', 'rainbow', 'ar'),
  ('owner.sahel',      'Bilal Sahli',     'بلال سهلي',      'customer_owner',             'sahel', null, null, 'en'),
  ('cashier.sahel',    'Huda Farah',      'هدى فرح',        'cashier',                    'sahel', 'sahel', 'aqaba', 'ar'),
  ('owner.zaman',      'George Azar',     'جورج عازار',     'customer_owner',             'zaman', null, null, 'en');

do $$
declare
  v_hash  text := extensions.crypt((select password from facts), extensions.gen_salt('bf'));
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
                          created_at, updated_at, confirmation_token, recovery_token, email_change, email_change_token_new)
  select '00000000-0000-0000-0000-000000000000', pg_temp.sid('user:' || key), 'authenticated', 'authenticated', key || '@zen.test', v_hash, now(),
         '{"provider": "email", "providers": ["email"]}', '{}', now(), now(), '', '', '', ''
  from person
  on conflict (id) do update set email = excluded.email, encrypted_password = excluded.encrypted_password, updated_at = now();
  insert into auth.identities (provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  select u.id::text, u.id, jsonb_build_object('sub', u.id, 'email', u.email, 'email_verified', true), 'email', now(), now(), now()
  from auth.users u join person p on u.id = pg_temp.sid('user:' || p.key)
  where not exists (select 1 from auth.identities i where i.user_id = u.id);
  update public.user_profiles u
  set name_en = p.name_en, name_ar = p.name_ar, preferred_language = p.language, is_blocked = false, blocked_at = null,
      phone = '+96279000' || lpad(p.sort::text, 4, '0')
  from person p where u.id = pg_temp.sid('user:' || p.key);
end $$;

-- -----------------------------------------------------------------------------
-- 4. Groups, companies, brands, branches and roles
-- -----------------------------------------------------------------------------
insert into customers (id, name_en, name_ar, status) values
  (pg_temp.sid('customer:qamar'), 'Qamar Restaurants (sample)', 'مطاعم قمر (تجريبي)', 'active'),
  (pg_temp.sid('customer:sahel'), 'Sahel Grill (sample)', 'مشاوي ساحل (تجريبي)', 'trial'),
  (pg_temp.sid('customer:zaman'), 'Zaman Kitchen (sample, suspended)', 'مطبخ زمان (تجريبي، موقوف)', 'active');
insert into legal_entities (id, customer_id, name_en, name_ar, registration_number, tax_number) values
  (pg_temp.sid('company:bayt'),   pg_temp.sid('customer:qamar'), 'Qamar Restaurants Co. (sample)', 'شركة قمر للمطاعم (تجريبي)', '000001', '11111111'),
  (pg_temp.sid('company:coffee'), pg_temp.sid('customer:qamar'), 'Qamar Coffee Co. (sample)', 'شركة قمر للقهوة (تجريبي)', '000002', '22222222');
insert into brands (id, customer_id, legal_entity_id, name_en, name_ar) values
  (pg_temp.sid('brand:bayt'),   pg_temp.sid('customer:qamar'), pg_temp.sid('company:bayt'),   'Bayt Qamar', 'بيت قمر'),
  (pg_temp.sid('brand:coffee'), pg_temp.sid('customer:qamar'), pg_temp.sid('company:coffee'), 'Qamar Coffee', 'قهوة قمر'),
  (pg_temp.sid('brand:sahel'),  pg_temp.sid('customer:sahel'), null, 'Sahel Grill', 'مشاوي ساحل'),
  (pg_temp.sid('brand:zaman'),  pg_temp.sid('customer:zaman'), null, 'Zaman Kitchen', 'مطبخ زمان');
insert into branches (id, brand_id, customer_id, name_en, name_ar, address_en, address_ar, city, phone)
select pg_temp.sid('branch:' || b.key), pg_temp.sid('brand:' || b.brand), pg_temp.sid('customer:' || b.customer), b.en, b.ar, b.a_en, b.a_ar, b.city, b.phone
from (values
  ('abdoun',  'bayt',   'qamar', 'Abdoun', 'عبدون', 'Sample Street 1, Abdoun', 'شارع تجريبي 1، عبدون', 'Amman', '+96265000001'),
  ('irbid',   'bayt',   'qamar', 'Irbid', 'إربد', 'Sample Street 2, Irbid', 'شارع تجريبي 2، إربد', 'Irbid', '+96225000002'),
  ('rainbow', 'coffee', 'qamar', 'Rainbow Street', 'شارع الرينبو', 'Sample Street 3, Jabal Amman', 'شارع تجريبي 3، جبل عمّان', 'Amman', '+96265000003'),
  ('khalda',  'coffee', 'qamar', 'Khalda', 'خلدا', 'Sample Street 4, Khalda', 'شارع تجريبي 4، خلدا', 'Amman', '+96265000004'),
  ('aqaba',   'sahel',  'sahel', 'Aqaba', 'العقبة', 'Sample Street 5, Aqaba', 'شارع تجريبي 5، العقبة', 'Aqaba', '+96235000005'),
  ('madaba',  'zaman',  'zaman', 'Madaba', 'مادبا', 'Sample Street 6, Madaba', 'شارع تجريبي 6، مادبا', 'Madaba', '+96255000006')
) as b (key, brand, customer, en, ar, a_en, a_ar, city, phone);

insert into assignments (id, user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at)
select pg_temp.sid('role:' || p.key), pg_temp.sid('user:' || p.key), p.role_id, r.scope_level, pg_temp.sid('customer:' || p.customer),
       pg_temp.sid('brand:' || p.brand), pg_temp.sid('branch:' || p.branch), now() - interval '40 days'
from person p join roles r on r.id = p.role_id;
-- One waiter who works at two branches with one login.
insert into assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at) values
  (pg_temp.sid('user:waiter.abdoun'), 'waiter', 'branch', pg_temp.sid('customer:qamar'), pg_temp.sid('brand:bayt'), pg_temp.sid('branch:irbid'), now() - interval '40 days');

-- -----------------------------------------------------------------------------
-- 5. Dishes, options and menus
-- -----------------------------------------------------------------------------
insert into menu_categories (id, customer_id, brand_id, name_en, name_ar, sort_order)
select pg_temp.sid('category:' || c.brand || ':' || c.key), b.customer_id, b.id, c.en, c.ar, c.n
from (values
  ('bayt', 'starters', 'Starters', 'المقبلات', 1), ('bayt', 'mains', 'Main dishes', 'الأطباق الرئيسية', 2), ('bayt', 'grill', 'From the grill', 'المشاوي', 3),
  ('bayt', 'breakfast', 'Breakfast', 'الفطور', 4), ('bayt', 'desserts', 'Desserts', 'الحلويات', 5), ('bayt', 'drinks', 'Drinks', 'المشروبات', 6),
  ('coffee', 'coffee', 'Coffee', 'القهوة', 1), ('coffee', 'cold', 'Cold drinks', 'المشروبات الباردة', 2), ('coffee', 'bakery', 'Bakery', 'المخبوزات', 3), ('coffee', 'desserts', 'Desserts', 'الحلويات', 4),
  ('sahel', 'grill', 'Grill', 'المشاوي', 1), ('sahel', 'sides', 'Sides', 'الأطباق الجانبية', 2), ('sahel', 'drinks', 'Drinks', 'المشروبات', 3),
  ('zaman', 'mains', 'Main dishes', 'الأطباق الرئيسية', 1), ('zaman', 'drinks', 'Drinks', 'المشروبات', 2)
) as c (brand, key, en, ar, n) join brands b on b.id = pg_temp.sid('brand:' || c.brand);

-- weight = how often guests order it.
create temp table dish (brand text, category text, key text, name_en text, name_ar text, price numeric, minutes int, calories int, tags text[], weight int,
                        about_en text, about_ar text, sort serial);
insert into dish (brand, category, key, name_en, name_ar, price, minutes, calories, tags, weight, about_en, about_ar) values
  ('bayt', 'starters', 'hummus', 'Hummus', 'حمص', 2.500, 5, 320, '{vegan}', 9, 'Chickpeas, tahini, lemon and olive oil', 'حمص وطحينة وليمون وزيت زيتون'),
  ('bayt', 'starters', 'moutabal', 'Moutabal', 'متبل', 2.750, 5, 260, '{vegetarian}', 5, 'Smoked aubergine with tahini', 'باذنجان مشوي مع الطحينة'),
  ('bayt', 'starters', 'fattoush', 'Fattoush', 'فتوش', 3.000, 7, 210, '{vegan,contains_gluten}', 7, 'Fresh vegetables, sumac and crisp bread', 'خضار طازجة وسماق وخبز محمص'),
  ('bayt', 'starters', 'tabbouleh', 'Tabbouleh', 'تبولة', 3.000, 7, 190, '{vegan,contains_gluten}', 4, 'Parsley, bulgur, tomato and lemon', 'بقدونس وبرغل وبندورة وليمون'),
  ('bayt', 'starters', 'kibbeh', 'Fried kibbeh (4 pieces)', 'كبة مقلية (4 قطع)', 3.500, 10, 480, '{contains_nuts,contains_gluten}', 5, 'Filled with meat and pine nuts', 'محشوة باللحم والصنوبر'),
  ('bayt', 'starters', 'lentil', 'Lentil soup', 'شوربة عدس', 2.250, 6, 230, '{vegan}', 4, 'Served with lemon and toasted bread', 'تقدم مع الليمون والخبز المحمص'),
  ('bayt', 'mains', 'mansaf', 'Mansaf', 'منسف', 9.500, 18, 980, '{contains_dairy,contains_nuts}', 9, 'Lamb in jameed over rice, the dish of Jordan', 'لحم بالجميد على الأرز'),
  ('bayt', 'mains', 'maqluba', 'Chicken maqluba', 'مقلوبة دجاج', 7.250, 16, 820, '{contains_nuts}', 6, 'Rice, chicken, aubergine and cauliflower', 'أرز ودجاج وباذنجان وزهرة'),
  ('bayt', 'mains', 'musakhan', 'Musakhan', 'مسخن', 7.000, 15, 860, '{contains_gluten,contains_nuts}', 5, 'Chicken, onion and sumac on taboon bread', 'دجاج وبصل وسماق على خبز الطابون'),
  ('bayt', 'mains', 'sayadieh', 'Fish sayadieh', 'صيادية سمك', 8.750, 18, 740, '{contains_seafood}', 3, 'Fish over spiced rice with fried onion', 'سمك على أرز متبل مع بصل مقلي'),
  ('bayt', 'mains', 'stuffed', 'Stuffed vine leaves', 'ورق عنب', 5.500, 12, 520, '{vegan}', 3, 'Rice and herbs, cooked in lemon', 'أرز وأعشاب مطبوخة بالليمون'),
  ('bayt', 'grill', 'mixed', 'Mixed grill', 'مشاوي مشكلة', 10.500, 20, 940, '{}', 7, 'Shish tawook, kebab and lamb cubes', 'شيش طاووق وكباب وشقف'),
  ('bayt', 'grill', 'tawook', 'Shish tawook', 'شيش طاووق', 6.750, 16, 610, '{contains_dairy}', 8, 'Chicken in garlic and yoghurt', 'دجاج متبل بالثوم واللبن'),
  ('bayt', 'grill', 'kebab', 'Lamb kebab', 'كباب لحم', 7.500, 16, 700, '{}', 6, 'Minced lamb with parsley and onion', 'لحم مفروم مع بقدونس وبصل'),
  ('bayt', 'grill', 'chops', 'Lamb chops', 'ريش غنم', 12.000, 20, 830, '{}', 3, 'Five chops with grilled vegetables', 'خمس ريش مع خضار مشوية'),
  ('bayt', 'breakfast', 'foul', 'Foul with olive oil', 'فول بزيت الزيتون', 2.750, 6, 340, '{vegan}', 4, 'Slowly cooked beans, lemon and cumin', 'فول مطبوخ ببطء مع ليمون وكمون'),
  ('bayt', 'breakfast', 'shakshuka', 'Shakshuka', 'شكشوكة', 3.500, 9, 410, '{vegetarian,contains_eggs}', 4, 'Eggs in tomato and pepper', 'بيض بالبندورة والفلفل'),
  ('bayt', 'breakfast', 'manakish', 'Manakish with zaatar', 'مناقيش زعتر', 1.750, 7, 380, '{vegan,contains_gluten}', 5, 'Baked when you order', 'تخبز عند الطلب'),
  ('bayt', 'desserts', 'knafeh', 'Knafeh', 'كنافة', 3.250, 8, 560, '{vegetarian,contains_dairy,contains_gluten,contains_nuts}', 7, 'Warm cheese, semolina and syrup', 'جبنة ساخنة وسميد وقطر'),
  ('bayt', 'desserts', 'umm-ali', 'Umm Ali', 'أم علي', 3.000, 8, 490, '{vegetarian,contains_dairy,contains_nuts}', 3, 'Baked pastry, milk and nuts', 'رقائق مخبوزة وحليب ومكسرات'),
  ('bayt', 'drinks', 'lemon-mint', 'Lemon with mint', 'ليمون ونعنع', 2.250, 4, 120, '{vegan}', 10, 'Freshly pressed', 'عصير طازج'),
  ('bayt', 'drinks', 'ayran', 'Ayran', 'عيران', 1.250, 2, 90, '{vegetarian,contains_dairy}', 5, 'Cold salted yoghurt', 'لبن بارد مملح'),
  ('bayt', 'drinks', 'tea', 'Tea with sage', 'شاي بالميرمية', 1.000, 4, 5, '{vegan}', 8, 'A small pot', 'إبريق صغير'),
  ('bayt', 'drinks', 'water', 'Water', 'ماء', 0.500, 1, 0, '{vegan}', 10, null, null),
  ('coffee', 'coffee', 'turkish', 'Turkish coffee', 'قهوة تركية', 1.500, 4, 10, '{vegan}', 8, 'With cardamom if you like', 'مع هيل حسب الرغبة'),
  ('coffee', 'coffee', 'espresso', 'Espresso', 'إسبريسو', 1.750, 2, 5, '{vegan}', 6, null, null),
  ('coffee', 'coffee', 'latte', 'Latte', 'لاتيه', 2.750, 4, 190, '{vegetarian,contains_dairy}', 10, 'Espresso with steamed milk', 'إسبريسو مع حليب مبخر'),
  ('coffee', 'coffee', 'cappuccino', 'Cappuccino', 'كابتشينو', 2.600, 4, 140, '{vegetarian,contains_dairy}', 9, 'Espresso, milk and foam', 'إسبريسو وحليب ورغوة'),
  ('coffee', 'coffee', 'spanish', 'Spanish latte', 'سبانش لاتيه', 3.250, 5, 260, '{vegetarian,contains_dairy}', 7, 'With sweet condensed milk', 'مع حليب مكثف محلى'),
  ('coffee', 'cold', 'cold-brew', 'Cold brew', 'كولد برو', 3.000, 2, 15, '{vegan}', 5, 'Steeped for 16 hours', 'منقوعة 16 ساعة'),
  ('coffee', 'cold', 'iced-latte', 'Iced latte', 'لاتيه مثلج', 3.000, 3, 170, '{vegetarian,contains_dairy}', 8, null, null),
  ('coffee', 'cold', 'orange', 'Orange juice', 'عصير برتقال', 2.500, 3, 130, '{vegan}', 4, 'Freshly pressed', 'عصير طازج'),
  ('coffee', 'bakery', 'croissant', 'Butter croissant', 'كرواسون زبدة', 1.850, 3, 290, '{vegetarian,contains_dairy,contains_gluten}', 8, 'Baked here every morning', 'يخبز هنا كل صباح'),
  ('coffee', 'bakery', 'zaatar', 'Zaatar roll', 'لفافة زعتر', 1.650, 3, 270, '{vegan,contains_gluten}', 5, null, null),
  ('coffee', 'bakery', 'halloumi', 'Halloumi sandwich', 'ساندويش حلوم', 3.500, 7, 430, '{vegetarian,contains_dairy,contains_gluten}', 5, 'Grilled halloumi, tomato and mint', 'حلوم مشوي وبندورة ونعنع'),
  ('coffee', 'desserts', 'cheesecake', 'Date cheesecake', 'تشيز كيك بالتمر', 3.750, 3, 450, '{vegetarian,contains_dairy,contains_gluten,contains_eggs}', 5, null, null),
  ('coffee', 'desserts', 'brownie', 'Tahini brownie', 'براوني بالطحينة', 2.500, 3, 390, '{vegetarian,contains_gluten,contains_eggs}', 6, null, null),
  ('sahel', 'grill', 'seabass', 'Grilled sea bass', 'سمك قاروص مشوي', 9.000, 18, 520, '{contains_seafood}', 7, 'With lemon and cumin', 'مع ليمون وكمون'),
  ('sahel', 'grill', 'shrimp', 'Shrimp skewers', 'أسياخ روبيان', 8.500, 14, 400, '{contains_seafood}', 6, null, null),
  ('sahel', 'grill', 'chicken', 'Half grilled chicken', 'نصف دجاجة مشوية', 5.500, 18, 690, '{}', 8, null, null),
  ('sahel', 'sides', 'fries', 'Fries', 'بطاطا مقلية', 1.750, 7, 380, '{vegan}', 9, null, null),
  ('sahel', 'sides', 'salad', 'Green salad', 'سلطة خضراء', 2.250, 5, 110, '{vegan}', 6, null, null),
  ('sahel', 'drinks', 'soda', 'Soft drink', 'مشروب غازي', 0.850, 1, 140, '{vegan}', 9, null, null),
  ('sahel', 'drinks', 'water', 'Water', 'ماء', 0.500, 1, 0, '{vegan}', 9, null, null),
  ('zaman', 'mains', 'freekeh', 'Freekeh with chicken', 'فريكة بالدجاج', 6.500, 15, 720, '{contains_gluten}', 6, null, null),
  ('zaman', 'mains', 'rice', 'Rice with vegetables', 'أرز بالخضار', 4.000, 12, 510, '{vegan}', 5, null, null),
  ('zaman', 'drinks', 'tea', 'Tea', 'شاي', 0.750, 3, 5, '{vegan}', 8, null, null);

do $$ begin perform pg_temp.act_as('brand.bayt'); end $$;
insert into products (id, customer_id, brand_id, category_id, name_en, name_ar, description_en, description_ar, price, calories, prep_minutes, dietary_tags, sku, sort_order)
select pg_temp.sid('dish:' || d.brand || ':' || d.key), b.customer_id, b.id, pg_temp.sid('category:' || d.brand || ':' || d.category),
       d.name_en, d.name_ar, d.about_en, d.about_ar, d.price, d.calories, d.minutes, d.tags, upper(left(d.brand, 2)) || '-' || lpad(d.sort::text, 3, '0'), d.sort
from dish d join brands b on b.id = pg_temp.sid('brand:' || d.brand);

insert into option_groups (id, customer_id, brand_id, name_en, name_ar, min_choices, max_choices)
select pg_temp.sid('group:' || g.brand || ':' || g.key), b.customer_id, b.id, g.en, g.ar, g.least, g.most
from (values ('bayt', 'size', 'Size', 'الحجم', 1, 1), ('bayt', 'side', 'Side dish', 'طبق جانبي', 1, 1), ('bayt', 'extras', 'Extras', 'إضافات', 0, 3),
             ('coffee', 'size', 'Size', 'الحجم', 1, 1), ('coffee', 'milk', 'Milk', 'الحليب', 1, 1), ('coffee', 'extras', 'Extras', 'إضافات', 0, 2)
) as g (brand, key, en, ar, least, most) join brands b on b.id = pg_temp.sid('brand:' || g.brand);
insert into options (id, customer_id, brand_id, option_group_id, name_en, name_ar, price, is_default, sort_order)
select pg_temp.sid('option:' || o.brand || ':' || o.grp || ':' || o.en), b.customer_id, b.id, pg_temp.sid('group:' || o.brand || ':' || o.grp), o.en, o.ar, o.price, o.is_first, o.n
from (values
  ('bayt', 'size', 'Regular', 'عادي', 0, true, 1), ('bayt', 'size', 'Large', 'كبير', 2.500, false, 2),
  ('bayt', 'side', 'Rice', 'أرز', 0, true, 1), ('bayt', 'side', 'Fries', 'بطاطا مقلية', 0, false, 2), ('bayt', 'side', 'Grilled vegetables', 'خضار مشوية', 0.750, false, 3),
  ('bayt', 'extras', 'Garlic sauce', 'ثومية', 0.500, false, 1), ('bayt', 'extras', 'Pickles', 'مخلل', 0.350, false, 2), ('bayt', 'extras', 'Extra bread', 'خبز إضافي', 0.250, false, 3),
  ('coffee', 'size', 'Medium', 'وسط', 0, true, 1), ('coffee', 'size', 'Large', 'كبير', 0.750, false, 2),
  ('coffee', 'milk', 'Whole milk', 'حليب كامل الدسم', 0, true, 1), ('coffee', 'milk', 'Oat milk', 'حليب الشوفان', 0.650, false, 2), ('coffee', 'milk', 'Lactose-free', 'خالٍ من اللاكتوز', 0.500, false, 3),
  ('coffee', 'extras', 'Extra shot', 'جرعة إضافية', 0.600, false, 1), ('coffee', 'extras', 'Vanilla syrup', 'شراب الفانيلا', 0.450, false, 2)
) as o (brand, grp, en, ar, price, is_first, n) join brands b on b.id = pg_temp.sid('brand:' || o.brand);
insert into product_option_groups (customer_id, brand_id, product_id, option_group_id, sort_order)
select b.customer_id, b.id, pg_temp.sid('dish:' || x.brand || ':' || d.key), pg_temp.sid('group:' || x.brand || ':' || x.grp), x.n
from (values ('bayt', 'size', '{mansaf,maqluba,mixed}'::text[], 1), ('bayt', 'side', '{mixed,tawook,kebab,chops}', 2), ('bayt', 'extras', '{tawook,kebab,hummus,kibbeh}', 3),
             ('coffee', 'size', '{latte,cappuccino,spanish,iced-latte,cold-brew}', 1), ('coffee', 'milk', '{latte,cappuccino,spanish,iced-latte}', 2),
             ('coffee', 'extras', '{latte,cappuccino,iced-latte,cold-brew}', 3)) as x (brand, grp, dishes, n)
cross join lateral unnest(x.dishes) as d (key) join brands b on b.id = pg_temp.sid('brand:' || x.brand);

insert into menus (id, customer_id, brand_id, name_en, name_ar, description_en, description_ar, active_days, starts_at, ends_at, sort_order)
select pg_temp.sid('menu:' || m.key), b.customer_id, b.id, m.en, m.ar, m.a_en, m.a_ar, '{1,2,3,4,5,6,7}', m.starts, m.ends, m.n
from (values
  ('bayt', 'bayt', 'Main menu', 'القائمة الرئيسية', 'Served all day', 'طوال اليوم', null::time, null::time, 1),
  ('breakfast', 'bayt', 'Breakfast', 'الفطور', 'Every day from 7 to 12', 'يوميًا من 7 إلى 12', '07:00', '12:00', 2),
  ('coffee', 'coffee', 'Coffee and bakery', 'القهوة والمخبوزات', null, null, null, null, 1),
  ('sahel', 'sahel', 'Menu', 'القائمة', null, null, null, null, 1),
  ('zaman', 'zaman', 'Menu', 'القائمة', null, null, null, null, 1)
) as m (key, brand, en, ar, a_en, a_ar, starts, ends, n) join brands b on b.id = pg_temp.sid('brand:' || m.brand);
insert into menu_items (customer_id, brand_id, menu_id, product_id, sort_order)
select b.customer_id, b.id, pg_temp.sid('menu:' || case when d.category = 'breakfast' then 'breakfast' else d.brand end), pg_temp.sid('dish:' || d.brand || ':' || d.key), d.sort
from dish d join brands b on b.id = pg_temp.sid('brand:' || d.brand);
insert into menu_items (customer_id, brand_id, menu_id, product_id, sort_order)   -- drinks are on the breakfast menu too
select b.customer_id, b.id, pg_temp.sid('menu:breakfast'), pg_temp.sid('dish:bayt:' || d.key), d.sort
from dish d join brands b on b.id = pg_temp.sid('brand:bayt') where d.brand = 'bayt' and d.category = 'drinks';

do $$
begin
  perform publish_menu(pg_temp.sid('menu:bayt'), '{}', 'First menu');
  perform publish_menu(pg_temp.sid('menu:breakfast'), array[pg_temp.sid('branch:irbid')], 'Not served in Irbid');
  perform pg_temp.act_as('brand.coffee');  perform publish_menu(pg_temp.sid('menu:coffee'), '{}', 'First menu');
  perform pg_temp.act_as('owner.sahel');   perform publish_menu(pg_temp.sid('menu:sahel'));
  perform pg_temp.act_as('owner.zaman');   perform publish_menu(pg_temp.sid('menu:zaman'));
end $$;

-- -----------------------------------------------------------------------------
-- 6. Tables, counters, kitchen stations, rates and settings
-- -----------------------------------------------------------------------------
do $$ begin perform pg_temp.act_as('owner'); end $$;
insert into dining_areas (id, customer_id, brand_id, branch_id, name_en, name_ar, sort_order)
select pg_temp.sid('area:' || a.branch || ':' || a.key), b.customer_id, b.brand_id, b.id, a.en, a.ar, a.n
from (values ('abdoun', 'hall', 'Hall', 'الصالة', 1), ('abdoun', 'terrace', 'Terrace', 'التراس', 2), ('irbid', 'hall', 'Hall', 'الصالة', 1), ('irbid', 'family', 'Family section', 'قسم العائلات', 2),
             ('rainbow', 'inside', 'Inside', 'الداخل', 1), ('khalda', 'inside', 'Inside', 'الداخل', 1), ('aqaba', 'hall', 'Sea view', 'إطلالة البحر', 1), ('madaba', 'hall', 'Hall', 'الصالة', 1)
) as a (branch, key, en, ar, n) join branches b on b.id = pg_temp.sid('branch:' || a.branch);
insert into dining_tables (id, customer_id, brand_id, branch_id, area_id, name, seats, sort_order, is_in_use)
select pg_temp.sid('table:' || t.branch || ':' || t.letter || n), b.customer_id, b.brand_id, b.id, pg_temp.sid('area:' || t.branch || ':' || t.area),
       t.letter || n, (array[2, 4, 4, 6])[n % 4 + 1], n, not (t.letter = 'T' and n = 4)   -- one terrace table is out of use
from (values ('abdoun', 'hall', 'A', 8), ('abdoun', 'terrace', 'T', 4), ('irbid', 'hall', 'A', 6), ('irbid', 'family', 'F', 4), ('rainbow', 'inside', 'R', 6),
             ('khalda', 'inside', 'K', 4), ('aqaba', 'hall', 'S', 5), ('madaba', 'hall', 'M', 4)) as t (branch, area, letter, many)
join branches b on b.id = pg_temp.sid('branch:' || t.branch) cross join lateral generate_series(1, t.many) as n;
insert into pager_counters (id, customer_id, brand_id, branch_id, name)
select pg_temp.sid('counter:' || c.branch), b.customer_id, b.brand_id, b.id, 'Counter 1'
from (values ('rainbow'), ('khalda')) as c (branch) join branches b on b.id = pg_temp.sid('branch:' || c.branch);

insert into kitchen_stations (id, customer_id, brand_id, branch_id, name_en, name_ar, sort_order)
select pg_temp.sid('station:' || s.branch || ':' || s.key), b.customer_id, b.brand_id, b.id, s.en, s.ar, s.n
from (values ('abdoun', 'grill', 'Grill', 'المشاوي', 2), ('abdoun', 'bar', 'Bar', 'البار', 3), ('irbid', 'grill', 'Grill', 'المشاوي', 2), ('irbid', 'bar', 'Bar', 'البار', 3),
             ('rainbow', 'bakery', 'Bakery', 'المخبوزات', 2), ('khalda', 'bakery', 'Bakery', 'المخبوزات', 2)) as s (branch, key, en, ar, n)
join branches b on b.id = pg_temp.sid('branch:' || s.branch);
insert into station_routes (customer_id, brand_id, branch_id, station_id, category_id)
select b.customer_id, b.brand_id, b.id, pg_temp.sid('station:' || r.branch || ':' || r.station), pg_temp.sid('category:' || r.category)
from (values ('abdoun', 'grill', 'bayt:grill'), ('abdoun', 'bar', 'bayt:drinks'), ('irbid', 'grill', 'bayt:grill'), ('irbid', 'bar', 'bayt:drinks'),
             ('rainbow', 'bakery', 'coffee:bakery'), ('khalda', 'bakery', 'coffee:bakery')) as r (branch, station, category)
join branches b on b.id = pg_temp.sid('branch:' || r.branch);

-- Who works where, and how busy each branch is (tables and counter orders on a normal day).
create temp table place (branch text primary key, id uuid, brand text, waiter text, cashier text, manager text, kitchen text, owner text, tables int, counter int, from_day int, to_day int, weeks_before int);
insert into place values
  ('abdoun',  pg_temp.sid('branch:abdoun'),  'bayt',   'waiter.abdoun',   'cashier.abdoun',  'manager.abdoun',  'kitchen.abdoun',  'owner', 7, 0, 7, 0, 4),
  ('irbid',   pg_temp.sid('branch:irbid'),   'bayt',   'waiter.irbid',    'cashier.irbid',   'manager.irbid',   'kitchen.irbid',   'owner', 4, 0, 7, 0, 4),
  ('rainbow', pg_temp.sid('branch:rainbow'), 'coffee', 'cashier.rainbow', 'cashier.rainbow', 'manager.rainbow', 'kitchen.rainbow', 'owner', 2, 6, 7, 0, 4),
  ('khalda',  pg_temp.sid('branch:khalda'),  'coffee', 'cashier.khalda',  'cashier.khalda',  'manager.khalda',  'manager.khalda',  'owner', 1, 3, 7, 0, 4),
  ('aqaba',   pg_temp.sid('branch:aqaba'),   'sahel',  'cashier.sahel',   'cashier.sahel',   'owner.sahel',     'owner.sahel',     'owner.sahel', 3, 0, 7, 0, 1),
  ('madaba',  pg_temp.sid('branch:madaba'),  'zaman',  'owner.zaman',     'owner.zaman',     'owner.zaman',     'owner.zaman',     'owner.zaman', 3, 0, 7, 5, 2);

do $$
declare
  p  record;
begin
  for p in select * from place loop
    perform pg_temp.act_as(p.owner);
    perform set_branch_charge_rates(p.id, case when p.brand in ('bayt', 'sahel') then 10 else 0 end, 16);
    perform set_opening_hours(p.id, (select jsonb_agg(jsonb_build_object('weekday', d, 'opens_at', '00:00', 'closes_at', '00:00')) from generate_series(1, 7) d));
    perform set_qr_ordering(p.id, true);
  end loop;
  perform pg_temp.act_as('owner');
  perform set_billing_settings(pg_temp.sid('brand:bayt'), 10, 25, 0.010);
  perform set_billing_settings(pg_temp.sid('brand:coffee'), 5, 20, 0.050);
  perform set_online_payment_settings(pg_temp.sid('company:bayt'), 'practice');
  perform set_online_payment_settings(pg_temp.sid('company:coffee'), 'practice');
  perform set_review_settings(pg_temp.sid('brand:coffee'), 3);
  for p in select * from place where brand in ('bayt', 'coffee') loop
    perform add_review_link(p.id, 'Google', 'https://example.com/google/' || p.branch);
    perform add_review_link(p.id, 'Tripadvisor', 'https://example.com/tripadvisor/' || p.branch);
  end loop;
  perform hand_over_reviews(pg_temp.sid('brand:coffee'), pg_temp.sid('user:brand.coffee'));
  -- Prices: changes above 15% need a second approval.
  insert into approval_rules (customer_id, threshold_enabled, threshold_percent) values (pg_temp.sid('customer:qamar'), true, 15);
  perform pg_temp.act_as('manager.irbid');
  insert into facts (password) select 'request:' || request_branch_price(pg_temp.sid('branch:irbid'), pg_temp.sid('dish:bayt:mansaf'), null, 8.750, null, 'Irbid guests compare us with cheaper places nearby');
  perform pg_temp.act_as('brand.bayt');
  perform decide_price_request((select substr(password, 9)::uuid from facts where password like 'request:%'), true, 'Agreed for Irbid only');
  delete from facts where password like 'request:%';
end $$;
update facts set setup_audit_id = (select max(id) from audit_log);

-- -----------------------------------------------------------------------------
-- 7. The last week of work, up to now
-- -----------------------------------------------------------------------------
create temp table words (stars int, language text, comment text, topics text[]);
insert into words values
  (5, 'en', 'The best mansaf in Amman. We will be back with the family.', '{food,service}'), (5, 'ar', 'الأكل رائع والخدمة سريعة، شكرًا لكم', '{food,speed}'),
  (5, 'en', null, '{food}'), (5, 'ar', 'مكان نظيف وموظفون لطفاء', '{service,cleanliness}'), (5, 'en', 'Friendly people and fast service.', '{service,speed}'), (5, 'ar', null, '{}'),
  (5, 'en', 'Paying from the phone was so easy.', '{speed}'), (5, 'ar', 'أفضل مكان في المنطقة، أنصح به', '{food,value}'), (5, 'en', 'Lovely place, clean and calm.', '{cleanliness}'),
  (4, 'en', 'Very good food, a little noisy in the evening.', '{food}'), (4, 'ar', 'لذيذ جدًا لكن السعر مرتفع قليلًا', '{food,value}'), (4, 'en', null, '{service}'), (4, 'ar', 'تجربة جميلة', '{food,service}'),
  (3, 'en', 'It was fine, but we waited long for the bill.', '{speed}'), (3, 'ar', 'عادي، توقعت أفضل', '{food}'), (3, 'en', 'Good food but small portions.', '{food,value}'),
  (2, 'en', 'The food came cold and nobody checked on us.', '{food,service}'), (2, 'ar', 'انتظرنا أكثر من نصف ساعة', '{speed}'),
  (1, 'en', 'Wrong order twice. Very disappointing.', '{service}'), (1, 'ar', 'الطاولة لم تكن نظيفة والطعام بارد', '{cleanliness,food}');

create temp table visit (
  n serial, branch text, day date, guest_id uuid, session_id uuid, order_id uuid, bill_id uuid,
  t_order timestamptz, t_bill timestamptz, t_paid timestamptz, t_freed timestamptz);
-- When something happened. Filled during the work, used in step 8.
create temp table moment (id uuid primary key, at timestamptz);

-- A random order. p_light: only drinks and sweets.
create or replace function pg_temp.basket(p_brand text, p_lines int, p_light boolean default false) returns jsonb language sql volatile as $$
  select jsonb_agg(jsonb_build_object('menu_id', pg_temp.sid('menu:' || p_brand), 'product_id', d.id,
           'quantity', case when random() < 0.25 then 2 else 1 end,
           'option_ids', (
             select coalesce(jsonb_agg(o.id), '[]') from product_option_groups pg join option_groups g on g.id = pg.option_group_id
             cross join lateral (select x.id from options x where x.option_group_id = g.id and d.id is not null
                                 order by case when x.is_default then random() * 2 else random() end desc limit 1) o
             where pg.product_id = d.id and (g.min_choices > 0 or random() < 0.3)),
           'note', case when random() < 0.04 then (array['No onion please', 'بدون ملح', 'Not spicy', 'الصلصة على جنب'])[1 + floor(random() * 4)::int] end))
  from (select pg_temp.sid('dish:' || brand || ':' || key) as id from dish
        where brand = p_brand and category <> 'breakfast' and (not p_light or category in ('drinks', 'desserts', 'cold', 'coffee', 'bakery'))
        order by random() ^ (1.0 / weight) desc limit p_lines) d;
$$;

-- The kitchen cooks everything of an order, and it is served. The same steps as
-- the app's move_order_items(), all dishes at once because that is much faster.
create or replace function pg_temp.cook_and_serve(p_order uuid, p_kitchen text, p_waiter text) returns void language plpgsql as $$
begin
  insert into order_events (customer_id, brand_id, branch_id, table_session_id, order_id, order_item_id, event, details, actor_user_id)
  select i.customer_id, i.brand_id, i.branch_id, o.table_session_id, o.id, i.id, 'item_moved', jsonb_build_object('from', x.a, 'to', x.b),
         pg_temp.sid('user:' || case when x.b = 'served' then p_waiter else p_kitchen end)
  from order_items i join orders o on o.id = i.order_id
  cross join (values (1, 'sent', 'preparing'), (2, 'preparing', 'ready'), (3, 'ready', 'served')) as x (n, a, b)
  where i.order_id = p_order and i.status = 'sent' order by i.line_no, x.n;
  update order_items set status = 'served', status_changed_at = now() where order_id = p_order and status = 'sent';
end $$;

create or replace function pg_temp.review(p place, p_key text, p_bill uuid, p_at timestamptz) returns void language plpgsql as $$
declare
  r        double precision := random();
  v_stars  int := case when r < 0.50 then 5 when r < 0.78 then 4 when r < 0.89 then 3 when r < 0.96 then 2 else 1 end;
  w        words;
  v_id     uuid;
  v_case   uuid;
  v_paid   timestamptz := (select closed_at from bills where id = p_bill);
begin
  select * into w from words where stars = v_stars order by random() limit 1;
  perform pg_temp.act_as(null);
  perform guest_give_review(p_key, case when p_key is null then (select review_code from bills where id = p_bill) end, w.stars, w.topics, w.comment, w.language);
  select id into v_id from reviews where bill_id = p_bill;
  insert into moment values (v_id, p_at);
  select id into v_case from review_cases where review_id = v_id;
  if v_case is null then
    return;
  end if;
  insert into moment values (v_case, p_at);
  if random() < 0.5 then
    perform guest_leave_phone(p_key, case when p_key is null then (select review_code from bills where id = p_bill) end, '+96279000' || (1000 + floor(random() * 9000)::int));
  end if;
  if p_at < now() - interval '30 hours' then   -- older cases were taken; the newest wait for you
    perform pg_temp.act_as(p.manager);
    perform take_review_case(v_case);
    if p_at < now() - interval '4 days' then
      perform add_review_case_note(v_case, 'Called the guest and listened to what happened.');
      perform close_review_case(v_case, (array['Apologised and offered a free dessert on the next visit.', 'Spoke with the kitchen about temperature checks.', 'اعتذرنا للضيف وراجعنا الموضوع مع الفريق.'])[1 + floor(random() * 3)::int]);
    end if;
  end if;
end $$;

-- The guest pays at the cashier.
create or replace function pg_temp.pay(p_bill uuid, p_cashier text, p_at timestamptz) returns void language plpgsql as $$
declare
  b         branches := (select x from branches x join bills y on y.branch_id = x.id where y.id = p_bill);
  v_total   numeric;
  v_left    numeric;
  v_part    numeric;
  v_tip     numeric;
  v_method  text;
  v_id      uuid;
  i         int;
  v_people  int := case when random() < 0.18 then 2 else 1 end;
begin
  perform pg_temp.act_as(p_cashier);
  select authz.bill_total(y) into v_total from bills y where id = p_bill;
  v_left := v_total;
  for i in 1..v_people loop
    v_part := case when i = v_people then v_left else round(v_total / 2, 3) end;
    v_tip := case when random() < 0.25 then (array[0.5, 1, 1, 2])[1 + floor(random() * 4)::int] else 0 end;
    v_method := (array['cash', 'cash', 'card', 'card', 'cliq'])[1 + floor(random() * 5)::int];
    v_id := gen_random_uuid();
    perform authz.take_payment(b, p_bill, jsonb_strip_nulls(jsonb_build_object('method', v_method, 'amount', v_part, 'tip', v_tip,
      'cash_given', case when v_method = 'cash' then ceil((v_part + v_tip + 0.1) / 5) * 5 end,
      'reference', case when v_method <> 'cash' then 'S' || (100000 + floor(random() * 900000)::int) end)), v_total, v_id);
    insert into moment select id, p_at - (v_people - i) * interval '1 minute' from payments where submission_id = v_id;
    v_left := v_left - v_part;
  end loop;
end $$;

create or replace function pg_temp.table_visit(p place, p_day date, p_at timestamptz) returns void language plpgsql as $$
declare
  v         visit;
  v_table   uuid;
  v_key     text;
  v_sent    jsonb;
  v_id      uuid;
  v_total   numeric;
  v_again   boolean := random() < 0.35;
  v_online  boolean;
  r         record;
begin
  v.branch := p.branch; v.day := p_day; v.t_order := p_at;
  v.t_bill := p_at + (40 + random() * 30) * interval '1 minute';
  v.t_paid := v.t_bill + (3 + random() * 6) * interval '1 minute';
  v.t_freed := v.t_paid + interval '4 minutes';
  select id into v_table from dining_tables where branch_id = p.id and is_in_use order by random() limit 1;

  if random() < 0.35 then   -- the guests order on their phone
    perform pg_temp.act_as(null);
    v_key := guest_scan((select code from table_qr_codes where table_id = v_table and replaced_at is null)) ->> 'key';
    perform guest_send(v_key, pg_temp.basket(p.brand, 2 + floor(random() * 4)::int), gen_random_uuid(),
                       (array['Sara', 'Khaled', 'محمد', 'رنا', null])[1 + floor(random() * 5)::int]);
    select g.id, g.table_session_id, o.id into v.guest_id, v.session_id, v.order_id
    from guest_sessions g join orders o on o.guest_session_id = g.id where g.key_hash = authz.scramble(v_key);
    perform pg_temp.act_as(p.waiter);
    perform confirm_table_guests(v.session_id);
  else
    perform pg_temp.act_as(p.waiter);
    v_sent := place_staff_order(p.id, v_table, pg_temp.basket(p.brand, 2 + floor(random() * 5)::int), gen_random_uuid());
    v.order_id := (v_sent ->> 'order_id')::uuid; v.session_id := (v_sent ->> 'table_session_id')::uuid;
  end if;
  if random() < 0.05 and (select count(*) from order_items where order_id = v.order_id) > 1 then
    perform cancel_order_items(array[(select id from order_items where order_id = v.order_id order by line_no desc limit 1)], 'The guest changed their mind');
  end if;
  if v_again then
    perform place_staff_order(p.id, v_table, pg_temp.basket(p.brand, 1 + floor(random() * 2)::int, true), gen_random_uuid(), v.order_id);
  end if;
  perform pg_temp.cook_and_serve(v.order_id, p.kitchen, p.waiter);

  v.bill_id := (make_table_bill(v.session_id) ->> 'id')::uuid;
  if random() < 0.08 then
    perform pg_temp.act_as(case when random() < 0.3 then p.manager else p.cashier end);
    perform give_bill_discount(v.bill_id, 'percent', 5, (array['Regular guest', 'Waited too long', 'ضيف دائم'])[1 + floor(random() * 3)::int]);
  end if;
  v_online := v_key is not null and p.brand in ('bayt', 'coffee') and random() < 0.45;
  if p.branch in ('abdoun', 'irbid') and p_day = (select today from facts) - 5 and not exists (select 1 from visit where branch = p.branch and day = p_day) then   -- one lost bill a week
    perform pg_temp.act_as(p.manager);
    perform close_uncollected_bill(v.bill_id, 'The guests left without paying');
  elsif v_online then
    select authz.bill_total(b) into v_total from bills b where id = v.bill_id;
    perform pg_temp.act_as(null);
    v_id := (start_online_payment(v_key, v.bill_id, null, null, v_total, case when random() < 0.5 then 1 else 0 end, v_total, gen_random_uuid(), false, 'http://localhost:5173') ->> 'id')::uuid;
    perform save_online_result(v_id, 'paid', 'SAMPLE-' || left(v_id::text, 8), (select amount + tip from online_payments where id = v_id), 'JOD', null);
    insert into moment select x, v.t_paid from online_payments a, unnest(array[a.id, a.payment_id]) x where a.id = v_id;
  else
    perform pg_temp.pay(v.bill_id, p.cashier, v.t_paid);
  end if;
  if (select status from bills where id = v.bill_id) not in ('paid', 'uncollected') then
    raise exception 'Sample bill was not closed';
  end if;

  if (select status from bills where id = v.bill_id) = 'paid' then
    if random() < 0.02 and (select count(*) = 1 from payments where bill_id = v.bill_id and method <> 'online') then   -- one dish goes back
      perform pg_temp.act_as(p.manager);
      select jsonb_build_array(jsonb_build_object('order_item_id', i.order_item_id, 'quantity', 1)) as items, y.method, y.cash_session_id
      into r from bill_items i join payments y on y.bill_id = i.bill_id where i.bill_id = v.bill_id order by i.gross desc limit 1;
      v_id := gen_random_uuid();
      perform refund_bill(v.bill_id, r.items, r.method, 'The dish was not as ordered', v_id, quote_refund(v.bill_id, r.items), 0, null, r.cash_session_id);
      insert into moment select id, v.t_paid + interval '3 minutes' from refunds where submission_id = v_id;
    end if;
    if random() < (case when v_key is not null then 0.5 else 0.08 end) then
      perform pg_temp.review(p, v_key, v.bill_id, v.t_paid + interval '3 minutes');
    end if;
  end if;
  perform pg_temp.act_as(p.waiter);
  perform free_table(v.session_id);
  insert into visit (branch, day, guest_id, session_id, order_id, bill_id, t_order, t_bill, t_paid, t_freed)
  values (v.branch, v.day, v.guest_id, v.session_id, v.order_id, v.bill_id, v.t_order, v.t_bill, v.t_paid, v.t_freed);
end $$;

create or replace function pg_temp.counter_visit(p place, p_day date, p_at timestamptz) returns void language plpgsql as $$
declare
  v_order   uuid;
  v_bill    uuid;
  v_id      uuid := gen_random_uuid();
  v_due     numeric;
  x         record;
  v_method  text := (array['cash', 'card', 'card', 'cliq'])[1 + floor(random() * 4)::int];
begin
  perform pg_temp.act_as(p.cashier);
  v_order := (place_pager_order(p.id, pg_temp.sid('counter:' || p.branch), pg_temp.basket(p.brand, 1 + floor(random() * 3)::int), gen_random_uuid(),
              (array['Lama', 'Faris', 'هبة', 'سيف', null])[1 + floor(random() * 5)::int]) ->> 'order_id')::uuid;
  select * into x from authz.pager_bill(v_order, 'payments.take');
  v_bill := (x.bl).id;
  v_due := authz.bill_total(x.bl);
  perform authz.take_payment(x.b, v_bill, jsonb_build_object('method', v_method, 'amount', v_due), v_due, v_id);
  insert into moment select id, p_at + interval '1 minute' from payments where submission_id = v_id;
  perform pg_temp.cook_and_serve(v_order, p.kitchen, p.cashier);
  if random() < 0.12 then
    perform pg_temp.review(p, null, v_bill, p_at + interval '25 minutes');
  end if;
  insert into visit (branch, day, order_id, bill_id, t_order, t_bill, t_paid)
  values (p.branch, p_day, v_order, v_bill, p_at, p_at + interval '1 minute', p_at + interval '1 minute');
end $$;

do $$
declare
  f          facts := (select x from facts x);
  p          place;
  v_back     int;
  v_day      date;
  v_midnight timestamptz;
  v_drawer   uuid;
  v_expected numeric;
  v_busy     numeric;
  v          record;
begin
  perform setseed(0.42);   -- the same "random" sample every time
  for v_back in reverse f.days..0 loop
    v_day := f.today - v_back;
    v_midnight := v_day::timestamp at time zone 'Asia/Amman';
    v_busy := case when extract(isodow from v_day) in (4, 5) then 1.5 when extract(isodow from v_day) = 7 then 0.8 else 1 end * (0.8 + random() * 0.4);
    if v_back = 2 then   -- practice tax invoices for the last days
      perform pg_temp.act_as('owner');
      perform set_tax_settings(pg_temp.sid('company:bayt'), 'practice', 'sales', '1234567');
    end if;
    for p in select * from place where v_back between to_day and from_day order by branch loop
      perform pg_temp.act_as(p.cashier);
      v_drawer := (open_cash_session(p.id, 50) ->> 'id')::uuid;
      insert into moment values (v_drawer, least(v_midnight + interval '8 hours', now() - interval '5 minutes'));
      for v in select * from (
                 select true as at_table, v_midnight + case when random() < 0.4 then interval '13 hours' + random() * interval '2 hours' else interval '18 hours' + random() * interval '3 hours 30 minutes' end as at
                 from generate_series(1, round(p.tables * v_busy)::int)
                 union all
                 select false, v_midnight + interval '9 hours' + random() * interval '13 hours' from generate_series(1, round(p.counter * v_busy)::int)) x
               where x.at < now() - interval '100 minutes' order by x.at loop
        if v.at_table then
          perform pg_temp.table_visit(p, v_day, v.at);
        else
          perform pg_temp.counter_visit(p, v_day, v.at);
        end if;
      end loop;
      if random() < 0.1 then
        perform pg_temp.act_as(p.manager);
        perform add_cash_movement(v_drawer, 'out', 3.5, 'Bought ice and napkins');
        insert into moment select id, least(v_midnight + interval '16 hours', now()) from cash_movements where cash_session_id = v_drawer;
      end if;
      if v_back > 0 then   -- today's drawers stay open
        perform pg_temp.act_as(p.cashier);
        v_expected := authz.cash_expected(v_drawer);
        perform close_cash_session(v_drawer, greatest(v_expected + (array[0, 0, 0, 0, 0, 0, 0, 0, -2, -0.5, 0.25])[1 + floor(random() * 11)::int], 0));
      end if;
    end loop;
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- 8. Move the finished work to the days it belongs to
-- -----------------------------------------------------------------------------
do $$
declare
  v_start  timestamptz := (select (today - days * (weeks_before + 1) - 2)::timestamp at time zone 'Asia/Amman' + interval '10 hours' from facts);
  v_setup  bigint := (select setup_audit_id from facts);
  t        text;
begin
  create index on visit (order_id); create index on visit (session_id); create index on visit (bill_id);
  analyze visit; analyze moment;
  -- These rows are normally locked for good; see step 2.
  execute 'set local session_replication_role = replica';

  update orders o set order_no = o.order_no + 100000 from visit v where v.order_id = o.id;
  update orders o set business_date = v.day, order_no = v.no, created_at = v.t_order, paid_at = case when o.paid_at is not null then v.t_paid end
  from (select order_id, day, t_order, t_paid, row_number() over (partition by branch, day order by t_order, n) as no from visit) v where v.order_id = o.id;
  delete from order_counters where branch_id in (select id from place);
  insert into order_counters (branch_id, business_date, last_no) select branch_id, business_date, max(order_no) from orders where branch_id in (select id from place) group by 1, 2;

  update table_sessions s set business_date = v.day, created_at = v.t_order, updated_at = v.t_freed, closed_at = v.t_freed,
         guests_checked_at = case when s.guests_checked_at is not null then v.t_order + interval '2 minutes' end
  from visit v where v.session_id = s.id;
  update guest_sessions g set created_at = v.t_order - interval '4 minutes', last_seen_at = v.t_freed, ended_at = case when g.ended_at is not null then v.t_freed end
  from visit v where v.guest_id = g.id;
  update order_batches b set created_at = v.t_order + case when b.batch_no > 1 then interval '20 minutes' else interval '0' end from visit v where v.order_id = b.order_id;

  -- Kitchen: started after 2 minutes, ready after about the dish's usual time, served 2 minutes later.
  create temp table cooked on commit drop as
  select i.id, b.created_at, greatest(b.created_at, o.paid_at) as sent_at,
         greatest(b.created_at, o.paid_at) + (3 + coalesce(d.prep_minutes, 5) * (0.8 + (abs(hashtext(i.id::text)) % 60) / 100.0)) * interval '1 minute' as ready_at
  from visit v join order_items i on i.order_id = v.order_id join order_batches b on b.id = i.batch_id join orders o on o.id = i.order_id join products d on d.id = i.product_id;
  create index on cooked (id); analyze cooked;
  update order_items i set created_at = c.created_at, updated_at = c.ready_at + interval '2 minutes',
         status_changed_at = case when i.status = 'cancelled' then c.sent_at + interval '1 minute' else c.ready_at + interval '2 minutes' end
  from cooked c where c.id = i.id;
  update order_events e set created_at = case
           when e.event = 'item_moved' and e.details ->> 'to' = 'preparing' then c.sent_at + interval '2 minutes'
           when e.event = 'item_moved' and e.details ->> 'to' = 'ready' then c.ready_at
           when e.event = 'item_moved' then c.ready_at + interval '2 minutes'
           else c.sent_at + interval '1 minute' end
  from cooked c where c.id = e.order_item_id;
  update order_events e set created_at = case
           when e.event = 'batch_sent' and (e.details ->> 'batch_no')::int > 1 then v.t_order + interval '20 minutes'
           when e.event in ('batch_sent', 'session_opened', 'guests_confirmed') then v.t_order
           when e.event in ('bill_opened', 'bill_changed') then v.t_bill
           when e.event = 'table_freed' then v.t_freed
           when e.event = 'refund_made' then v.t_paid + interval '3 minutes'
           else v.t_paid end
  from visit v where e.order_item_id is null and (e.order_id = v.order_id or (e.order_id is null and e.table_session_id = v.session_id));

  update bills b set business_date = v.day, created_at = v.t_bill, fixed_at = v.t_paid, closed_at = v.t_paid from visit v where v.bill_id = b.id;
  update bill_discounts x set created_at = v.t_bill from visit v where v.bill_id = x.bill_id;
  update payments x set created_at = m.at from moment m where m.id = x.id;
  update online_payments x set created_at = m.at - interval '2 minutes', finished_at = m.at, expires_at = m.at + interval '15 minutes' from moment m where m.id = x.id;
  update refunds x set created_at = m.at from moment m where m.id = x.id;
  update cash_movements x set created_at = m.at from moment m where m.id = x.id;
  update cash_sessions x set opened_at = m.at, closed_at = case when x.closed_at is not null then m.at + interval '15 hours 30 minutes' end from moment m where m.id = x.id;
  update tax_documents x set created_at = v.t_paid, issue_date = v.day from visit v where v.bill_id = x.bill_id;
  update reviews x set created_at = m.at from moment m where m.id = x.id;
  update review_cases x set created_at = m.at, contact_given_at = case when x.contact_given_at is not null then m.at + interval '1 minute' end,
         taken_at = case when x.taken_at is not null then m.at + interval '12 hours' end, closed_at = case when x.closed_at is not null then m.at + interval '2 days' end,
         late_told_at = case when x.taken_at is null then x.late_told_at end
  from moment m where m.id = x.id;
  update review_case_notes x set created_at = m.at + case when x.is_outcome then interval '2 days' else interval '13 hours' end from moment m where m.id = x.case_id;

  -- The History screen: first the setup, then each step at its own time.
  update audit_log a set occurred_at = v_start + (a.id - v_setup + 5000) * interval '1 second' where a.id <= v_setup and a.customer_id in (select customer_id from branches where id in (select id from place)) and a.occurred_at = now();
  update audit_log a set occurred_at = x.at from (
      select m.id::text as id, null::text as action, m.at from moment m
      union all select i.id::text, null, i.status_changed_at from order_items i where i.status = 'cancelled' and i.branch_id in (select id from place)
      union all select d.id::text, null, d.created_at from bill_discounts d where d.branch_id in (select id from place)
      union all select b.id::text, 'bill.uncollected', b.closed_at from bills b where b.status = 'uncollected' and b.branch_id in (select id from place)) x
  where a.row_id = x.id and a.id > v_setup and (x.action is null or a.action = x.action);
  update audit_log a set occurred_at = s.closed_at from cash_sessions s where a.row_id = s.id::text and a.action = 'cash_session.closed' and a.id > v_setup;
  update audit_log a set occurred_at = case a.action when 'review_case.taken' then c.taken_at when 'review_case.closed' then c.closed_at else a.occurred_at end
  from review_cases c where a.row_id = c.id::text and a.action like 'review_case.%' and a.id > v_setup;

  update notifications n set created_at = x.at, read_at = case when x.at < now() - interval '2 days' then x.at + interval '3 hours' end
  from (select 'cash:' || s.id as key, s.closed_at as at from cash_sessions s where s.branch_id in (select id from place)
        union all select 'case:' || c.id, c.created_at from review_cases c where c.branch_id in (select id from place)) x where n.event_key = x.key;
  delete from outgoing_emails where customer_id in (select customer_id from branches where id in (select id from place));   -- nobody gets five weeks of old emails

  -- The setup itself happened before the first day.
  foreach t in array '{customers,legal_entities,brands,branches,assignments,menu_categories,products,option_groups,options,menus,dining_areas,dining_tables,table_qr_codes,pager_counters,pager_counter_codes,kitchen_stations,review_links,price_requests,branch_price_overrides,branch_charge_rates}'::text[] loop
    execute format('update public.%I x set created_at = $1 where %s in (select customer_id from branches where id in (select id from pg_temp.place))', t, case when t = 'customers' then 'x.id' else 'x.customer_id' end) using v_start;
  end loop;
  update menu_versions x set published_at = v_start where customer_id in (select customer_id from branches where id in (select id from place));
  update price_requests x set starts_on = v_start::date, decided_at = v_start + interval '3 hours', expires_at = v_start + interval '14 days' where customer_id = pg_temp.sid('customer:qamar');
  update branch_price_overrides x set starts_on = v_start::date where customer_id = pg_temp.sid('customer:qamar');
  update branch_charge_rates x set starts_on = v_start::date where branch_id in (select id from place);
  update notifications n set created_at = v_start, read_at = v_start where kind like 'price%' and customer_id = pg_temp.sid('customer:qamar');
  execute 'set local session_replication_role = origin';
end $$;

-- -----------------------------------------------------------------------------
-- 9. The weeks before: the same week again, each time with some visits left out
-- -----------------------------------------------------------------------------
-- Copies the rows of one table that belong to the repeated visits. Every copied
-- row gets a new id made from the old one, so the copies fit together.
create or replace function pg_temp.copy_rows(p_table text, p_belongs text) returns void language plpgsql as $$
declare
  v_names   text;
  v_values  text;
begin
  select string_agg(quote_ident(a.attname), ', ' order by a.attnum),
         string_agg(case
           when a.attname = any ('{id,order_id,table_session_id,guest_session_id,batch_id,order_item_id,bill_id,payment_id,refund_id,review_id,case_id,cash_session_id,submission_id}')
             then format('md5(x.%I::text || v.w)::uuid', a.attname)
           when a.attname = 'key_hash' then 'md5(x.key_hash || v.w) || md5(v.w || x.key_hash)'
           when a.attname = 'review_code' then 'md5(x.review_code || v.w)'
           when a.attname in ('bill_no', 'order_no') then format('x.%I + v.w * 100000', a.attname)
           when a.atttypid = 'timestamptz'::regtype then format('x.%I - v.w * interval ''7 days''', a.attname)
           when a.attname = 'business_date' then 'x.business_date - v.w * 7'
           when p_table = 'order_events' and a.attname = 'details' then
             'case when x.details ? ''bill_id'' then x.details || jsonb_build_object(''bill_id'', md5((x.details ->> ''bill_id'') || v.w)::uuid) else x.details end'
           else format('x.%I', a.attname) end, ', ' order by a.attnum)
  into v_names, v_values
  from pg_attribute a
  where a.attrelid = ('public.' || p_table)::regclass and a.attnum > 0 and not a.attisdropped and a.attidentity = '' and a.attgenerated = '';
  execute format('insert into public.%I (%s) select %s from public.%I x join pg_temp.again v on %s', p_table, v_names, v_values, p_table, p_belongs);
end $$;

do $$
begin
  create temp table again on commit drop as
  select v.*, w from visit v join place p using (branch) cross join lateral generate_series(1, p.weeks_before) w
  where v.day < (select today from facts) and random() < (array[0.93, 0.97, 0.86, 0.80])[w];
  create index on again (order_id); create index on again (session_id); create index on again (bill_id);
  analyze again;
  execute 'set local session_replication_role = replica';   -- see step 2

  perform pg_temp.copy_rows('table_sessions', 'x.id = v.session_id');
  perform pg_temp.copy_rows('guest_sessions', 'x.id = v.guest_id');
  perform pg_temp.copy_rows('orders', 'x.id = v.order_id');
  perform pg_temp.copy_rows('order_batches', 'x.order_id = v.order_id');
  perform pg_temp.copy_rows('order_items', 'x.order_id = v.order_id');
  perform pg_temp.copy_rows('order_item_options', 'x.order_id = v.order_id');
  perform pg_temp.copy_rows('order_events', 'x.order_id = v.order_id');
  perform pg_temp.copy_rows('order_events', 'x.order_id is null and x.table_session_id = v.session_id');
  perform pg_temp.copy_rows('bills', 'x.id = v.bill_id');
  perform pg_temp.copy_rows(t, 'x.bill_id = v.bill_id')
  from unnest('{bill_orders,bill_items,bill_discounts,payments,payment_items,online_payments,refunds,refund_items}'::text[]) t;
  perform pg_temp.copy_rows('reviews', 'x.bill_id = v.bill_id and random() < 0.7');

  -- Drawers: all of them, counted again because some visits were left out.
  create temp table drawers on commit drop as
  select s.id, md5(s.id::text || w)::uuid as new_id, w, s.counted - s.expected as difference
  from cash_sessions s join place p on p.id = s.branch_id cross join lateral generate_series(1, p.weeks_before) w where s.closed_at is not null;
  drop table again;
  create temp table again on commit drop as select id as cash_session_id, w from drawers;
  perform pg_temp.copy_rows('cash_sessions', 'x.id = v.cash_session_id');
  perform pg_temp.copy_rows('cash_movements', 'x.cash_session_id = v.cash_session_id');
  update cash_sessions s set expected = e.expected, counted = greatest(e.expected + d.difference, 0)
  from drawers d cross join lateral (select authz.cash_expected(d.new_id) as expected) e where s.id = d.new_id;

  -- Other words in the copied reviews. Their cases were all solved.
  update reviews r set language = w.language, comment = w.comment, topics = w.topics
  from (select distinct on (r.id) r.id, w.* from reviews r join words w using (stars)
        where r.branch_id in (select id from place) and r.created_at < (select today - days from facts) order by r.id, random()) w where w.id = r.id;
  insert into review_cases (customer_id, brand_id, branch_id, review_id, status, created_at, taken_at, taken_by, closed_at, closed_by)
  select r.customer_id, r.brand_id, r.branch_id, r.id, 'closed', r.created_at, r.created_at + interval '10 hours', pg_temp.sid('user:' || p.manager), r.created_at + interval '1 day', pg_temp.sid('user:' || p.manager)
  from reviews r join place p on p.id = r.branch_id
  where r.created_at < (select today - days from facts) and r.stars <= coalesce((select case_up_to_stars from review_settings s where s.brand_id = r.brand_id), 2);
  insert into review_case_notes (customer_id, brand_id, branch_id, case_id, note, is_outcome, created_at, created_by)
  select c.customer_id, c.brand_id, c.branch_id, c.id, 'Called the guest, apologised and spoke with the team.', true, c.closed_at, c.closed_by
  from review_cases c where c.branch_id in (select id from place) and c.status = 'closed' and not exists (select 1 from review_case_notes n where n.case_id = c.id);

  -- Numbers of orders and bills in the order of time.
  update orders o set order_no = x.no from (select id, row_number() over (partition by branch_id, business_date order by created_at, id) as no from orders where branch_id in (select id from place) and order_no > 100000) x where x.id = o.id;
  delete from order_counters where branch_id in (select id from place);
  insert into order_counters (branch_id, business_date, last_no) select branch_id, business_date, max(order_no) from orders where branch_id in (select id from place) group by 1, 2;
  update bills set bill_no = bill_no + 1000000 where branch_id in (select id from place);
  update bills b set bill_no = x.no from (select id, row_number() over (partition by branch_id order by closed_at, id) as no from bills where branch_id in (select id from place)) x where x.id = b.id;
  update bill_counters c set last_no = (select max(bill_no) from bills b where b.branch_id = c.branch_id) where branch_id in (select id from place);

  -- The History of the copied weeks, and the right bill numbers everywhere.
  insert into audit_log (occurred_at, actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, new_values)
  select y.created_at, y.created_by, 'payment.taken', y.customer_id, y.brand_id, y.branch_id, 'payments', y.id::text,
         jsonb_build_object('bill_no', 0, 'method', y.method, 'amount', y.amount, 'tip', y.tip, 'currency', 'JOD')
  from payments y where y.branch_id in (select id from place) and y.method <> 'online' and y.created_at < (select today - days from facts)
  union all
  select y.created_at, y.created_by, 'refund.made', y.customer_id, y.brand_id, y.branch_id, 'refunds', y.id::text,
         jsonb_build_object('bill_no', 0, 'method', y.method, 'amount', y.amount, 'tip', y.tip, 'currency', 'JOD', 'reason', y.reason)
  from refunds y where y.branch_id in (select id from place) and y.created_at < (select today - days from facts)
  order by 1;
  update audit_log a set new_values = a.new_values || jsonb_build_object('bill_no', b.bill_no)
  from (select id, bill_id from payments union all select id, bill_id from refunds union all select id, id from bills) y join bills b on b.id = y.bill_id
  where a.row_id = y.id::text and a.new_values ? 'bill_no' and b.branch_id in (select id from place);
  execute 'set local session_replication_role = origin';
end $$;

-- -----------------------------------------------------------------------------
-- 10. Right now: things that wait for you to try
-- -----------------------------------------------------------------------------
create or replace function pg_temp.d(p_brand text, p_dish text, p_quantity int default 1, p_options text[] default '{}', p_note text default null) returns jsonb language sql stable as $$
  select jsonb_build_object('menu_id', pg_temp.sid('menu:' || p_brand), 'product_id', pg_temp.sid('dish:' || p_brand || ':' || p_dish), 'quantity', p_quantity, 'note', p_note,
    'option_ids', (select coalesce(jsonb_agg(pg_temp.sid('option:' || p_brand || ':' || o)), '[]') from unnest(p_options) o));
$$;
-- Move a dish of an order forward, step by step.
create or replace function pg_temp.push(p_order uuid, p_dish text, p_to text) returns void language plpgsql as $$
declare
  v_ids   uuid[] := (select array_agg(id) from order_items where order_id = p_order and (p_dish is null or name_en = p_dish) and status = 'sent');
begin
  perform move_order_items(v_ids, 'sent', 'preparing');
  if p_to in ('ready', 'served') then perform move_order_items(v_ids, 'preparing', 'ready'); end if;
  if p_to = 'served' then perform move_order_items(v_ids, 'ready', 'served'); end if;
end $$;

do $$
declare
  a        uuid := pg_temp.sid('branch:abdoun');
  r        uuid := pg_temp.sid('branch:rainbow');
  o        uuid;
  s        uuid;
  bl       uuid;
  k        text;
  k2       text;
  v_total  numeric;
  v_id     uuid;
  v_no     int := 0;
  x        record;
begin
  -- A1: a waiter's order, part cooking, part ready to be served.
  perform pg_temp.act_as('waiter.abdoun');
  o := (place_staff_order(a, pg_temp.sid('table:abdoun:A1'), jsonb_build_array(pg_temp.d('bayt', 'hummus'), pg_temp.d('bayt', 'mansaf', 2, '{size:Large}'), pg_temp.d('bayt', 'lemon-mint', 2)), gen_random_uuid()) ->> 'order_id')::uuid;
  perform pg_temp.act_as('manager.abdoun');
  perform pg_temp.push(o, 'Lemon with mint', 'served');  perform pg_temp.push(o, 'Hummus', 'ready');  perform pg_temp.push(o, 'Mansaf', 'preparing');
  -- A2: new guests on their phone. A waiter must check them first.
  perform pg_temp.act_as(null);
  k := guest_scan((select code from table_qr_codes where table_id = pg_temp.sid('table:abdoun:A2') and replaced_at is null)) ->> 'key';
  perform guest_send(k, jsonb_build_array(pg_temp.d('bayt', 'fattoush'), pg_temp.d('bayt', 'tawook', 1, '{side:Fries,"extras:Garlic sauce"}')), gen_random_uuid(), 'Sara');
  -- A3: two phones at one table, checked, everything new in the kitchen.
  k := guest_scan((select code from table_qr_codes where table_id = pg_temp.sid('table:abdoun:A3') and replaced_at is null)) ->> 'key';
  perform guest_send(k, jsonb_build_array(pg_temp.d('bayt', 'musakhan'), pg_temp.d('bayt', 'ayran')), gen_random_uuid(), 'Khaled');
  k2 := guest_scan((select code from table_qr_codes where table_id = pg_temp.sid('table:abdoun:A3') and replaced_at is null)) ->> 'key';
  perform guest_send(k2, jsonb_build_array(pg_temp.d('bayt', 'kebab', 1, '{side:Rice}', 'بدون بصل'), pg_temp.d('bayt', 'water', 2)), gen_random_uuid(), 'رنا');
  perform pg_temp.act_as('waiter.abdoun');
  select table_session_id into s from guest_sessions where key_hash = authz.scramble(k);
  perform confirm_table_guests(s);
  -- A4: finished eating, the bill is open with a discount.
  o := (place_staff_order(a, pg_temp.sid('table:abdoun:A4'), jsonb_build_array(pg_temp.d('bayt', 'mixed', 1, '{size:Regular,side:Rice}'), pg_temp.d('bayt', 'maqluba', 1, '{size:Regular}'), pg_temp.d('bayt', 'knafeh', 2)), gen_random_uuid()) ->> 'order_id')::uuid;
  perform pg_temp.act_as('manager.abdoun');
  perform pg_temp.push(o, null, 'served');
  bl := (make_table_bill((select table_session_id from orders where id = o)) ->> 'id')::uuid;
  perform give_bill_discount(bl, 'percent', 10, 'Regular guest');
  -- A5: the bill is partly paid. One wrong payment was undone.
  perform pg_temp.act_as('waiter.abdoun');
  o := (place_staff_order(a, pg_temp.sid('table:abdoun:A5'), jsonb_build_array(pg_temp.d('bayt', 'chops', 2, '{"side:Grilled vegetables"}'), pg_temp.d('bayt', 'moutabal'), pg_temp.d('bayt', 'tea', 3)), gen_random_uuid()) ->> 'order_id')::uuid;
  perform pg_temp.act_as('manager.abdoun');
  perform pg_temp.push(o, null, 'served');
  bl := (make_table_bill((select table_session_id from orders where id = o)) ->> 'id')::uuid;
  select authz.bill_total(b) into v_total from bills b where id = bl;
  perform pg_temp.act_as('cashier.abdoun');
  v_id := gen_random_uuid();
  perform take_payment(bl, '{"method": "card", "amount": 20}', v_total, v_id);
  perform undo_payment((select id from payments where submission_id = v_id), 'Typed the wrong amount');
  perform take_payment(bl, '{"method": "cash", "amount": 12, "cash_given": 20}', v_total, gen_random_uuid());
  -- A6: guests who ordered on their phone ask to pay by card, with a tip.
  perform pg_temp.act_as(null);
  k := guest_scan((select code from table_qr_codes where table_id = pg_temp.sid('table:abdoun:A6') and replaced_at is null)) ->> 'key';
  perform guest_send(k, jsonb_build_array(pg_temp.d('bayt', 'sayadieh'), pg_temp.d('bayt', 'tabbouleh'), pg_temp.d('bayt', 'lemon-mint')), gen_random_uuid(), 'محمد');
  select z.id, z.table_session_id into o, s from orders z join guest_sessions g on g.id = z.guest_session_id where g.key_hash = authz.scramble(k);
  perform pg_temp.act_as('manager.abdoun');
  perform confirm_table_guests(s);
  perform pg_temp.push(o, null, 'served');
  bl := (make_table_bill(s) ->> 'id')::uuid;
  perform pg_temp.act_as(null);
  perform guest_ask_to_pay(k, bl, 'card', null, null, 1);
  -- Irbid: one new order. Aqaba: one new order.
  perform pg_temp.act_as('waiter.irbid');
  perform place_staff_order(pg_temp.sid('branch:irbid'), pg_temp.sid('table:irbid:F1'), jsonb_build_array(pg_temp.d('bayt', 'mansaf', 3, '{size:Regular}'), pg_temp.d('bayt', 'water', 3)), gen_random_uuid());
  perform pg_temp.act_as('cashier.sahel');
  perform place_staff_order(pg_temp.sid('branch:aqaba'), pg_temp.sid('table:aqaba:S1'), jsonb_build_array(pg_temp.d('sahel', 'seabass', 2), pg_temp.d('sahel', 'fries')), gen_random_uuid());

  -- Coffee counter: one waits for payment, one is new, one cooking, one ready to collect.
  for x in select * from (values ('Lama', null, 'latte'), ('Faris', 'sent', 'cappuccino'), ('هبة', 'preparing', 'iced-latte'), ('Adam', 'ready', 'spanish')) as y (guest, step, drink) loop
    perform pg_temp.act_as('cashier.rainbow');
    o := (place_pager_order(r, pg_temp.sid('counter:rainbow'), jsonb_build_array(pg_temp.d('coffee', x.drink, 1, '{size:Large,"milk:Oat milk"}'), pg_temp.d('coffee', 'croissant')), gen_random_uuid(), x.guest) ->> 'order_id')::uuid;
    if x.step is not null then
      perform pay_pager_order(o, jsonb_build_object('method', 'card', 'amount', authz.pager_due(o)), authz.pager_due(o), gen_random_uuid());
    end if;
    if x.step in ('preparing', 'ready') then
      perform pg_temp.act_as('kitchen.rainbow');
      perform pg_temp.push(o, null, x.step);
    end if;
  end loop;

  -- Menu: one dish sold out, one hidden at a branch.
  perform pg_temp.act_as('kitchen.abdoun');
  perform set_sold_out(a, pg_temp.sid('dish:bayt:umm-ali'), null, true);
  perform pg_temp.act_as('manager.irbid');
  insert into branch_item_states (customer_id, brand_id, branch_id, product_id, hidden)
  values (pg_temp.sid('customer:qamar'), pg_temp.sid('brand:bayt'), pg_temp.sid('branch:irbid'), pg_temp.sid('dish:bayt:sayadieh'), true);
  -- Prices: one request is new, one needs the Owner after the Brand Manager, one was refused.
  perform request_branch_price(pg_temp.sid('branch:irbid'), pg_temp.sid('dish:bayt:mixed'), null, 9.750, null, 'Weekend offer for families');
  perform pg_temp.act_as('manager.abdoun');
  v_id := request_branch_price(a, pg_temp.sid('dish:bayt:chops'), null, 15.000, null, 'Lamb became much more expensive');
  o := request_branch_price(a, pg_temp.sid('dish:bayt:water'), null, 1.000, null, 'Bigger bottles');
  perform pg_temp.act_as('brand.bayt');
  perform decide_price_request(v_id, true, 'I agree, the supplier raised prices');
  perform decide_price_request(o, false, 'Water stays the same at every branch');
  -- An invitation nobody accepted yet.
  perform pg_temp.act_as('manager.abdoun');
  perform invite_staff('new.waiter@zen.test', 'waiter', pg_temp.sid('customer:qamar'), pg_temp.sid('brand:bayt'), a);

  -- Opening hours. Abdoun, Rainbow Street and Aqaba stay open day and night so you can test at any time.
  perform pg_temp.act_as('manager.irbid');
  perform set_opening_hours(pg_temp.sid('branch:irbid'), (select jsonb_agg(jsonb_build_object('weekday', d, 'opens_at', case when d = 5 then '13:30' else '11:00' end, 'closes_at', '23:30')) from generate_series(1, 7) d));
  perform save_special_day(pg_temp.sid('branch:irbid'), null, 'Yearly cleaning', 'التنظيف السنوي', (select today from facts) + 10, (select today from facts) + 10, true);
  perform pg_temp.act_as('manager.khalda');
  perform set_opening_hours(pg_temp.sid('branch:khalda'), (select jsonb_agg(jsonb_build_object('weekday', d, 'opens_at', '08:00', 'closes_at', '23:00')) from generate_series(1, 7) d));
  perform pause_qr_ordering(pg_temp.sid('branch:khalda'), null, 'The kitchen is very busy');
  -- The Owner gets a report every day.
  if not (select emails_live from timer_state) then
    perform pg_temp.act_as('owner');
    perform add_scheduled_report(pg_temp.sid('customer:qamar'), null, null, 'day');
  else
    delete from outgoing_emails where status = 'waiting' and customer_id = pg_temp.sid('customer:qamar');   -- these addresses do not exist
  end if;
  perform pg_temp.act_as(null);
  update customers set status = 'suspended' where id = pg_temp.sid('customer:zaman');
end $$;

commit;

-- -----------------------------------------------------------------------------
-- 11. Who can sign in. Write the password down: it is shown only now.
-- -----------------------------------------------------------------------------
select p.key || '@zen.test' as email, f.password, p.name_en as name, r.name_en as role, coalesce(b.name_en, br.name_en, c.name_en) as place
from pg_temp.person p cross join pg_temp.facts f join public.roles r on r.id = p.role_id
join public.customers c on c.id = pg_temp.sid('customer:' || p.customer)
left join public.brands br on br.id = pg_temp.sid('brand:' || p.brand) left join public.branches b on b.id = pg_temp.sid('branch:' || p.branch)
order by p.sort;
