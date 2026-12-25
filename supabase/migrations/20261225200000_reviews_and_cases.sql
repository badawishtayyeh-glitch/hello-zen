-- =============================================================================
-- Migration: reviews and cases (Phase 6, step 1)
-- =============================================================================
--   reviews             a guest's stars, topics and comment for one visit
--   review_cases        a low rating that a manager should put right
--   review_case_notes   what was done about it
--   review_settings     per brand: which stars open a case
--   review_links        per branch: public review pages, such as Google
--   review_delegations  the review work of a brand, handed to a Brand Manager
--
-- Spec: docs/phase-6/management-and-customer-experience-spec.md
--
-- What a guest can call (no login; the phone's key or the code on a receipt):
--   guest_review_page(key, code)    may this visit be reviewed, or was it?
--   guest_give_review(key, code, stars, topics, comment, language)
--   guest_leave_phone(key, code, phone)   "please call me", after a low rating
--
-- Rules enforced by the database itself:
--   1. Only a paid bill can be reviewed, for 7 days: once per phone that was
--      there before the bill was paid, and once with the code on its receipt.
--      A Pager order can be reviewed once it is collected.
--   2. Nobody can change or delete a review, not even the Owner.
--   3. No review gating: guest_review_page() gives every guest the same public
--      links, whatever the stars.
--   4. A low rating opens exactly one case, in the same moment.
--   5. A phone number is kept only when the guest asks for a call. It is
--      hidden, and then deleted, 90 days after its case is closed.
--   6. Reviews are read only through the functions below, so the database
--      always checks the branch, and records when Hello-Zen staff look.
--
-- NOT in this step: telling people about cases with the bell and emails, and
-- the timer (step 3). Until then the screen marks a case that nobody took in
-- 24 hours, and old phone numbers are deleted when a review comes in or a case
-- is closed.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Permissions
-- -----------------------------------------------------------------------------
insert into public.permissions (id, description_en) values
  ('reviews.view',           'See guests'' reviews within your scope'),
  ('review_cases.manage',    'Take, note and close cases of low ratings'),
  ('review_settings.manage', 'Choose which ratings open a case, and the public review pages'),
  ('reviews.hand_over',      'Hand the review work of a brand to its Brand Manager');

insert into public.role_permissions (role_id, permission_id)
select r, 'reviews.view'
from unnest(array['platform_super_admin', 'customer_owner', 'customer_admin', 'customer_group_manager',
                  'customer_authorized_person', 'brand_manager', 'brand_supervisor', 'branch_manager']) as r;
insert into public.role_permissions (role_id, permission_id)
select r, p
from unnest(array['customer_owner', 'customer_admin', 'customer_authorized_person']) as r
cross join unnest(array['review_cases.manage', 'review_settings.manage', 'reviews.hand_over']) as p;
insert into public.role_permissions (role_id, permission_id) values ('branch_manager', 'review_cases.manage');

-- -----------------------------------------------------------------------------
-- 2. Tables
-- -----------------------------------------------------------------------------
-- Printed as a QR code on the receipt. Random, so it cannot be guessed.
alter table public.bills
  add column review_code text not null unique default replace(gen_random_uuid()::text, '-', '');

create table public.reviews (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  bill_id           uuid not null,
  guest_session_id  uuid unique,            -- empty = with the code on the receipt
  stars             int not null check (stars between 1 and 5),
  topics            text[] not null default '{}'
                      check (topics <@ array['food', 'service', 'speed', 'cleanliness', 'value']),
  comment           text check (length(btrim(comment)) between 1 and 1000),
  language          text not null check (language in ('en', 'ar')),   -- of the page
  created_at        timestamptz not null default now(),

  constraint reviews_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint reviews_guest_fkey
    foreign key (guest_session_id, branch_id) references public.guest_sessions (id, branch_id) on delete restrict,
  constraint reviews_id_place_key unique (id, branch_id, brand_id, customer_id)
);
create unique index reviews_one_per_receipt on public.reviews (bill_id) where guest_session_id is null;
create index reviews_bill_idx on public.reviews (bill_id);
create index reviews_branch_idx on public.reviews (branch_id, created_at desc);
create index reviews_customer_idx on public.reviews (customer_id, created_at desc);
comment on table public.reviews is 'What a guest thought of one visit. Never changed or deleted.';

create table public.review_cases (
  id                uuid primary key default gen_random_uuid(),
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  review_id         uuid not null unique,
  status            text not null default 'open' check (status in ('open', 'taken', 'closed')),
  taken_at          timestamptz,
  taken_by          uuid references auth.users (id) on delete set null,
  closed_at         timestamptz,
  closed_by         uuid references auth.users (id) on delete set null,
  contact_phone     text check (contact_phone ~ '^\+?[0-9]{7,15}$'),
  contact_given_at  timestamptz,            -- stays when the number is deleted
  created_at        timestamptz not null default now(),

  constraint review_cases_review_fkey
    foreign key (review_id, branch_id, brand_id, customer_id)
    references public.reviews (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint review_cases_times_fit check ((status = 'open') = (taken_at is null) and (status = 'closed') = (closed_at is not null)),
  constraint review_cases_contact_asked check (contact_phone is null or contact_given_at is not null),
  constraint review_cases_id_place_key unique (id, branch_id, brand_id, customer_id)
);
create index review_cases_open_idx on public.review_cases (branch_id, created_at) where status <> 'closed';
create index review_cases_customer_id_idx on public.review_cases (customer_id);
create index review_cases_contact_idx on public.review_cases (closed_at) where contact_phone is not null;
comment on table public.review_cases is 'A low rating that a manager should put right.';

create table public.review_case_notes (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  case_id      uuid not null,
  is_outcome   boolean not null default false,   -- what was done, written when closing
  note         text not null check (length(btrim(note)) between 1 and 1000),
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint review_case_notes_case_fkey
    foreign key (case_id, branch_id, brand_id, customer_id)
    references public.review_cases (id, branch_id, brand_id, customer_id) on delete restrict
);
create unique index review_case_notes_one_outcome on public.review_case_notes (case_id) where is_outcome;
create index review_case_notes_case_idx on public.review_case_notes (case_id, created_at);
create index review_case_notes_customer_id_idx on public.review_case_notes (customer_id);

create table public.review_settings (
  brand_id          uuid primary key,
  customer_id       uuid not null references public.customers (id) on delete restrict,
  case_up_to_stars  int not null default 2 check (case_up_to_stars in (2, 3)),
  updated_at        timestamptz not null default now(),
  updated_by        uuid references auth.users (id) on delete set null,

  constraint review_settings_brand_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict
);
create index review_settings_customer_id_idx on public.review_settings (customer_id);
comment on table public.review_settings is 'Which ratings open a case at a brand. No row = 1 and 2 stars.';

create table public.review_links (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid not null,
  branch_id    uuid not null,
  name         text not null check (length(btrim(name)) between 1 and 40),
  url          text not null,
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,

  constraint review_links_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint review_links_url_valid check (length(url) <= 500 and url ~ '^https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}([/?#][^[:space:]<>"]*)?$'),
  constraint review_links_once unique (branch_id, url)
);
create index review_links_customer_id_idx on public.review_links (customer_id);

create table public.review_delegations (
  id              uuid primary key default gen_random_uuid(),
  customer_id     uuid not null references public.customers (id) on delete restrict,
  brand_id        uuid not null,
  to_user_id      uuid not null references public.user_profiles (id) on delete restrict,
  ends_at         timestamptz,              -- empty = until it is taken back
  ended_early_at  timestamptz,
  ended_early_by  uuid references auth.users (id) on delete set null,
  created_at      timestamptz not null default now(),
  created_by      uuid default auth.uid() references auth.users (id) on delete set null,

  constraint review_delegations_brand_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint review_delegations_ends_later check (ends_at > created_at)
);
create index review_delegations_brand_idx on public.review_delegations (brand_id);
create index review_delegations_customer_id_idx on public.review_delegations (customer_id);
create index review_delegations_to_idx on public.review_delegations (to_user_id);

-- Rule 2. Notes on a case stay as written too.
create function authz.reviews_never_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Reviews and their notes can never be changed or deleted' using errcode = 'check_violation';
end;
$$;
create trigger reviews_final before update or delete on public.reviews
  for each row execute function authz.reviews_never_change();
create trigger reviews_no_truncate before truncate on public.reviews
  for each statement execute function authz.reviews_never_change();
create trigger review_case_notes_final before update or delete on public.review_case_notes
  for each row execute function authz.reviews_never_change();

-- -----------------------------------------------------------------------------
-- 3. The guest's side
-- -----------------------------------------------------------------------------
-- Which bill a phone or a receipt may review. state: soon (not paid or not
-- collected yet), open, late (more than 7 days ago). The key keeps working
-- here after the table was freed; it opens nothing else then.
create function authz.review_visit(p_key text, p_code text, out bl public.bills, out g public.guest_sessions, out state text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_customer  uuid;
  v_brand     uuid;
  v_branch    uuid;
begin
  if p_key is not null then
    select x.* into g from public.guest_sessions x where x.key_hash = authz.scramble(left(p_key, 100));
    if (g).counter_id is not null then
      select b.* into bl
      from public.orders o join public.bill_orders bo on bo.order_id = o.id join public.bills b on b.id = bo.bill_id
      where o.guest_session_id = (g).id and b.status = 'paid'
        and exists (select 1 from public.order_items i where i.order_id = o.id and i.status = 'served')
        and not exists (select 1 from public.order_items i where i.order_id = o.id and i.status not in ('served', 'cancelled'))
      order by b.closed_at desc limit 1;
    elsif (g).table_session_id is not null then
      select b.* into bl from public.bills b
      where b.table_session_id = (g).table_session_id and b.status = 'paid' and b.closed_at >= (g).created_at
      order by b.closed_at desc limit 1;
    end if;
    v_customer := (g).customer_id; v_brand := (g).brand_id; v_branch := (g).branch_id;
  else
    select b.* into bl from public.bills b where b.review_code = left(p_code, 100) and b.status = 'paid';
    v_customer := (bl).customer_id; v_brand := (bl).brand_id; v_branch := (bl).branch_id;
  end if;
  if v_branch is null or authz.place_is_archived(v_customer, v_brand, v_branch) then
    raise exception 'This code does not work. Please ask our staff' using errcode = 'no_data_found';
  end if;
  state := case when (bl).id is null then 'soon' when (bl).closed_at < now() - interval '7 days' then 'late' else 'open' end;
end;
$$;

create function authz.review_of_visit(bl public.bills, g public.guest_sessions)
returns public.reviews
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.reviews r
  where case when (g).id is not null then r.guest_session_id = (g).id
             else r.bill_id = (bl).id and r.guest_session_id is null end;
$$;

-- state: soon, open, late or done. Rule 3: the links never depend on the stars.
create function public.guest_review_page(p_key text, p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v  record;
  r  public.reviews%rowtype;
begin
  select * into v from authz.review_visit(p_key, p_code);
  select * into r from authz.review_of_visit(v.bl, v.g);
  return (
    select jsonb_build_object(
      'state', case when r.id is not null then 'done' else v.state end,
      'brand_name_en', br.name_en, 'brand_name_ar', br.name_ar, 'branch_name_en', b.name_en, 'branch_name_ar', b.name_ar,
      'links', case when r.id is null then '[]'::jsonb else (
        select coalesce(jsonb_agg(jsonb_build_object('name', l.name, 'url', l.url) order by l.created_at, l.id), '[]')
        from public.review_links l where l.branch_id = b.id) end,
      -- After a low rating the guest may ask for a call.
      'call', (select case when c.contact_given_at is not null then 'asked' when c.status <> 'closed' and v.state = 'open' then 'offered' end
               from public.review_cases c where c.review_id = r.id))
    from public.branches b join public.brands br on br.id = b.brand_id
    where b.id = coalesce((v.g).branch_id, (v.bl).branch_id));
end;
$$;

-- Rule 5.
create function authz.delete_old_review_phones()
returns void
language sql
security definer
set search_path = ''
as $$
  update public.review_cases set contact_phone = null
  where contact_phone is not null and closed_at < now() - interval '90 days';
$$;

-- Sending again, for example after a lost answer, keeps the first review.
create function public.guest_give_review(p_key text, p_code text, p_stars int, p_topics text[], p_comment text, p_language text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v     record;
  r     public.reviews%rowtype;
begin
  select * into v from authz.review_visit(p_key, p_code);
  -- One at a time for a bill, so that the limit below holds.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('review:' || (v.bl).id, 0));
  select * into r from authz.review_of_visit(v.bl, v.g);
  if r.id is not null then
    return public.guest_review_page(p_key, p_code);
  end if;
  if v.state = 'soon' then
    raise exception 'You can review your visit once the bill is paid' using errcode = 'check_violation', detail = 'soon';
  elsif v.state = 'late' then
    raise exception 'A visit can be reviewed for 7 days' using errcode = 'check_violation', detail = 'late';
  end if;
  if (select count(*) from public.reviews where bill_id = (v.bl).id) >= 20 then
    raise exception 'This bill already has many reviews' using errcode = 'check_violation', detail = 'too_many';
  end if;

  insert into public.reviews (customer_id, brand_id, branch_id, bill_id, guest_session_id, stars, topics, comment, language)
  values ((v.bl).customer_id, (v.bl).brand_id, (v.bl).branch_id, (v.bl).id, (v.g).id, p_stars,
          (select coalesce(array_agg(distinct x order by x), '{}') from unnest(p_topics) x),
          nullif(btrim(p_comment, E' \t\n\r'), ''), p_language)
  returning * into r;
  if r.stars <= coalesce((select s.case_up_to_stars from public.review_settings s where s.brand_id = r.brand_id), 2) then
    insert into public.review_cases (customer_id, brand_id, branch_id, review_id) values (r.customer_id, r.brand_id, r.branch_id, r.id);
  end if;
  perform authz.delete_old_review_phones();
  return public.guest_review_page(p_key, p_code);
end;
$$;

create function public.guest_leave_phone(p_key text, p_code text, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v        record;
  r        public.reviews%rowtype;
  v_phone  text := regexp_replace(translate(left(p_phone, 40), '٠١٢٣٤٥٦٧٨٩', '0123456789'), '[\s()-]', '', 'g');
begin
  select * into v from authz.review_visit(p_key, p_code);
  select * into r from authz.review_of_visit(v.bl, v.g);
  if v_phone is null or v_phone !~ '^\+?[0-9]{7,15}$' then
    raise exception 'This is not a phone number' using errcode = 'invalid_parameter_value';
  end if;
  update public.review_cases set contact_phone = v_phone, contact_given_at = now()
  where review_id = r.id and contact_given_at is null and status <> 'closed' and v.state = 'open';
  if not found and not exists (select 1 from public.review_cases where review_id = r.id and contact_given_at is not null) then
    raise exception 'A call is not possible for this review' using errcode = 'check_violation';
  end if;
  return public.guest_review_page(p_key, p_code);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Who may work on reviews
-- -----------------------------------------------------------------------------
-- A handover works while it runs and while that person is still a Brand
-- Manager there. Like every other change, not while the group is suspended.
create function authz.has_review_handover(p_customer_id uuid, p_brand_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.review_delegations d join authz.my_active_assignments() a on a.user_id = d.to_user_id
    where d.brand_id = p_brand_id and d.customer_id = p_customer_id and d.ended_early_at is null and (d.ends_at is null or d.ends_at > now())
      and a.role_id = 'brand_manager' and a.brand_id = p_brand_id)
    and exists (select 1 from public.customers c where c.id = p_customer_id and c.status <> 'suspended');
$$;

create function authz.can_do_reviews(p_permission text, p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select authz.has_permission(p_permission, p_customer_id, p_brand_id, p_branch_id)
      or (p_permission in ('review_cases.manage', 'review_settings.manage') and authz.has_review_handover(p_customer_id, p_brand_id));
$$;

create function authz.person_as_json(p_user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', u.id, 'email', u.email, 'name_en', u.name_en, 'name_ar', u.name_ar)
  from public.user_profiles u where u.id = p_user_id;
$$;

-- -----------------------------------------------------------------------------
-- 5. Reading reviews and working on cases
-- -----------------------------------------------------------------------------
-- 30 at a time, newest first; p_only_cases: only cases that are not closed,
-- oldest first. p_after: the id of the last one shown.
create function public.list_reviews(p_customer_id uuid, p_branch_id uuid default null, p_only_cases boolean default false, p_after uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branches  uuid[];
  a           public.reviews%rowtype;
  v_result    jsonb;
begin
  perform authz.require_login();
  select array_agg(b.id) into v_branches from public.branches b
  where b.customer_id = p_customer_id and (p_branch_id is null or b.id = p_branch_id)
    and authz.has_permission('reviews.view', b.customer_id, b.brand_id, b.id);
  if v_branches is null then
    if p_branch_id is null and authz.can_view(p_customer_id, null, null) then
      return jsonb_build_object('count', 0, 'average', null, 'by_stars', '{}'::jsonb, 'open_cases', 0, 'reviews', '[]'::jsonb, 'more', false);
    end if;
    raise exception 'Branch not found' using errcode = 'no_data_found';
  end if;
  -- Rule 6: Hello-Zen staff looking at a restaurant's reviews leave a trace.
  if not exists (select 1 from authz.my_active_assignments() m where m.customer_id = p_customer_id) then
    insert into public.audit_log (actor_user_id, action, customer_id, branch_id, brand_id, table_name, row_id)
    values (auth.uid(), 'reviews.viewed_by_platform', p_customer_id, p_branch_id,
            (select b.brand_id from public.branches b where b.id = p_branch_id), 'customers', p_customer_id::text);
  end if;
  select * into a from public.reviews r where r.id = p_after and r.branch_id = any (v_branches);

  with page as (
    select r, c, row_number() over (order by case when p_only_cases then r.created_at end, case when p_only_cases then r.id end, r.created_at desc, r.id desc) as n
    from public.reviews r left join public.review_cases c on c.review_id = r.id
    where r.branch_id = any (v_branches)
      and (not p_only_cases or c.status <> 'closed')
      and (a.id is null or case when p_only_cases then (r.created_at, r.id) > (a.created_at, a.id) else (r.created_at, r.id) < (a.created_at, a.id) end)
    order by n limit 31
  )
  select jsonb_build_object(
    'reviews', coalesce(jsonb_agg(jsonb_build_object(
        'id', (r).id, 'brand_id', (r).brand_id, 'branch_id', (r).branch_id, 'stars', (r).stars, 'topics', (r).topics, 'comment', (r).comment,
        'language', (r).language, 'from_receipt', (r).guest_session_id is null, 'created_at', (r).created_at,
        'bill_id', (r).bill_id, 'bill_no', (select b.bill_no from public.bills b where b.id = (r).bill_id),
        'case', case when (c).id is not null then jsonb_build_object(
          'id', (c).id, 'status', (c).status, 'created_at', (c).created_at,
          'is_late', (c).status = 'open' and (c).created_at < now() - interval '24 hours',
          'taken_at', (c).taken_at, 'taken_by', authz.person_as_json((c).taken_by),
          'closed_at', (c).closed_at, 'closed_by', authz.person_as_json((c).closed_by),
          'can_work', w.can_work,
          'call_asked', (c).contact_given_at is not null,
          -- Only for whoever would call, and rule 5.
          'phone', case when w.can_work and ((c).closed_at is null or (c).closed_at >= now() - interval '90 days') then (c).contact_phone end,
          'notes', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'note', x.note, 'is_outcome', x.is_outcome, 'created_at', x.created_at,
                             'by', authz.person_as_json(x.created_by)) order by x.created_at, x.id), '[]')
                    from public.review_case_notes x where x.case_id = (c).id)) end)
        order by n) filter (where n <= 30), '[]'),
    'more', count(*) > 30)
  into v_result
  from page cross join lateral (select (c).id is not null and authz.can_do_reviews('review_cases.manage', (r).customer_id, (r).brand_id, (r).branch_id) as can_work) w;

  return v_result || (
    select jsonb_build_object('count', count(*), 'average', round(avg(r.stars), 1),
                              'by_stars', jsonb_build_object('1', count(*) filter (where r.stars = 1), '2', count(*) filter (where r.stars = 2),
                                '3', count(*) filter (where r.stars = 3), '4', count(*) filter (where r.stars = 4), '5', count(*) filter (where r.stars = 5)))
    from public.reviews r where r.branch_id = any (v_branches) and r.created_at > now() - interval '30 days')
    || jsonb_build_object('open_cases', (select count(*) from public.review_cases c where c.branch_id = any (v_branches) and c.status <> 'closed'));
end;
$$;

-- The case, locked, after checking that the caller may work on it.
create function authz.open_review_case(p_case_id uuid)
returns public.review_cases
language plpgsql
security definer
set search_path = ''
as $$
declare
  c  public.review_cases%rowtype;
begin
  perform authz.require_login();
  select * into c from public.review_cases where id = p_case_id for update;
  if not found or not authz.has_permission('reviews.view', c.customer_id, c.brand_id, c.branch_id) then
    raise exception 'Case not found' using errcode = 'no_data_found';
  end if;
  if not authz.can_do_reviews('review_cases.manage', c.customer_id, c.brand_id, c.branch_id) then
    raise exception 'You are not allowed to work on this case' using errcode = 'insufficient_privilege';
  end if;
  if c.status = 'closed' then
    raise exception 'This case is already closed' using errcode = 'check_violation';
  end if;
  return c;
end;
$$;

create function authz.log_review_case(c public.review_cases, p_action text)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.audit_log (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, new_values)
  values (auth.uid(), p_action, c.customer_id, c.brand_id, c.branch_id, 'review_cases', c.id::text,
          jsonb_build_object('stars', (select r.stars from public.reviews r where r.id = c.review_id)));
$$;

-- Also takes over a case from somebody else, for example on their day off.
create function public.take_review_case(p_case_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c  public.review_cases := authz.open_review_case(p_case_id);
begin
  if c.taken_by is distinct from auth.uid() then
    update public.review_cases set status = 'taken', taken_at = now(), taken_by = auth.uid() where id = c.id;
    perform authz.log_review_case(c, 'review_case.taken');
  end if;
end;
$$;

create function public.add_review_case_note(p_case_id uuid, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c  public.review_cases := authz.open_review_case(p_case_id);
begin
  insert into public.review_case_notes (customer_id, brand_id, branch_id, case_id, note)
  values (c.customer_id, c.brand_id, c.branch_id, c.id, btrim(p_note));
end;
$$;

-- p_outcome: what was done. Needed, so that every closed case says it.
create function public.close_review_case(p_case_id uuid, p_outcome text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c  public.review_cases := authz.open_review_case(p_case_id);
begin
  if nullif(btrim(p_outcome), '') is null then
    raise exception 'Write what was done' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.review_case_notes (customer_id, brand_id, branch_id, case_id, note, is_outcome)
  values (c.customer_id, c.brand_id, c.branch_id, c.id, btrim(p_outcome), true);
  update public.review_cases
  set status = 'closed', closed_at = now(), closed_by = auth.uid(), taken_at = coalesce(taken_at, now()), taken_by = coalesce(taken_by, auth.uid())
  where id = c.id;
  perform authz.log_review_case(c, 'review_case.closed');
  perform authz.delete_old_review_phones();
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Settings, public pages and handovers of a brand
-- -----------------------------------------------------------------------------
create function authz.open_brand_reviews(p_brand_id uuid, p_permission text)
returns public.brands
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  br  public.brands%rowtype;
begin
  perform authz.require_login();
  select * into br from public.brands where id = p_brand_id;
  if not found or not authz.has_permission('reviews.view', br.customer_id, br.id, null) then
    raise exception 'Brand not found' using errcode = 'no_data_found';
  end if;
  if not authz.can_do_reviews(p_permission, br.customer_id, br.id, null) then
    raise exception 'You are not allowed to change this' using errcode = 'insufficient_privilege';
  end if;
  if br.archived_at is not null then
    raise exception 'This brand is archived' using errcode = 'invalid_parameter_value';
  end if;
  return br;
end;
$$;

create function public.review_setup(p_brand_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  br      public.brands := authz.open_brand_reviews(p_brand_id, 'reviews.view');
  v_hand  boolean := authz.has_permission('reviews.hand_over', br.customer_id, br.id, null);
begin
  return jsonb_build_object(
    'case_up_to_stars', coalesce((select s.case_up_to_stars from public.review_settings s where s.brand_id = br.id), 2),
    'can_edit', authz.can_do_reviews('review_settings.manage', br.customer_id, br.id, null),
    'can_hand_over', v_hand,
    'links', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'branch_id', l.branch_id, 'name', l.name, 'url', l.url) order by l.created_at, l.id), '[]')
              from public.review_links l where l.brand_id = br.id),
    'handovers', (
      select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'to', authz.person_as_json(d.to_user_id), 'ends_at', d.ends_at) order by d.created_at), '[]')
      from public.review_delegations d
      where d.brand_id = br.id and d.ended_early_at is null and (d.ends_at is null or d.ends_at > now())),
    'brand_managers', case when v_hand then (
      select coalesce(jsonb_agg(distinct authz.person_as_json(a.user_id)), '[]') from public.assignments a
      where a.brand_id = br.id and a.role_id = 'brand_manager' and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())) else '[]' end);
end;
$$;

create function public.set_review_settings(p_brand_id uuid, p_case_up_to_stars int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  br     public.brands := authz.open_brand_reviews(p_brand_id, 'review_settings.manage');
  v_old  int := coalesce((select s.case_up_to_stars from public.review_settings s where s.brand_id = p_brand_id), 2);
begin
  insert into public.review_settings (brand_id, customer_id, case_up_to_stars, updated_by)
  values (br.id, br.customer_id, p_case_up_to_stars, auth.uid())
  on conflict (brand_id) do update set case_up_to_stars = excluded.case_up_to_stars, updated_at = now(), updated_by = excluded.updated_by;
  if v_old <> p_case_up_to_stars then
    insert into public.audit_log (actor_user_id, action, customer_id, brand_id, table_name, row_id, old_values, new_values)
    values (auth.uid(), 'review_settings.updated', br.customer_id, br.id, 'review_settings', br.id::text,
            jsonb_build_object('case_up_to_stars', v_old), jsonb_build_object('case_up_to_stars', p_case_up_to_stars));
  end if;
end;
$$;

create function public.add_review_link(p_branch_id uuid, p_name text, p_url text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b     public.branches%rowtype;
  v_id  uuid;
begin
  select * into b from public.branches where id = p_branch_id;
  perform authz.open_brand_reviews(b.brand_id, 'review_settings.manage');
  if b.archived_at is not null then
    raise exception 'This branch is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform 1 from public.branches where id = b.id for update;
  if (select count(*) from public.review_links where branch_id = b.id) >= 3 then
    raise exception 'A branch can have at most 3 public review pages' using errcode = 'check_violation';
  end if;
  insert into public.review_links (customer_id, brand_id, branch_id, name, url)
  values (b.customer_id, b.brand_id, b.id, btrim(p_name), btrim(p_url)) returning id into v_id;
  insert into public.audit_log (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, new_values)
  values (auth.uid(), 'review_link.added', b.customer_id, b.brand_id, b.id, 'review_links', v_id::text,
          jsonb_build_object('name', btrim(p_name), 'url', btrim(p_url)));
end;
$$;

create function public.remove_review_link(p_link_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  l  public.review_links%rowtype;
begin
  select * into l from public.review_links where id = p_link_id;
  perform authz.open_brand_reviews(l.brand_id, 'review_settings.manage');
  delete from public.review_links where id = l.id;
  if found then
    insert into public.audit_log (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values)
    values (auth.uid(), 'review_link.removed', l.customer_id, l.brand_id, l.branch_id, 'review_links', l.id::text,
            jsonb_build_object('name', l.name, 'url', l.url));
  end if;
end;
$$;

-- p_ends_at empty = until it is taken back.
create function public.hand_over_reviews(p_brand_id uuid, p_to_user_id uuid, p_ends_at timestamptz default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  br    public.brands := authz.open_brand_reviews(p_brand_id, 'reviews.hand_over');
  v_id  uuid;
begin
  if not exists (select 1 from public.assignments a where a.user_id = p_to_user_id and a.brand_id = br.id and a.role_id = 'brand_manager'
                 and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())) then
    raise exception 'Choose a Brand Manager of this brand' using errcode = 'invalid_parameter_value';
  end if;
  if p_ends_at <= now() then
    raise exception 'The end date must be in the future' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('review_handover:' || br.id, 0));
  if exists (select 1 from public.review_delegations d where d.brand_id = br.id and d.to_user_id = p_to_user_id
             and d.ended_early_at is null and (d.ends_at is null or d.ends_at > now())) then
    raise exception 'This person already has the review work' using errcode = 'check_violation';
  end if;
  insert into public.review_delegations (customer_id, brand_id, to_user_id, ends_at)
  values (br.customer_id, br.id, p_to_user_id, p_ends_at) returning id into v_id;
  insert into public.audit_log (actor_user_id, action, customer_id, brand_id, table_name, row_id, new_values)
  values (auth.uid(), 'review_handover.given', br.customer_id, br.id, 'review_delegations', v_id::text,
          authz.person_as_json(p_to_user_id) - 'id' || jsonb_build_object('ends_at', p_ends_at));
end;
$$;

create function public.take_back_reviews(p_handover_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d  public.review_delegations%rowtype;
begin
  select * into d from public.review_delegations where id = p_handover_id;
  perform authz.open_brand_reviews(d.brand_id, 'reviews.hand_over');
  update public.review_delegations set ended_early_at = now(), ended_early_by = auth.uid()
  where id = d.id and ended_early_at is null and (ends_at is null or ends_at > now());
  if found then
    insert into public.audit_log (actor_user_id, action, customer_id, brand_id, table_name, row_id, new_values)
    values (auth.uid(), 'review_handover.taken_back', d.customer_id, d.brand_id, 'review_delegations', d.id::text, authz.person_as_json(d.to_user_id) - 'id');
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.reviews_never_change(),
  authz.review_visit(text, text),
  authz.review_of_visit(public.bills, public.guest_sessions),
  authz.delete_old_review_phones(),
  authz.has_review_handover(uuid, uuid),
  authz.can_do_reviews(text, uuid, uuid, uuid),
  authz.person_as_json(uuid),
  authz.open_review_case(uuid),
  authz.log_review_case(public.review_cases, text),
  authz.open_brand_reviews(uuid, text)
  from public, anon, authenticated;
revoke all on function
  public.guest_review_page(text, text),
  public.guest_give_review(text, text, int, text[], text, text),
  public.guest_leave_phone(text, text, text),
  public.list_reviews(uuid, uuid, boolean, uuid),
  public.take_review_case(uuid),
  public.add_review_case_note(uuid, text),
  public.close_review_case(uuid, text),
  public.review_setup(uuid),
  public.set_review_settings(uuid, int),
  public.add_review_link(uuid, text, text),
  public.remove_review_link(uuid),
  public.hand_over_reviews(uuid, uuid, timestamptz),
  public.take_back_reviews(uuid)
  from public, anon;
grant execute on function
  public.guest_review_page(text, text),
  public.guest_give_review(text, text, int, text[], text, text),
  public.guest_leave_phone(text, text, text)
  to anon, authenticated;
grant execute on function
  public.list_reviews(uuid, uuid, boolean, uuid),
  public.take_review_case(uuid),
  public.add_review_case_note(uuid, text),
  public.close_review_case(uuid, text),
  public.review_setup(uuid),
  public.set_review_settings(uuid, int),
  public.add_review_link(uuid, text, text),
  public.remove_review_link(uuid),
  public.hand_over_reviews(uuid, uuid, timestamptz),
  public.take_back_reviews(uuid)
  to authenticated;

-- Rule 6: no direct access, not even for reading.
alter table public.reviews            enable row level security;
alter table public.review_cases       enable row level security;
alter table public.review_case_notes  enable row level security;
alter table public.review_settings    enable row level security;
alter table public.review_links       enable row level security;
alter table public.review_delegations enable row level security;
revoke all on table public.reviews, public.review_cases, public.review_case_notes, public.review_settings, public.review_links, public.review_delegations
  from anon, authenticated;
