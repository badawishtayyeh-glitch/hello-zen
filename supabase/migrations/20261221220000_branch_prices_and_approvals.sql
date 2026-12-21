-- =============================================================================
-- Migration: branch prices and approvals (Phase 2, step 3)
-- =============================================================================
-- Adds:
--   branch_item_states      sold-out and hidden switches per branch
--   price_requests          a Branch Manager's request for a branch price
--   branch_price_overrides  approved branch prices (only made by an approval)
--   approval_rules          the Owner's settings (the threshold rule)
--   approval_rule_managers  Administrators the Owner lets change those settings
--   approval_delegations    approval power lent to someone for up to 30 days
--
-- Tools the app calls (each re-checks the caller):
--   request_branch_price(branch, product or option, new price or NULL to go
--                        back to the brand price, start date, reason)
--   cancel_price_request(request)          the requester withdraws it
--   decide_price_request(request, approve?, note, on behalf of)
--
-- Spec: docs/phase-2/menus-and-prices-spec.md (sections 5 and 6)
--
-- Rules (with the owner's decisions):
--   * Branch Managers request; Brand Managers (own brand), Administrators and
--     Owners approve (Q5). Group Managers only view.
--   * Branch prices can be asked for products AND options (Q4).
--   * Nobody approves their own request, even with several roles.
--   * One open request per item per branch. Requests nobody decides expire
--     after 14 days.
--   * Threshold rule: exists, OFF by default (Q6). When on, a change bigger
--     than the set percent also needs an Owner or Administrator after the
--     Brand Manager. If an Owner or Administrator approves first, that is
--     enough.
--   * Only the Owner changes approval rules, unless the Owner lets a named
--     Administrator do it (Phase 1 Q2 "unless delegated").
--   * Delegation: up to 30 days (Q8), to someone who already works at that
--     brand or above, ends by itself (checked by time, no background job),
--     and decisions under it record both names.
--   * Sold out / hidden: Branch Manager and above (Q7). Hidden is for
--     products only.
--   * An approved branch price never changes the brand price or any other
--     branch. Prices are before service and tax (Q1), at most 3 decimals.
--   * Everything is written to the audit log.
-- =============================================================================

-- Lets branch tables point at (option, brand) together.
alter table public.options add constraint options_id_brand_key unique (id, brand_id);

-- -----------------------------------------------------------------------------
-- 1. Helpers
-- -----------------------------------------------------------------------------

-- Same question as has_permission(), but about ANOTHER person (used for
-- "on behalf of" decisions under a delegation). Customer, brand and branch
-- roles only; respects blocked logins, start/end dates and suspension.
create function authz.user_has_permission(
  p_user_id     uuid,
  p_permission  text,
  p_customer_id uuid,
  p_brand_id    uuid,
  p_branch_id   uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.assignments a
    join public.user_profiles u on u.id = a.user_id and not u.is_blocked
    join public.role_permissions rp on rp.role_id = a.role_id and rp.permission_id = p_permission
    where a.user_id = p_user_id
      and a.scope_level <> 'platform'
      and a.starts_at <= now()
      and (a.ends_at is null or a.ends_at > now())
      and a.customer_id = p_customer_id
      and (a.brand_id  is null or a.brand_id  = p_brand_id)
      and (a.branch_id is null or a.branch_id = p_branch_id)
      and (p_permission like '%.view'
           or not exists (select 1 from public.customers c
                          where c.id = p_customer_id and c.status = 'suspended'))
  );
$$;

-- "Today" in the branch's own time zone (a branch in Amman changes date at
-- Amman midnight, not at UTC midnight).
create function authz.branch_today(p_branch_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (now() at time zone b.time_zone)::date from public.branches b where b.id = p_branch_id;
$$;

-- -----------------------------------------------------------------------------
-- 2. branch_item_states: sold out / hidden per branch (decision Q7)
-- -----------------------------------------------------------------------------
create table public.branch_item_states (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  product_id   uuid,
  option_id    uuid,
  sold_out     boolean not null default false,
  hidden       boolean not null default false,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  updated_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint branch_item_states_one_item check ((product_id is null) <> (option_id is null)),
  -- Branches hide products, not single options.
  constraint branch_item_states_hide_products_only check (option_id is null or not hidden),
  constraint branch_item_states_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint branch_item_states_product_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint branch_item_states_option_fkey
    foreign key (option_id, brand_id) references public.options (id, brand_id) on delete restrict,
  constraint branch_item_states_once unique nulls not distinct (branch_id, product_id, option_id)
);

create index branch_item_states_customer_id_idx on public.branch_item_states (customer_id);

comment on table public.branch_item_states is
  'Sold-out and hidden switches for one product or option at one branch. Takes effect at once, no publishing.';

create function public.stamp_updated_by()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_by := auth.uid();
  return new;
end;
$$;

revoke execute on function public.stamp_updated_by() from public, anon, authenticated;

create trigger branch_item_states_set_updated_at before update on public.branch_item_states
  for each row execute function public.set_updated_at();
create trigger branch_item_states_stamp_updated_by before update on public.branch_item_states
  for each row execute function public.stamp_updated_by();

-- -----------------------------------------------------------------------------
-- 3. approval_rules, approval_rule_managers
-- -----------------------------------------------------------------------------
create table public.approval_rules (
  id                  uuid primary key default gen_random_uuid(),
  customer_id         uuid not null unique references public.customers (id) on delete restrict,
  -- Decision Q6: the threshold rule exists and is OFF until the Owner turns it on.
  threshold_enabled   boolean not null default false,
  threshold_percent   numeric(5,2) not null default 20
                        check (threshold_percent > 0 and threshold_percent <= 100),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid default auth.uid() references auth.users (id) on delete set null,
  updated_by          uuid default auth.uid() references auth.users (id) on delete set null
);

comment on table public.approval_rules is
  'One row of approval settings per customer. No row = defaults (threshold rule off).';

create trigger approval_rules_set_updated_at before update on public.approval_rules
  for each row execute function public.set_updated_at();
create trigger approval_rules_stamp_updated_by before update on public.approval_rules
  for each row execute function public.stamp_updated_by();
create trigger approval_rules_lock_customer before update of customer_id on public.approval_rules
  for each row execute function public.prevent_customer_id_change();

create table public.approval_rule_managers (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  user_id      uuid not null references public.user_profiles (id) on delete restrict,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  ended_at     timestamptz
);

create unique index approval_rule_managers_one_open
  on public.approval_rule_managers (customer_id, user_id) where ended_at is null;

comment on table public.approval_rule_managers is
  'Administrators the Owner allows to change approval rules. Ended, never deleted.';

create trigger approval_rule_managers_set_updated_at before update on public.approval_rule_managers
  for each row execute function public.set_updated_at();

-- Only an active Administrator of that customer can be given this right.
create function authz.check_rule_manager()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    if new.customer_id <> old.customer_id or new.user_id <> old.user_id
       or (old.ended_at is not null and new.ended_at is distinct from old.ended_at) then
      raise exception 'Only ending this right is allowed' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if not exists (select 1 from public.assignments a
                 where a.user_id = new.user_id and a.customer_id = new.customer_id
                   and a.role_id = 'customer_admin'
                   and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())) then
    raise exception 'Only an active Administrator of this customer can be given this right'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke all on function authz.check_rule_manager() from public, anon;

create trigger approval_rule_managers_check
  before insert or update on public.approval_rule_managers
  for each row execute function authz.check_rule_manager();

-- May the current user change this customer's approval rules?
create function authz.can_manage_approval_rules(p_customer_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select authz.has_permission('approval_rules.manage', p_customer_id, null, null)
      or (exists (select 1 from public.approval_rule_managers m
                  where m.customer_id = p_customer_id and m.user_id = auth.uid() and m.ended_at is null)
          and authz.user_has_permission(auth.uid(), 'customer.edit', p_customer_id, null, null)
          and exists (select 1 from authz.my_active_assignments() a
                      where a.customer_id = p_customer_id and a.role_id = 'customer_admin'));
$$;

-- -----------------------------------------------------------------------------
-- 4. approval_delegations (decision Q8: at most 30 days)
-- -----------------------------------------------------------------------------
create table public.approval_delegations (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  -- NULL = every brand of the customer (only for Owners/Administrators).
  brand_id        uuid,
  from_user_id    uuid not null references public.user_profiles (id) on delete restrict,
  to_user_id      uuid not null references public.user_profiles (id) on delete restrict,
  starts_at       timestamptz not null default now(),
  ends_at         timestamptz not null,
  reason          text check (reason is null or length(reason) <= 500),
  ended_early_at  timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,

  constraint approval_delegations_brand_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint approval_delegations_not_self check (from_user_id <> to_user_id),
  constraint approval_delegations_max_30_days check (
    ends_at > starts_at and ends_at <= starts_at + interval '30 days'
  )
);

create index approval_delegations_to_user_idx on public.approval_delegations (to_user_id);
create index approval_delegations_customer_id_idx on public.approval_delegations (customer_id);

comment on table public.approval_delegations is
  'Approval power lent from one person to another for at most 30 days. Counts only between starts_at and ends_at, unless ended early.';

create trigger approval_delegations_set_updated_at before update on public.approval_delegations
  for each row execute function public.set_updated_at();

-- The receiver must already work at that brand or above; once made, only
-- "end early" can change.
create function authz.check_delegation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    if (to_jsonb(new) - 'ended_early_at' - 'updated_at') <> (to_jsonb(old) - 'ended_early_at' - 'updated_at')
       or old.ended_early_at is not null then
      raise exception 'A delegation can only be ended early' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if not exists (select 1 from public.assignments a
                 join public.user_profiles u on u.id = a.user_id and not u.is_blocked
                 where a.user_id = new.to_user_id and a.customer_id = new.customer_id
                   and a.scope_level in ('customer', 'brand')
                   and (a.brand_id is null or a.brand_id = new.brand_id)
                   and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())) then
    raise exception 'You can only delegate to someone who already works at this brand or above'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke all on function authz.check_delegation() from public, anon;

create trigger approval_delegations_check
  before insert or update on public.approval_delegations
  for each row execute function authz.check_delegation();

-- Is there a delegation, valid right now, from p_from to the current user,
-- covering this brand?
create function authz.delegation_active(p_from uuid, p_customer_id uuid, p_brand_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.approval_delegations d
    where d.from_user_id = p_from and d.to_user_id = auth.uid()
      and d.customer_id = p_customer_id
      and (d.brand_id is null or d.brand_id = p_brand_id)
      and d.starts_at <= now() and d.ends_at > now()
      and d.ended_early_at is null)
    -- The stand-in must still work at that brand or above today.
    and exists (
    select 1 from authz.my_active_assignments() a
    where a.customer_id = p_customer_id and a.scope_level in ('customer', 'brand')
      and (a.brand_id is null or a.brand_id = p_brand_id));
$$;

-- -----------------------------------------------------------------------------
-- 5. price_requests
-- -----------------------------------------------------------------------------
create table public.price_requests (
  id                      uuid primary key default gen_random_uuid(),
  customer_id             uuid not null references public.customers (id) on delete restrict,
  brand_id                uuid not null,
  branch_id               uuid not null,
  product_id              uuid,
  option_id               uuid,
  brand_price             numeric not null check (public.is_valid_money(brand_price)),
  current_price           numeric not null check (public.is_valid_money(current_price)),
  -- NULL = go back to the brand price (end the branch price).
  requested_price         numeric check (requested_price is null or public.is_valid_money(requested_price)),
  change_percent          numeric(7,2) not null,
  starts_on               date not null,
  reason                  text not null check (length(btrim(reason)) between 1 and 500),
  status                  text not null default 'pending'
                            check (status in ('pending', 'awaiting_final', 'approved',
                                              'rejected', 'cancelled', 'expired')),
  expires_at              timestamptz not null default now() + interval '14 days',
  requested_by            uuid not null references auth.users (id) on delete restrict,
  -- First approval (Brand Manager) when the threshold rule asks for a second one.
  first_approved_by       uuid references auth.users (id) on delete set null,
  first_on_behalf_of      uuid references auth.users (id) on delete set null,
  first_approved_at       timestamptz,
  -- Final decision.
  decided_by              uuid references auth.users (id) on delete set null,
  decided_on_behalf_of    uuid references auth.users (id) on delete set null,
  decided_at              timestamptz,
  decision_note           text check (decision_note is null or length(decision_note) <= 500),
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),

  constraint price_requests_one_item check ((product_id is null) <> (option_id is null)),
  constraint price_requests_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint price_requests_product_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint price_requests_option_fkey
    foreign key (option_id, brand_id) references public.options (id, brand_id) on delete restrict
);

-- One open request per item per branch.
create unique index price_requests_one_open
  on public.price_requests (branch_id, product_id, option_id) nulls not distinct
  where status in ('pending', 'awaiting_final');
create index price_requests_customer_status_idx on public.price_requests (customer_id, status);

comment on table public.price_requests is
  'A Branch Manager''s request for a branch price (or to go back to the brand price). Written only by the request/cancel/decide tools.';

create trigger price_requests_set_updated_at before update on public.price_requests
  for each row execute function public.set_updated_at();

-- -----------------------------------------------------------------------------
-- 6. branch_price_overrides
-- -----------------------------------------------------------------------------
create table public.branch_price_overrides (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  product_id        uuid,
  option_id         uuid,
  price             numeric not null check (public.is_valid_money(price)),
  starts_on         date not null,
  ends_on           date,          -- first day it no longer applies; NULL = open
  price_request_id  uuid not null references public.price_requests (id) on delete restrict,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),

  constraint branch_price_overrides_one_item check ((product_id is null) <> (option_id is null)),
  constraint branch_price_overrides_dates check (ends_on is null or ends_on >= starts_on),
  constraint branch_price_overrides_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint branch_price_overrides_product_fkey
    foreign key (product_id, brand_id) references public.products (id, brand_id) on delete restrict,
  constraint branch_price_overrides_option_fkey
    foreign key (option_id, brand_id) references public.options (id, brand_id) on delete restrict
);

create index branch_price_overrides_item_idx
  on public.branch_price_overrides (branch_id, product_id, option_id, starts_on);
create index branch_price_overrides_customer_id_idx on public.branch_price_overrides (customer_id);

comment on table public.branch_price_overrides is
  'An approved price for one product or option at one branch, from starts_on until the day before ends_on. Never changes the brand price.';

create trigger branch_price_overrides_set_updated_at before update on public.branch_price_overrides
  for each row execute function public.set_updated_at();

-- The approved branch price for one item on one day, or NULL when the branch
-- uses the brand price. Exactly one of product / option is given.
create function public.branch_override_price(
  p_branch_id  uuid,
  p_product_id uuid,
  p_option_id  uuid,
  p_on         date
)
returns numeric
language sql
stable
security invoker
set search_path = ''
as $$
  select o.price
  from public.branch_price_overrides o
  where o.branch_id = p_branch_id
    and o.product_id is not distinct from p_product_id
    and o.option_id  is not distinct from p_option_id
    and o.starts_on <= p_on
    and (o.ends_on is null or o.ends_on > p_on)
  order by o.starts_on desc, o.created_at desc
  limit 1;
$$;

comment on function public.branch_override_price(uuid, uuid, uuid, date) is
  'Approved branch price for a product or option on a date, or NULL (= brand price). Uses the caller''s access rules.';

-- -----------------------------------------------------------------------------
-- 7. The price tools
-- -----------------------------------------------------------------------------
-- Error codes the app can show:
--   42501 not allowed      22023 invalid input      P0002 not found
--   23505 already an open request for this item

-- Ask for a branch price (or, with p_new_price NULL, to go back to the brand price).
create function public.request_branch_price(
  p_branch_id   uuid,
  p_product_id  uuid,
  p_option_id   uuid,
  p_new_price   numeric,
  p_starts_on   date,
  p_reason      text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me         uuid := authz.require_login();
  b          public.branches%rowtype;
  v_today    date;
  v_starts   date;
  v_brand    numeric;
  v_current  numeric;
  v_target   numeric;
  v_pct      numeric;
  v_id       uuid;
begin
  select * into b from public.branches where id = p_branch_id;
  if not found then
    raise exception 'Branch not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('price.request', b.customer_id, b.brand_id, b.id) then
    raise exception 'You are not allowed to request prices for this branch' using errcode = 'insufficient_privilege';
  end if;
  if authz.place_is_archived(b.customer_id, b.brand_id, b.id) then
    raise exception 'This branch is archived' using errcode = 'invalid_parameter_value';
  end if;
  if (p_product_id is null) = (p_option_id is null) then
    raise exception 'Choose one product or one option' using errcode = 'invalid_parameter_value';
  end if;

  if p_product_id is not null then
    select price into v_brand from public.products
    where id = p_product_id and brand_id = b.brand_id and archived_at is null;
  else
    select price into v_brand from public.options
    where id = p_option_id and brand_id = b.brand_id and archived_at is null;
  end if;
  if v_brand is null then
    raise exception 'This item is not an active item of this brand' using errcode = 'invalid_parameter_value';
  end if;

  if nullif(btrim(coalesce(p_reason, '')), '') is null or length(btrim(p_reason)) > 500 then
    raise exception 'Please give a reason (up to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;

  v_today  := authz.branch_today(b.id);
  v_starts := coalesce(p_starts_on, v_today);
  if v_starts < v_today or v_starts > v_today + 365 then
    raise exception 'The start date must be from today up to one year ahead' using errcode = 'invalid_parameter_value';
  end if;

  v_current := coalesce(public.branch_override_price(b.id, p_product_id, p_option_id, v_today), v_brand);
  if p_new_price is null then
    if not exists (select 1 from public.branch_price_overrides o
                   where o.branch_id = b.id
                     and o.product_id is not distinct from p_product_id
                     and o.option_id  is not distinct from p_option_id
                     and (o.ends_on is null or o.ends_on > v_starts)) then
      raise exception 'This branch already uses the brand price' using errcode = 'invalid_parameter_value';
    end if;
    v_target := v_brand;
  else
    if not public.is_valid_money(p_new_price) then
      raise exception 'Prices are from 0 with at most 3 decimals' using errcode = 'invalid_parameter_value';
    end if;
    if p_new_price = v_current then
      raise exception 'The new price is the same as the current price' using errcode = 'invalid_parameter_value';
    end if;
    v_target := p_new_price;
  end if;
  v_pct := case when v_current = 0 then 100 else round((v_target - v_current) / v_current * 100, 2) end;
  v_pct := greatest(least(v_pct, 99999.99), -99999.99);

  -- Requests nobody decided in 14 days expire.
  update public.price_requests set status = 'expired'
  where branch_id = b.id and status in ('pending', 'awaiting_final') and expires_at <= now()
    and product_id is not distinct from p_product_id and option_id is not distinct from p_option_id;

  if exists (select 1 from public.price_requests r
             where r.branch_id = b.id and r.status in ('pending', 'awaiting_final')
               and r.product_id is not distinct from p_product_id
               and r.option_id  is not distinct from p_option_id) then
    raise exception 'There is already an open request for this item at this branch' using errcode = 'unique_violation';
  end if;

  insert into public.price_requests
    (customer_id, brand_id, branch_id, product_id, option_id, brand_price, current_price,
     requested_price, change_percent, starts_on, reason, requested_by)
  values
    (b.customer_id, b.brand_id, b.id, p_product_id, p_option_id, v_brand, v_current,
     p_new_price, v_pct, v_starts, btrim(p_reason), me)
  returning id into v_id;
  return v_id;
end;
$$;

-- The requester withdraws an open request.
create function public.cancel_price_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
  r   public.price_requests%rowtype;
begin
  select * into r from public.price_requests where id = p_request_id for update;
  if not found then
    raise exception 'Request not found' using errcode = 'no_data_found';
  end if;
  if r.requested_by <> me then
    raise exception 'Only the person who asked can cancel this request' using errcode = 'insufficient_privilege';
  end if;
  if r.status not in ('pending', 'awaiting_final') then
    raise exception 'This request is already closed' using errcode = 'invalid_parameter_value';
  end if;
  update public.price_requests set status = 'cancelled', decided_by = me, decided_at = now()
  where id = r.id;
end;
$$;

-- Approve or reject. p_on_behalf_of: the person whose approval power was lent
-- to the caller (a delegation); NULL when deciding with your own power.
create function public.decide_price_request(
  p_request_id    uuid,
  p_approve       boolean,
  p_note          text default null,
  p_on_behalf_of  uuid default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me          uuid := authz.require_login();
  actor       uuid := coalesce(p_on_behalf_of, me);  -- whose approval power is used
  r           public.price_requests%rowtype;
  v_note      text := nullif(btrim(coalesce(p_note, '')), '');
  v_top       boolean;   -- actor approves at customer level (Owner / Administrator)
  v_rule      public.approval_rules%rowtype;
  v_needs_top boolean;
  v_today     date;
  v_start     date;
begin
  select * into r from public.price_requests where id = p_request_id for update;
  if not found then
    raise exception 'Request not found' using errcode = 'no_data_found';
  end if;

  -- Whose power, and is it real?
  if p_on_behalf_of is not null and p_on_behalf_of <> me then
    if not authz.delegation_active(p_on_behalf_of, r.customer_id, r.brand_id) then
      raise exception 'You have no active delegation from this person for this brand'
        using errcode = 'insufficient_privilege';
    end if;
    if not authz.user_has_permission(actor, 'price.approve', r.customer_id, r.brand_id, null) then
      raise exception 'The person you act for cannot approve this request' using errcode = 'insufficient_privilege';
    end if;
    v_top := authz.user_has_permission(actor, 'price.approve', r.customer_id, null, null);
  else
    actor := me;
    if not authz.has_permission('price.approve', r.customer_id, r.brand_id, null) then
      raise exception 'You are not allowed to decide this request' using errcode = 'insufficient_privilege';
    end if;
    v_top := authz.has_permission('price.approve', r.customer_id, null, null);
  end if;

  -- Independent approval: never your own request, not even on behalf of
  -- someone, and not on behalf of the requester.
  if r.requested_by in (me, actor) then
    raise exception 'Nobody can approve their own request' using errcode = 'insufficient_privilege';
  end if;

  -- (The error undoes any change, so the row keeps its status; the app shows
  -- an open request past expires_at as expired, and a new request for the
  -- same item marks it 'expired'.)
  if r.status in ('pending', 'awaiting_final') and r.expires_at <= now() then
    raise exception 'This request has expired; the branch can send it again' using errcode = 'invalid_parameter_value';
  end if;
  if r.status not in ('pending', 'awaiting_final') then
    raise exception 'This request is already closed' using errcode = 'invalid_parameter_value';
  end if;
  if r.status = 'awaiting_final' then
    if not v_top then
      raise exception 'This request needs an Owner or Administrator' using errcode = 'insufficient_privilege';
    end if;
    if actor = r.first_approved_by or me = r.first_approved_by then
      raise exception 'The second approval must come from a different person' using errcode = 'insufficient_privilege';
    end if;
  end if;
  if v_note is not null and length(v_note) > 500 then
    raise exception 'The note can be at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;

  -- Reject
  if not p_approve then
    if v_note is null then
      raise exception 'Please say why you reject this request' using errcode = 'invalid_parameter_value';
    end if;
    update public.price_requests
      set status = 'rejected', decided_by = me,
          decided_on_behalf_of = case when actor <> me then actor end,
          decided_at = now(), decision_note = v_note
    where id = r.id;
    return 'rejected';
  end if;

  -- Approve: does the threshold rule ask for a second, higher approval?
  select * into v_rule from public.approval_rules where customer_id = r.customer_id;
  v_needs_top := coalesce(v_rule.threshold_enabled, false)
                 and abs(r.change_percent) > v_rule.threshold_percent;
  if r.status = 'pending' and v_needs_top and not v_top then
    update public.price_requests
      set status = 'awaiting_final', first_approved_by = me,
          first_on_behalf_of = case when actor <> me then actor end,
          first_approved_at = now(), decision_note = v_note
    where id = r.id;
    return 'awaiting_final';
  end if;

  -- Final approval: the branch price starts on the requested day (or today,
  -- if that day has passed). Older branch prices for this item end that day.
  v_today := authz.branch_today(r.branch_id);
  v_start := greatest(r.starts_on, v_today);

  update public.branch_price_overrides o
    set ends_on = greatest(o.starts_on, v_start)
  where o.branch_id = r.branch_id
    and o.product_id is not distinct from r.product_id
    and o.option_id  is not distinct from r.option_id
    and (o.ends_on is null or o.ends_on > v_start);

  if r.requested_price is not null then
    insert into public.branch_price_overrides
      (customer_id, brand_id, branch_id, product_id, option_id, price, starts_on, price_request_id)
    values
      (r.customer_id, r.brand_id, r.branch_id, r.product_id, r.option_id, r.requested_price, v_start, r.id);
  end if;

  update public.price_requests
    set status = 'approved', decided_by = me,
        decided_on_behalf_of = case when actor <> me then actor end,
        decided_at = now(), decision_note = coalesce(v_note, decision_note)
  where id = r.id;
  return 'approved';
end;
$$;

revoke all on function
  authz.user_has_permission(uuid, text, uuid, uuid, uuid),
  authz.branch_today(uuid),
  authz.delegation_active(uuid, uuid, uuid),
  authz.can_manage_approval_rules(uuid)
  from public, anon;
grant execute on function authz.can_manage_approval_rules(uuid) to authenticated;

revoke all on function
  public.request_branch_price(uuid, uuid, uuid, numeric, date, text),
  public.cancel_price_request(uuid),
  public.decide_price_request(uuid, boolean, text, uuid)
  from public, anon;
grant execute on function
  public.request_branch_price(uuid, uuid, uuid, numeric, date, text),
  public.cancel_price_request(uuid),
  public.decide_price_request(uuid, boolean, text, uuid)
  to authenticated;
revoke all on function public.branch_override_price(uuid, uuid, uuid, date) from public, anon;
grant execute on function public.branch_override_price(uuid, uuid, uuid, date) to authenticated;

-- Who may see a price request: approvers of that brand, people who may
-- request at that branch, the requester, and anyone holding a delegation for
-- that brand right now.
create function authz.can_see_price_request(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid, p_requested_by uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_requested_by = auth.uid()
      or authz.has_permission('price.approve', p_customer_id, p_brand_id, null)
      or authz.has_permission('price.request', p_customer_id, p_brand_id, p_branch_id)
      or authz.has_permission('menu.view', p_customer_id, null, null)   -- customer-level viewers
      or exists (select 1 from public.approval_delegations d
                 where d.to_user_id = auth.uid() and d.customer_id = p_customer_id
                   and (d.brand_id is null or d.brand_id = p_brand_id)
                   and d.starts_at <= now() and d.ends_at > now() and d.ended_early_at is null);
$$;

revoke all on function authz.can_see_price_request(uuid, uuid, uuid, uuid) from public, anon;
grant execute on function authz.can_see_price_request(uuid, uuid, uuid, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 8. Audit log
-- -----------------------------------------------------------------------------
-- The step-2 audit function already names these tables ('price_request',
-- 'branch_price_override', 'approval_rule', ...). A status change on a
-- request is recorded as 'price_request.status_changed' with the old and new
-- status and who decided.
create trigger branch_item_states_audit after insert or update on public.branch_item_states
  for each row execute function authz.audit_row_change();
create trigger approval_rules_audit after insert or update on public.approval_rules
  for each row execute function authz.audit_row_change();
create trigger approval_rule_managers_audit after insert or update on public.approval_rule_managers
  for each row execute function authz.audit_row_change();
create trigger approval_delegations_audit after insert or update on public.approval_delegations
  for each row execute function authz.audit_row_change();
create trigger price_requests_audit after insert or update on public.price_requests
  for each row execute function authz.audit_row_change();
create trigger branch_price_overrides_audit after insert or update on public.branch_price_overrides
  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 9. Row Level Security and what the app may touch
-- -----------------------------------------------------------------------------
alter table public.branch_item_states     enable row level security;
alter table public.approval_rules         enable row level security;
alter table public.approval_rule_managers enable row level security;
alter table public.approval_delegations   enable row level security;
alter table public.price_requests         enable row level security;
alter table public.branch_price_overrides enable row level security;

revoke all on table public.branch_item_states, public.approval_rules, public.approval_rule_managers,
                    public.approval_delegations, public.price_requests, public.branch_price_overrides
  from anon, authenticated;

grant select on table public.branch_item_states, public.approval_rules, public.approval_rule_managers,
                      public.approval_delegations, public.price_requests, public.branch_price_overrides
  to authenticated;

-- Sold out / hidden: written directly, checked by the rules below.
grant insert (customer_id, brand_id, branch_id, product_id, option_id, sold_out, hidden)
  on public.branch_item_states to authenticated;
grant update (sold_out, hidden) on public.branch_item_states to authenticated;

create policy branch_item_states_select on public.branch_item_states
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
create policy branch_item_states_insert on public.branch_item_states
  for insert to authenticated
  with check (authz.has_permission('branch_menu.manage', customer_id, brand_id, branch_id));
create policy branch_item_states_update on public.branch_item_states
  for update to authenticated
  using (authz.has_permission('branch_menu.manage', customer_id, brand_id, branch_id))
  with check (authz.has_permission('branch_menu.manage', customer_id, brand_id, branch_id));

-- Approval rules: anyone in the customer can read them; Owner (or a named
-- Administrator) changes them.
grant insert (customer_id, threshold_enabled, threshold_percent) on public.approval_rules to authenticated;
grant update (threshold_enabled, threshold_percent) on public.approval_rules to authenticated;

create policy approval_rules_select on public.approval_rules
  for select to authenticated using (authz.can_view(customer_id, null, null));
create policy approval_rules_insert on public.approval_rules
  for insert to authenticated with check (authz.can_manage_approval_rules(customer_id));
create policy approval_rules_update on public.approval_rules
  for update to authenticated
  using (authz.can_manage_approval_rules(customer_id))
  with check (authz.can_manage_approval_rules(customer_id));

-- Who may change approval rules: only the Owner names or removes them.
grant insert (customer_id, user_id) on public.approval_rule_managers to authenticated;
grant update (ended_at) on public.approval_rule_managers to authenticated;

create policy approval_rule_managers_select on public.approval_rule_managers
  for select to authenticated
  using (user_id = (select auth.uid()) or authz.has_permission('staff.view', customer_id, null, null));
create policy approval_rule_managers_insert on public.approval_rule_managers
  for insert to authenticated
  with check (authz.has_permission('approval_rules.manage', customer_id, null, null));
create policy approval_rule_managers_update on public.approval_rule_managers
  for update to authenticated
  using (authz.has_permission('approval_rules.manage', customer_id, null, null))
  with check (authz.has_permission('approval_rules.manage', customer_id, null, null));

-- Delegations: you lend only your own power, at a place where you have it.
grant insert (customer_id, brand_id, from_user_id, to_user_id, starts_at, ends_at, reason)
  on public.approval_delegations to authenticated;
grant update (ended_early_at) on public.approval_delegations to authenticated;

create policy approval_delegations_select on public.approval_delegations
  for select to authenticated
  using (from_user_id = (select auth.uid()) or to_user_id = (select auth.uid())
         or authz.has_permission('price.approve', customer_id, null, null));
create policy approval_delegations_insert on public.approval_delegations
  for insert to authenticated
  with check (from_user_id = (select auth.uid())
              and authz.has_permission('price.approve', customer_id, brand_id, null));
create policy approval_delegations_update on public.approval_delegations
  for update to authenticated
  using (from_user_id = (select auth.uid())
         or authz.has_permission('price.approve', customer_id, null, null))
  with check (from_user_id = (select auth.uid())
              or authz.has_permission('price.approve', customer_id, null, null));

-- Requests and branch prices: read only; the tools above write them.
create policy price_requests_select on public.price_requests
  for select to authenticated
  using (authz.can_see_price_request(customer_id, brand_id, branch_id, requested_by));
create policy branch_price_overrides_select on public.branch_price_overrides
  for select to authenticated using (authz.can_view_menu(customer_id, brand_id));
