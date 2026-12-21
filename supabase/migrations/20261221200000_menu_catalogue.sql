-- =============================================================================
-- Migration: the menu catalogue (Phase 2, step 1)
-- =============================================================================
-- Adds each brand's product catalogue:
--
--   menu_categories        groups such as Starters or Hot Drinks
--   products               one dish or drink, with its brand price
--   option_groups          a choice such as "Size" (pick 1) or "Extras" (0-3)
--   options                one answer inside a group, with its extra price
--   product_option_groups  "this product offers this choice"
--
-- And the six Phase 2 permissions, linked to the existing roles, so the next
-- steps (menus, publishing, branch prices, approvals) only add tables.
--
-- Spec: docs/phase-2/menus-and-prices-spec.md
--
-- NOT in this step (later PRs):
--   * Menus, publishing and menu versions.
--   * Branch price overrides, price requests, approval rules, delegation.
--   * Sold-out / hidden switches per branch.
--   * Photo uploads. products.photo_path is ready; the storage bucket and its
--     access rules come with the catalogue screens.
--
-- Who may do what (spec section 7):
--   * See the catalogue ('menu.view'): every role of that customer whose place
--     covers the brand or sits inside it (so branch staff see their own
--     brand's catalogue, not other brands'). Platform Support Admins only
--     while the customer's support window is open.
--   * Change it ('catalogue.manage'): Owner, Administrator, and the Brand
--     Manager of that brand. Platform Super Admin as always.
--   * A suspended customer is read-only (Phase 1 rule, inside has_permission).
--
-- Data rules enforced by the database itself:
--   1. Everything in a catalogue belongs to ONE brand and its customer: a
--      product cannot use another brand's category or option group.
--   2. Money has at most 3 decimal places (Jordanian dinar: 1,000 fils) and
--      is never negative. 4.7505 is refused rather than silently rounded.
--   3. Every name needs at least one language (English or Arabic).
--   4. An option group's limits make sense: max >= 1 and min <= max.
--   5. Dietary tags come from a fixed list.
--   6. A category cannot be archived while it still has active products, and
--      an active product cannot be put in an archived category.
--   7. A product's internal code (SKU), when given, is unique in its brand.
--   8. Rows are archived (archived_at), not deleted. Only the product/option
--      group links can be removed, and that is recorded in the audit log.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Phase 2 permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('menu.view',          'See the catalogue, menus and prices within your scope'),
  ('catalogue.manage',   'Create and edit categories, products, options and brand prices'),
  ('menu.publish',       'Publish a menu version and choose which branches get it'),
  ('price.request',      'Ask for a branch price override'),
  ('price.approve',      'Approve or reject branch price requests'),
  ('branch_menu.manage', 'Mark items sold out or hidden at a branch');

insert into public.role_permissions (role_id, permission_id)
select r.role_id, r.permission_id
from (values
  -- Platform Super Admin gets every permission (same rule as Phase 1).
  ('platform_super_admin',       'menu.view'),
  ('platform_super_admin',       'catalogue.manage'),
  ('platform_super_admin',       'menu.publish'),
  ('platform_super_admin',       'price.request'),
  ('platform_super_admin',       'price.approve'),
  ('platform_super_admin',       'branch_menu.manage'),
  ('platform_support_admin',     'menu.view'),

  ('customer_owner',             'menu.view'),
  ('customer_owner',             'catalogue.manage'),
  ('customer_owner',             'menu.publish'),
  ('customer_owner',             'price.approve'),
  ('customer_owner',             'branch_menu.manage'),

  ('customer_admin',             'menu.view'),
  ('customer_admin',             'catalogue.manage'),
  ('customer_admin',             'menu.publish'),
  ('customer_admin',             'price.approve'),
  ('customer_admin',             'branch_menu.manage'),

  -- Decision Q5: Group Managers stay view-only for menus and prices.
  ('customer_group_manager',     'menu.view'),
  ('customer_authorized_person', 'menu.view'),

  ('brand_manager',              'menu.view'),
  ('brand_manager',              'catalogue.manage'),
  ('brand_manager',              'menu.publish'),
  ('brand_manager',              'price.approve'),
  ('brand_manager',              'branch_menu.manage'),

  ('brand_supervisor',           'menu.view'),

  -- Decision Q7: sold-out switches are Branch Manager and above in Phase 2.
  ('branch_manager',             'menu.view'),
  ('branch_manager',             'price.request'),
  ('branch_manager',             'branch_menu.manage'),

  ('cashier',                    'menu.view'),
  ('waiter',                     'menu.view'),
  ('kitchen_staff',              'menu.view')
) as r (role_id, permission_id);

-- -----------------------------------------------------------------------------
-- 2. Who may see a brand's catalogue
-- -----------------------------------------------------------------------------
-- has_permission() only looks DOWN from an assignment (an Owner covers every
-- brand). A Branch Manager's assignment sits BELOW the brand, so it does not
-- reach the brand itself. For viewing the catalogue we also accept any
-- assignment inside the brand whose role has 'menu.view'.
create function authz.can_view_menu(p_customer_id uuid, p_brand_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select authz.has_permission('menu.view', p_customer_id, p_brand_id, null)
      or exists (
           select 1
           from authz.my_active_assignments() a
           join public.role_permissions rp
             on rp.role_id = a.role_id and rp.permission_id = 'menu.view'
           where a.customer_id = p_customer_id
             and a.brand_id = p_brand_id);
$$;

comment on function authz.can_view_menu(uuid, uuid) is
  'True when the current user may see this brand''s catalogue and menus (menu.view on the brand or on one of its branches).';

revoke all on function authz.can_view_menu(uuid, uuid) from public, anon;
grant execute on function authz.can_view_menu(uuid, uuid) to authenticated;

-- Lets catalogue tables point at (brand, customer) together. The unique key
-- brands_id_customer_key from Phase 1 already exists, so nothing to add.

-- Money rule 2 as one reusable check.
create function public.is_valid_money(amount numeric)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select amount >= 0 and amount < 1000000 and scale(amount) <= 3;
$$;

comment on function public.is_valid_money(numeric) is
  'True for an amount from 0 to 999999.999 with at most 3 decimal places (JOD fils).';

-- -----------------------------------------------------------------------------
-- 3. menu_categories
-- -----------------------------------------------------------------------------
create table public.menu_categories (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  name_en         text,
  name_ar         text,
  description_en  text,
  description_ar  text,
  sort_order      int not null default 0,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at     timestamptz,

  constraint menu_categories_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint menu_categories_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  -- Lets products point at (category, brand) together, see rule 1.
  constraint menu_categories_id_brand_key unique (id, brand_id)
);

create index menu_categories_brand_id_idx on public.menu_categories (brand_id, sort_order);
create index menu_categories_customer_id_idx on public.menu_categories (customer_id);

comment on table public.menu_categories is
  'A group of products in a brand''s catalogue, e.g. Starters. Decides where a product shows on menus.';

-- -----------------------------------------------------------------------------
-- 4. products
-- -----------------------------------------------------------------------------
create table public.products (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  category_id     uuid not null,
  name_en         text,
  name_ar         text,
  description_en  text,
  description_ar  text,
  -- Path of the product photo in Supabase Storage (bucket arrives later).
  photo_path      text check (photo_path is null or length(photo_path) <= 500),
  -- The brand price, BEFORE service charge and sales tax (decision Q1), in the
  -- brand's currency (decision Q2). Goes live for branches at the next publish.
  price           numeric not null check (public.is_valid_money(price)),
  calories        int check (calories is null or calories between 0 and 10000),
  prep_minutes    int check (prep_minutes is null or prep_minutes between 0 and 600),
  dietary_tags    text[] not null default '{}' check (dietary_tags <@ array[
                    'vegetarian', 'vegan', 'spicy', 'contains_nuts', 'contains_gluten',
                    'contains_dairy', 'contains_eggs', 'contains_seafood']::text[]),
  sku             text check (sku is null or (length(btrim(sku)) between 1 and 64)),
  sort_order      int not null default 0,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at     timestamptz,

  constraint products_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint products_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  -- Rule 1: the category must be in the same brand.
  constraint products_category_same_brand_fkey
    foreign key (category_id, brand_id) references public.menu_categories (id, brand_id) on delete restrict,
  -- Rule 7.
  constraint products_sku_unique_in_brand unique (brand_id, sku),
  constraint products_id_brand_key unique (id, brand_id)
);

create index products_brand_id_idx on public.products (brand_id);
create index products_category_id_idx on public.products (category_id, sort_order);
create index products_customer_id_idx on public.products (customer_id);

comment on table public.products is
  'One product in a brand''s catalogue. Entered once, reused on any of the brand''s menus. Archived, never deleted.';
comment on column public.products.price is
  'Brand price before service charge and sales tax, max 3 decimals. Branch overrides never change it.';

-- -----------------------------------------------------------------------------
-- 5. option_groups and options
-- -----------------------------------------------------------------------------
create table public.option_groups (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  name_en         text,
  name_ar         text,
  min_choices     int not null default 0,
  max_choices     int not null default 1,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at     timestamptz,

  constraint option_groups_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  -- Rule 4. "Size" = min 1, max 1. "Extras" = min 0, max 3.
  constraint option_groups_choices_valid check (
    min_choices >= 0 and max_choices >= 1 and max_choices <= 50 and min_choices <= max_choices
  ),
  constraint option_groups_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint option_groups_id_brand_key unique (id, brand_id)
);

create index option_groups_brand_id_idx on public.option_groups (brand_id);
create index option_groups_customer_id_idx on public.option_groups (customer_id);

comment on table public.option_groups is
  'A choice offered with products, e.g. Size (pick exactly 1) or Extras (pick up to 3). Shared by many products of one brand.';

create table public.options (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  option_group_id  uuid not null,
  name_en          text,
  name_ar          text,
  -- Extra price on top of the product, before service and tax. Can be 0.
  price            numeric not null default 0 check (public.is_valid_money(price)),
  is_default       boolean not null default false,
  sort_order       int not null default 0,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at      timestamptz,

  constraint options_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint options_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint options_group_same_brand_fkey
    foreign key (option_group_id, brand_id) references public.option_groups (id, brand_id) on delete restrict
);

create index options_group_id_idx on public.options (option_group_id, sort_order);
create index options_customer_id_idx on public.options (customer_id);

comment on table public.options is
  'One answer inside an option group, e.g. Large (+1.500) or Extra cheese (+0.500).';

-- -----------------------------------------------------------------------------
-- 6. product_option_groups: which choices a product offers
-- -----------------------------------------------------------------------------
create table public.product_option_groups (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  product_id       uuid not null,
  option_group_id  uuid not null,
  sort_order       int not null default 0,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid default auth.uid() references auth.users (id) on delete set null,

  constraint product_option_groups_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  -- Rule 1: product and option group must both be in this brand.
  constraint product_option_groups_product_same_brand_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint product_option_groups_group_same_brand_fkey
    foreign key (option_group_id, brand_id) references public.option_groups (id, brand_id) on delete restrict,
  constraint product_option_groups_once unique (product_id, option_group_id)
);

create index product_option_groups_group_idx on public.product_option_groups (option_group_id);
create index product_option_groups_customer_id_idx on public.product_option_groups (customer_id);

comment on table public.product_option_groups is
  'Links a product to an option group it offers, in display order. The only catalogue rows that can be removed (audited).';

-- -----------------------------------------------------------------------------
-- 7. Standard triggers: updated_at and locked customer_id
-- -----------------------------------------------------------------------------
create trigger menu_categories_set_updated_at before update on public.menu_categories
  for each row execute function public.set_updated_at();
create trigger products_set_updated_at before update on public.products
  for each row execute function public.set_updated_at();
create trigger option_groups_set_updated_at before update on public.option_groups
  for each row execute function public.set_updated_at();
create trigger options_set_updated_at before update on public.options
  for each row execute function public.set_updated_at();
create trigger product_option_groups_set_updated_at before update on public.product_option_groups
  for each row execute function public.set_updated_at();

create trigger menu_categories_lock_customer before update of customer_id on public.menu_categories
  for each row execute function public.prevent_customer_id_change();
create trigger products_lock_customer before update of customer_id on public.products
  for each row execute function public.prevent_customer_id_change();
create trigger option_groups_lock_customer before update of customer_id on public.option_groups
  for each row execute function public.prevent_customer_id_change();
create trigger options_lock_customer before update of customer_id on public.options
  for each row execute function public.prevent_customer_id_change();
create trigger product_option_groups_lock_customer before update of customer_id on public.product_option_groups
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- 8. Rule 6: archived categories hold no active products
-- -----------------------------------------------------------------------------
create function public.check_category_archiving()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_table_name = 'menu_categories' then
    if new.archived_at is not null and old.archived_at is null
       and exists (select 1 from public.products p
                   where p.category_id = new.id and p.archived_at is null) then
      raise exception 'Move or archive this category''s products before archiving it'
        using errcode = 'check_violation';
    end if;
  else  -- products
    if new.archived_at is null
       and exists (select 1 from public.menu_categories c
                   where c.id = new.category_id and c.archived_at is not null) then
      raise exception 'An active product cannot be in an archived category'
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;

revoke execute on function public.check_category_archiving() from public, anon, authenticated;

create trigger menu_categories_check_archiving
  before update of archived_at on public.menu_categories
  for each row execute function public.check_category_archiving();
create trigger products_check_category
  before insert or update of category_id, archived_at on public.products
  for each row execute function public.check_category_archiving();

-- -----------------------------------------------------------------------------
-- 9. Audit log: record every catalogue change (spec section 8)
-- -----------------------------------------------------------------------------
-- Same function as Phase 1, with three additions:
--   * names for the new tables (e.g. 'product.created'),
--   * 'price_changed' when a price is part of the change,
--   * removals (DELETE) are recorded as '<thing>.removed' with the old values.
create or replace function authz.audit_row_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  o       jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  n       jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  r       jsonb;   -- the row that says where the change happened
  entity  text;
  verb    text;
  k       text;
  o_diff  jsonb := '{}';
  n_diff  jsonb := '{}';
begin
  r := coalesce(n, o);
  entity := case tg_table_name
              when 'customers'             then 'customer'
              when 'legal_entities'        then 'legal_entity'
              when 'brands'                then 'brand'
              when 'branches'              then 'branch'
              when 'assignments'           then 'assignment'
              when 'invitations'           then 'invitation'
              when 'user_profiles'         then 'user'
              when 'menu_categories'       then 'menu_category'
              when 'products'              then 'product'
              when 'option_groups'         then 'option_group'
              when 'options'               then 'option'
              when 'product_option_groups' then 'product_option_group'
              else tg_table_name
            end;

  if tg_op = 'INSERT' then
    verb := case entity when 'assignment' then 'granted' else 'created' end;
    n_diff := n - 'updated_at';
    o_diff := null;
  elsif tg_op = 'DELETE' then
    verb := 'removed';
    o_diff := o - 'updated_at';
    n_diff := null;
  else
    -- Keep only the fields that actually changed.
    for k in select jsonb_object_keys(n) loop
      if k <> 'updated_at' and (o -> k) is distinct from (n -> k) then
        o_diff := o_diff || jsonb_build_object(k, o -> k);
        n_diff := n_diff || jsonb_build_object(k, n -> k);
      end if;
    end loop;
    if n_diff = '{}' then
      return null;   -- nothing worth recording
    end if;

    verb := case
      when n_diff ? 'archived_at'  and n ->> 'archived_at'  is not null then 'archived'
      when n_diff ? 'archived_at'                                       then 'unarchived'
      when n_diff ? 'ends_at'      and n ->> 'ends_at'      is not null then 'ended'
      when n_diff ? 'is_blocked'   and (n ->> 'is_blocked')::boolean    then 'blocked'
      when n_diff ? 'is_blocked'                                        then 'unblocked'
      when n_diff ? 'accepted_at'  and n ->> 'accepted_at'  is not null then 'accepted'
      when n_diff ? 'cancelled_at' and n ->> 'cancelled_at' is not null then 'cancelled'
      when n_diff ? 'status'                                            then 'status_changed'
      when n_diff ? 'support_access_until'                              then 'support_window_changed'
      when n_diff ? 'price'                                             then 'price_changed'
      else 'updated'
    end;
  end if;

  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (
    auth.uid(),
    entity || '.' || verb,
    case when tg_table_name = 'customers' then (r ->> 'id')::uuid else (r ->> 'customer_id')::uuid end,
    case when tg_table_name = 'brands'    then (r ->> 'id')::uuid else (r ->> 'brand_id')::uuid end,
    case when tg_table_name = 'branches'  then (r ->> 'id')::uuid else (r ->> 'branch_id')::uuid end,
    tg_table_name,
    r ->> 'id',
    o_diff,
    n_diff
  );
  return null;
end;
$$;

revoke all on function authz.audit_row_change() from public, anon;

create trigger menu_categories_audit after insert or update on public.menu_categories
  for each row execute function authz.audit_row_change();
create trigger products_audit after insert or update on public.products
  for each row execute function authz.audit_row_change();
create trigger option_groups_audit after insert or update on public.option_groups
  for each row execute function authz.audit_row_change();
create trigger options_audit after insert or update on public.options
  for each row execute function authz.audit_row_change();
create trigger product_option_groups_audit after insert or update or delete on public.product_option_groups
  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 10. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.menu_categories       enable row level security;
alter table public.products              enable row level security;
alter table public.option_groups         enable row level security;
alter table public.options               enable row level security;
alter table public.product_option_groups enable row level security;

revoke all on table public.menu_categories, public.products, public.option_groups,
                    public.options, public.product_option_groups
  from anon, authenticated;

grant select on table public.menu_categories, public.products, public.option_groups,
                      public.options, public.product_option_groups
  to authenticated;

-- customer_id and brand_id are set once on creation and never changed;
-- id, created_by and the time stamps are never set from the app.
grant insert (customer_id, brand_id, name_en, name_ar, description_en, description_ar, sort_order)
  on public.menu_categories to authenticated;
grant update (name_en, name_ar, description_en, description_ar, sort_order, archived_at)
  on public.menu_categories to authenticated;

grant insert (customer_id, brand_id, category_id, name_en, name_ar, description_en, description_ar,
              photo_path, price, calories, prep_minutes, dietary_tags, sku, sort_order)
  on public.products to authenticated;
grant update (category_id, name_en, name_ar, description_en, description_ar,
              photo_path, price, calories, prep_minutes, dietary_tags, sku, sort_order, archived_at)
  on public.products to authenticated;

grant insert (customer_id, brand_id, name_en, name_ar, min_choices, max_choices)
  on public.option_groups to authenticated;
grant update (name_en, name_ar, min_choices, max_choices, archived_at)
  on public.option_groups to authenticated;

grant insert (customer_id, brand_id, option_group_id, name_en, name_ar, price, is_default, sort_order)
  on public.options to authenticated;
grant update (name_en, name_ar, price, is_default, sort_order, archived_at)
  on public.options to authenticated;

grant insert (customer_id, brand_id, product_id, option_group_id, sort_order)
  on public.product_option_groups to authenticated;
grant update (sort_order) on public.product_option_groups to authenticated;
grant delete on public.product_option_groups to authenticated;

-- One set of rules per table: see with menu.view, change with catalogue.manage.
create policy menu_categories_select on public.menu_categories
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy menu_categories_insert on public.menu_categories
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy menu_categories_update on public.menu_categories
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy products_select on public.products
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy products_insert on public.products
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy products_update on public.products
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy option_groups_select on public.option_groups
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy option_groups_insert on public.option_groups
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy option_groups_update on public.option_groups
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy options_select on public.options
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy options_insert on public.options
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy options_update on public.options
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy product_option_groups_select on public.product_option_groups
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy product_option_groups_insert on public.product_option_groups
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy product_option_groups_update on public.product_option_groups
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy product_option_groups_delete on public.product_option_groups
  for delete to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
