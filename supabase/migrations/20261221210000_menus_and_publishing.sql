-- =============================================================================
-- Migration: menus and publishing (Phase 2, step 2)
-- =============================================================================
-- Adds:
--   menus          a brand's menus, e.g. "All day" or "Breakfast", with the
--                  days and hours each one is shown
--   menu_items     which catalogue products are on which menu, in order
--   menu_versions  one frozen copy per Publish (version 1, 2, 3...). Nobody
--                  can change or delete a version once it exists.
--   branch_menus   which version of each menu a branch is showing now
--
-- And one tool the app calls:
--   publish_menu(menu, branches to leave out, note)
--     Freezes the menu as it is now (names, prices, options) into a new
--     version and gives it to every active branch of the brand, except the
--     ones left out. Left-out branches keep the version they already had
--     (decision Q3). Writes one 'menu.published' entry to the audit log.
--
-- Spec: docs/phase-2/menus-and-prices-spec.md (section 4)
--
-- Why a frozen copy: editing the catalogue (even a brand price) changes
-- nothing for branches until someone publishes. And we can always show
-- exactly what a branch's menu said on any day, even years later.
--
-- Also enforces decision Q2: all active branches of one brand use the same
-- currency, and every published version records that currency.
--
-- Who may do what:
--   * See menus, versions and what branches show: 'menu.view' (same as the
--     catalogue: every role whose place covers the brand or sits inside it).
--   * Create and edit menus and their product lists: 'catalogue.manage'.
--   * Publish: 'menu.publish' (Owner, Administrator, that brand's Brand Manager).
--   * Versions and branch_menus can only be written by publish_menu().
--
-- NOT in this step: branch price overrides, price requests and approvals,
-- sold-out / hidden switches. They will be applied on top of the version a
-- branch shows.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Decision Q2: one currency per brand
-- -----------------------------------------------------------------------------
create function public.check_brand_single_currency()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.archived_at is null and exists (
       select 1 from public.branches b
       where b.brand_id = new.brand_id and b.id <> new.id
         and b.archived_at is null and b.currency <> new.currency) then
    raise exception 'All branches of a brand must use the same currency'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke execute on function public.check_brand_single_currency() from public, anon, authenticated;

create trigger branches_single_currency_per_brand
  before insert or update of currency, archived_at on public.branches
  for each row execute function public.check_brand_single_currency();

-- -----------------------------------------------------------------------------
-- 2. menus
-- -----------------------------------------------------------------------------
create table public.menus (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  name_en         text,
  name_ar         text,
  description_en  text,
  description_ar  text,
  -- Days the menu is shown: 1 = Monday ... 7 = Sunday (ISO). All days by default.
  active_days     smallint[] not null default '{1,2,3,4,5,6,7}',
  -- Hours the menu is shown, in the branch's own time zone. Both empty =
  -- all day. ends_at earlier than starts_at means it runs past midnight
  -- (e.g. 22:00 to 02:00).
  starts_at       time,
  ends_at         time,
  sort_order      int not null default 0,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,
  archived_at     timestamptz,

  constraint menus_name_required check (
    nullif(btrim(name_en), '') is not null or nullif(btrim(name_ar), '') is not null
  ),
  constraint menus_days_valid check (
    cardinality(active_days) between 1 and 7 and active_days <@ '{1,2,3,4,5,6,7}'::smallint[]
  ),
  constraint menus_hours_valid check (
    (starts_at is null and ends_at is null)
    or (starts_at is not null and ends_at is not null and starts_at <> ends_at)
  ),
  constraint menus_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint menus_id_brand_key unique (id, brand_id)
);

create index menus_brand_id_idx on public.menus (brand_id, sort_order);
create index menus_customer_id_idx on public.menus (customer_id);

comment on table public.menus is
  'A menu of one brand, e.g. All day or Breakfast: a list of catalogue products shown on certain days and hours.';

-- -----------------------------------------------------------------------------
-- 3. menu_items: which products are on which menu
-- -----------------------------------------------------------------------------
-- Sections on the menu come from the products' categories (in the
-- categories' order). sort_order orders products inside a section.
create table public.menu_items (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  menu_id      uuid not null,
  product_id   uuid not null,
  sort_order   int not null default 0,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint menu_items_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint menu_items_menu_same_brand_fkey
    foreign key (menu_id, brand_id) references public.menus (id, brand_id) on delete restrict,
  constraint menu_items_product_same_brand_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint menu_items_once unique (menu_id, product_id)
);

create index menu_items_product_id_idx on public.menu_items (product_id);
create index menu_items_customer_id_idx on public.menu_items (customer_id);

comment on table public.menu_items is
  'Puts a catalogue product on a menu. Can be removed (audited); the product itself stays in the catalogue.';

-- -----------------------------------------------------------------------------
-- 4. menu_versions: one frozen copy per Publish
-- -----------------------------------------------------------------------------
create table public.menu_versions (
  id                   uuid primary key default gen_random_uuid(),
  customer_id          uuid not null references public.customers (id) on delete restrict,
  brand_id             uuid not null,
  menu_id              uuid not null,
  version_no           int not null check (version_no >= 1),
  currency             char(3) not null check (currency ~ '^[A-Z]{3}$'),
  -- The whole menu as published: menu details, sections, products with
  -- prices, option groups and options. See publish_menu() for the shape.
  content              jsonb not null,
  product_count        int not null check (product_count >= 1),
  note                 text check (note is null or length(note) <= 500),
  excluded_branch_ids  uuid[] not null default '{}',
  published_by         uuid references auth.users (id) on delete set null,
  published_at         timestamptz not null default now(),

  constraint menu_versions_brand_same_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint menu_versions_menu_same_brand_fkey
    foreign key (menu_id, brand_id) references public.menus (id, brand_id) on delete restrict,
  constraint menu_versions_number_once unique (menu_id, version_no),
  constraint menu_versions_id_menu_key unique (id, menu_id)
);

create index menu_versions_customer_id_idx on public.menu_versions (customer_id);

comment on table public.menu_versions is
  'A frozen copy of a menu made at each Publish. Never changed or deleted, so any day''s menu can be shown again exactly.';

create function authz.menu_versions_are_frozen()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'A published menu version cannot be changed or deleted'
    using errcode = 'insufficient_privilege';
end;
$$;

revoke all on function authz.menu_versions_are_frozen() from public, anon;

create trigger menu_versions_no_update_or_delete
  before update or delete on public.menu_versions
  for each row execute function authz.menu_versions_are_frozen();
create trigger menu_versions_no_truncate
  before truncate on public.menu_versions
  for each statement execute function authz.menu_versions_are_frozen();

-- -----------------------------------------------------------------------------
-- 5. branch_menus: which version each branch is showing
-- -----------------------------------------------------------------------------
create table public.branch_menus (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  menu_id          uuid not null,
  menu_version_id  uuid not null,
  updated_at       timestamptz not null default now(),
  updated_by       uuid references auth.users (id) on delete set null,

  constraint branch_menus_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint branch_menus_menu_same_brand_fkey
    foreign key (menu_id, brand_id) references public.menus (id, brand_id) on delete restrict,
  -- The version must be a version of this same menu.
  constraint branch_menus_version_of_menu_fkey
    foreign key (menu_version_id, menu_id) references public.menu_versions (id, menu_id) on delete restrict,
  constraint branch_menus_once unique (branch_id, menu_id)
);

create index branch_menus_menu_id_idx on public.branch_menus (menu_id);
create index branch_menus_customer_id_idx on public.branch_menus (customer_id);

comment on table public.branch_menus is
  'Which published version of each menu a branch shows now. Written only by publish_menu(); its history is in menu_versions and the audit log.';

-- -----------------------------------------------------------------------------
-- 6. Standard triggers
-- -----------------------------------------------------------------------------
create trigger menus_set_updated_at before update on public.menus
  for each row execute function public.set_updated_at();
create trigger menu_items_set_updated_at before update on public.menu_items
  for each row execute function public.set_updated_at();
create trigger menus_lock_customer before update of customer_id on public.menus
  for each row execute function public.prevent_customer_id_change();
create trigger menu_items_lock_customer before update of customer_id on public.menu_items
  for each row execute function public.prevent_customer_id_change();

-- -----------------------------------------------------------------------------
-- 7. Audit log: names for the new tables
-- -----------------------------------------------------------------------------
-- Same function as step 1, plus 'menu' and 'menu_item', and a general rule
-- for later tables (plural table name -> singular).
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
              when 'menus'                 then 'menu'
              when 'menu_items'            then 'menu_item'
              -- Later tables: plural table name -> singular ('approval_rules' -> 'approval_rule').
              else regexp_replace(tg_table_name, 's$', '')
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

create trigger menus_audit after insert or update on public.menus
  for each row execute function authz.audit_row_change();
create trigger menu_items_audit after insert or update or delete on public.menu_items
  for each row execute function authz.audit_row_change();
-- menu_versions and branch_menus are not watched row by row: publish_menu()
-- writes one clear 'menu.published' entry instead.

-- -----------------------------------------------------------------------------
-- 8. publish_menu(): the only way to make a version and give it to branches
-- -----------------------------------------------------------------------------
-- Runs with elevated rights (the app cannot write versions or branch_menus
-- directly), so it starts by checking the caller.
--
-- Error codes the app can show:
--   42501 not allowed      22023 invalid input      P0002 not found
--   23514 broken rule (empty menu, impossible option group, mixed currencies)
--
-- Shape of menu_versions.content:
--   { "menu":     { id, name_en, name_ar, description_en, description_ar,
--                   active_days, starts_at, ends_at },
--     "sections": [ { category_id, name_en, name_ar, description_en, description_ar,
--                     "items": [ { product_id, name_en, name_ar, description_en,
--                                  description_ar, photo_path, price, calories,
--                                  prep_minutes, dietary_tags, sku,
--                                  "option_groups": [ { option_group_id, name_en, name_ar,
--                                                       min_choices, max_choices,
--                                                       "options": [ { option_id, name_en,
--                                                                      name_ar, price,
--                                                                      is_default } ] } ] } ] } ] }
-- Archived categories, products, option groups and options are left out.
create function public.publish_menu(
  p_menu_id              uuid,
  p_excluded_branch_ids  uuid[] default '{}',
  p_note                 text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me          uuid := authz.require_login();
  m           public.menus%rowtype;
  v_excluded  uuid[] := coalesce(p_excluded_branch_ids, '{}');
  v_note      text := nullif(btrim(coalesce(p_note, '')), '');
  v_currency  text;
  v_count     int;
  v_bad       text;
  v_no        int;
  v_content   jsonb;
  v_id        uuid;
  v_branches  uuid[];
begin
  -- Lock the menu so two people publishing at once get versions 1 and 2,
  -- not two versions with the same number.
  select * into m from public.menus where id = p_menu_id for update;
  if not found then
    raise exception 'Menu not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('menu.publish', m.customer_id, m.brand_id, null) then
    raise exception 'You are not allowed to publish this menu' using errcode = 'insufficient_privilege';
  end if;
  if m.archived_at is not null or authz.place_is_archived(m.customer_id, m.brand_id, null) then
    raise exception 'This menu or its brand is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_note is not null and length(v_note) > 500 then
    raise exception 'The note can be at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from unnest(v_excluded) x
             where not exists (select 1 from public.branches b
                               where b.id = x and b.brand_id = m.brand_id)) then
    raise exception 'Only branches of this brand can be left out' using errcode = 'invalid_parameter_value';
  end if;

  -- Decision Q2: one currency for the brand's active branches.
  select min(b.currency), count(distinct b.currency) into v_currency, v_count
  from public.branches b where b.brand_id = m.brand_id and b.archived_at is null;
  if v_count > 1 then
    raise exception 'This brand''s branches use different currencies' using errcode = 'check_violation';
  end if;
  if v_currency is null then
    select c.default_currency into v_currency from public.customers c where c.id = m.customer_id;
  end if;

  -- Something to publish?
  select count(*) into v_count
  from public.menu_items mi join public.products p on p.id = mi.product_id
  where mi.menu_id = m.id and p.archived_at is null;
  if v_count = 0 then
    raise exception 'Add at least one active product before publishing' using errcode = 'check_violation';
  end if;

  -- Every choice a guest must make has to be possible: a group that needs
  -- N picks must have at least N active options.
  select coalesce(g.name_en, g.name_ar) into v_bad
  from public.menu_items mi
  join public.products p on p.id = mi.product_id and p.archived_at is null
  join public.product_option_groups pog on pog.product_id = p.id
  join public.option_groups g on g.id = pog.option_group_id and g.archived_at is null
  where mi.menu_id = m.id
    and g.min_choices > (select count(*) from public.options o
                         where o.option_group_id = g.id and o.archived_at is null)
  limit 1;
  if v_bad is not null then
    raise exception 'Option group "%" needs more active options than it has', v_bad
      using errcode = 'check_violation';
  end if;

  -- Freeze the menu.
  select jsonb_build_object(
    'menu', jsonb_build_object(
      'id', m.id, 'name_en', m.name_en, 'name_ar', m.name_ar,
      'description_en', m.description_en, 'description_ar', m.description_ar,
      'active_days', to_jsonb(m.active_days), 'starts_at', m.starts_at, 'ends_at', m.ends_at),
    'sections', coalesce(jsonb_agg(jsonb_build_object(
        'category_id', c.id, 'name_en', c.name_en, 'name_ar', c.name_ar,
        'description_en', c.description_en, 'description_ar', c.description_ar,
        'items', items.list)
      order by c.sort_order, c.created_at, c.id), '[]'::jsonb))
  into v_content
  from public.menu_categories c
  cross join lateral (
    select jsonb_agg(jsonb_build_object(
             'product_id', p.id, 'name_en', p.name_en, 'name_ar', p.name_ar,
             'description_en', p.description_en, 'description_ar', p.description_ar,
             'photo_path', p.photo_path, 'price', p.price, 'calories', p.calories,
             'prep_minutes', p.prep_minutes, 'dietary_tags', to_jsonb(p.dietary_tags), 'sku', p.sku,
             'option_groups', groups.list)
           order by mi.sort_order, p.sort_order, p.created_at, p.id) as list
    from public.menu_items mi
    join public.products p on p.id = mi.product_id
    cross join lateral (
      select coalesce(jsonb_agg(jsonb_build_object(
               'option_group_id', g.id, 'name_en', g.name_en, 'name_ar', g.name_ar,
               'min_choices', g.min_choices, 'max_choices', g.max_choices,
               'options', (select coalesce(jsonb_agg(jsonb_build_object(
                             'option_id', o.id, 'name_en', o.name_en, 'name_ar', o.name_ar,
                             'price', o.price, 'is_default', o.is_default)
                           order by o.sort_order, o.created_at, o.id), '[]'::jsonb)
                           from public.options o
                           where o.option_group_id = g.id and o.archived_at is null))
             order by pog.sort_order, g.created_at, g.id), '[]'::jsonb) as list
      from public.product_option_groups pog
      join public.option_groups g on g.id = pog.option_group_id
      where pog.product_id = p.id and g.archived_at is null
    ) groups
    where mi.menu_id = m.id and p.category_id = c.id and p.archived_at is null
  ) items
  where c.brand_id = m.brand_id and c.archived_at is null and items.list is not null;

  select coalesce(max(v.version_no), 0) + 1 into v_no
  from public.menu_versions v where v.menu_id = m.id;

  insert into public.menu_versions
    (customer_id, brand_id, menu_id, version_no, currency, content, product_count,
     note, excluded_branch_ids, published_by)
  values
    (m.customer_id, m.brand_id, m.id, v_no, v_currency, v_content, v_count,
     v_note, v_excluded, me)
  returning id into v_id;

  -- Give the new version to every active branch that was not left out.
  -- Left-out branches keep what they had (decision Q3).
  with given as (
    insert into public.branch_menus (customer_id, brand_id, branch_id, menu_id, menu_version_id, updated_by)
    select m.customer_id, m.brand_id, b.id, m.id, v_id, me
    from public.branches b
    where b.brand_id = m.brand_id and b.archived_at is null and not (b.id = any (v_excluded))
    on conflict (branch_id, menu_id) do update
      set menu_version_id = excluded.menu_version_id,
          updated_at      = now(),
          updated_by      = excluded.updated_by
    returning branch_id
  )
  select coalesce(array_agg(branch_id order by branch_id), '{}') into v_branches from given;

  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (
    me, 'menu.published', m.customer_id, m.brand_id, null, 'menu_versions', v_id::text, null,
    jsonb_build_object(
      'menu_id', m.id, 'version_no', v_no, 'products', v_count, 'currency', v_currency,
      'note', v_note, 'branches_updated', to_jsonb(v_branches),
      'branches_excluded', to_jsonb(v_excluded)));

  return v_id;
end;
$$;

revoke all on function public.publish_menu(uuid, uuid[], text) from public, anon;
grant execute on function public.publish_menu(uuid, uuid[], text) to authenticated;

-- -----------------------------------------------------------------------------
-- 9. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.menus         enable row level security;
alter table public.menu_items    enable row level security;
alter table public.menu_versions enable row level security;
alter table public.branch_menus  enable row level security;

revoke all on table public.menus, public.menu_items, public.menu_versions, public.branch_menus
  from anon, authenticated;

grant select on table public.menus, public.menu_items, public.menu_versions, public.branch_menus
  to authenticated;

grant insert (customer_id, brand_id, name_en, name_ar, description_en, description_ar,
              active_days, starts_at, ends_at, sort_order)
  on public.menus to authenticated;
grant update (name_en, name_ar, description_en, description_ar,
              active_days, starts_at, ends_at, sort_order, archived_at)
  on public.menus to authenticated;

grant insert (customer_id, brand_id, menu_id, product_id, sort_order)
  on public.menu_items to authenticated;
grant update (sort_order) on public.menu_items to authenticated;
grant delete on public.menu_items to authenticated;

-- menu_versions and branch_menus: read only. publish_menu() writes them.

create policy menus_select on public.menus
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy menus_insert on public.menus
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy menus_update on public.menus
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy menu_items_select on public.menu_items
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy menu_items_insert on public.menu_items
  for insert to authenticated
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy menu_items_update on public.menu_items
  for update to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null))
  with check (authz.has_permission('catalogue.manage', customer_id, brand_id, null));
create policy menu_items_delete on public.menu_items
  for delete to authenticated
  using (authz.has_permission('catalogue.manage', customer_id, brand_id, null));

create policy menu_versions_select on public.menu_versions
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy branch_menus_select on public.branch_menus
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
