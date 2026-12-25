-- =============================================================================
-- Migration: bell, emails, scheduled reports and the timer (Phase 6, step 3)
-- =============================================================================
--   notifications          one message under one person's bell
--   notification_settings  the emails a person switched off
--   scheduled_reports      a report one person gets by email
--   outgoing_emails        one email, and whether it was sent
--   timer_state            one row: when the timer ran, and where the server is
--   customers.week_starts_on   0 = Sunday, the first day of the week in reports
--
-- Spec: docs/phase-6/management-and-customer-experience-spec.md
--
-- How it works:
--   Triggers write notifications in the same moment as the event.
--   Every 5 minutes pg_cron runs authz.run_timer(). It tells about late cases,
--   prepares scheduled reports and deletes what is no longer needed. When an
--   email or a tax invoice waits, it calls the server function run-timer,
--   which sends them. The database never sends an email itself.
--
-- Rules enforced by the database itself:
--   1. Everyone sees only their own notifications, emails and schedules, and
--      only while they may still see that place.
--   2. The same event never tells the same person twice.
--   3. A scheduled report is made with that person's own access, at that
--      moment, and access is checked again just before the email goes out.
--   4. The timer running twice sends each report once.
--   5. A problem while telling somebody never stops the work itself, such as
--      closing a cash drawer.
--   6. The server function proves itself with a random key from the Vault,
--      which opens nothing except "run the timer now".
-- =============================================================================

insert into public.permissions (id, description_en) values
  ('platform_timer.manage', 'Platform: see and start the timer, and see whether emails are sent');
insert into public.role_permissions (role_id, permission_id) values ('platform_super_admin', 'platform_timer.manage');

alter table public.customers
  add column week_starts_on int not null default 0 check (week_starts_on between 0 and 6);
grant update (week_starts_on) on public.customers to authenticated;

-- When the Authorized Person was told that nobody took this case.
alter table public.review_cases add column late_told_at timestamptz;
create index review_cases_untaken_idx on public.review_cases (created_at) where status = 'open' and late_told_at is null;

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------
create table public.notifications (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.user_profiles (id) on delete cascade,
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid,          -- empty = the whole group
  branch_id    uuid,
  kind         text not null check (kind in ('review_case', 'review_case_late', 'price_request', 'price_decided', 'cash_difference', 'tax_refused')),
  data         jsonb not null default '{}',   -- what the text needs, such as the stars
  event_key    text not null,
  created_at   timestamptz not null default now(),
  read_at      timestamptz,

  constraint notifications_once unique (user_id, event_key),   -- rule 2
  constraint notifications_brand_fkey foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint notifications_branch_fkey foreign key (branch_id, brand_id, customer_id) references public.branches (id, brand_id, customer_id) on delete restrict
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);
create index notifications_created_idx on public.notifications (created_at);
create index notifications_customer_id_idx on public.notifications (customer_id);
create index notifications_branch_id_idx on public.notifications (branch_id);
create index notifications_brand_id_idx on public.notifications (brand_id);

create table public.notification_settings (
  user_id     uuid primary key references public.user_profiles (id) on delete cascade,
  emails_off  text[] not null default '{}'
                check (emails_off <@ array['review_case', 'review_case_late', 'price_request', 'price_decided', 'tax_refused']),
  updated_at  timestamptz not null default now()
);

create table public.scheduled_reports (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.user_profiles (id) on delete cascade,
  customer_id  uuid not null references public.customers (id) on delete restrict,
  brand_id     uuid,
  branch_id    uuid,
  every        text not null check (every in ('day', 'week', 'month')),
  last_to      date,          -- the last day of the newest report made
  tried_at     timestamptz,
  created_at   timestamptz not null default now(),

  constraint scheduled_reports_once unique nulls not distinct (user_id, customer_id, brand_id, branch_id, every),
  constraint scheduled_reports_brand_fkey foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint scheduled_reports_branch_fkey foreign key (branch_id, brand_id, customer_id) references public.branches (id, brand_id, customer_id) on delete restrict
);
create index scheduled_reports_customer_id_idx on public.scheduled_reports (customer_id);
create index scheduled_reports_brand_id_idx on public.scheduled_reports (brand_id);
create index scheduled_reports_branch_id_idx on public.scheduled_reports (branch_id);

create table public.outgoing_emails (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.user_profiles (id) on delete cascade,
  customer_id  uuid references public.customers (id) on delete restrict,   -- empty = a test email
  brand_id     uuid,
  branch_id    uuid,
  kind         text not null check (kind in ('review_case', 'review_case_late', 'price_request', 'price_decided', 'tax_refused', 'report', 'test')),
  data         jsonb not null default '{}',
  -- practice = no email service yet: written, but not sent. skipped = the
  -- person may no longer see this place.
  status       text not null default 'waiting' check (status in ('waiting', 'sending', 'sent', 'practice', 'failed', 'skipped')),
  attempts     int not null default 0,
  next_try_at  timestamptz not null default now(),
  claimed_at   timestamptz,
  done_at      timestamptz,
  to_email     text,
  subject      text,
  html         text,
  error        text,
  created_at   timestamptz not null default now(),

  constraint outgoing_emails_customer check ((kind = 'test') = (customer_id is null)),
  constraint outgoing_emails_brand_fkey foreign key (brand_id, customer_id) references public.brands (id, customer_id) on delete restrict,
  constraint outgoing_emails_branch_fkey foreign key (branch_id, brand_id, customer_id) references public.branches (id, brand_id, customer_id) on delete restrict
);
create index outgoing_emails_waiting_idx on public.outgoing_emails (next_try_at) where status in ('waiting', 'sending');
create index outgoing_emails_user_idx on public.outgoing_emails (user_id, created_at desc);
create index outgoing_emails_created_idx on public.outgoing_emails (created_at);
create index outgoing_emails_customer_id_idx on public.outgoing_emails (customer_id);
create index outgoing_emails_brand_id_idx on public.outgoing_emails (brand_id);
create index outgoing_emails_branch_id_idx on public.outgoing_emails (branch_id);

create table public.timer_state (
  only_row        boolean primary key default true check (only_row),
  last_run_at     timestamptz,
  server_url      text,                 -- told by the server function itself
  last_answer_at  timestamptz,          -- when the server function last worked for the timer
  emails_live     boolean not null default false,
  tax_live        boolean not null default false
);
insert into public.timer_state default values;

comment on table public.notifications is 'One message under one person''s bell. Read only through my_notifications(). Deleted after 90 days.';
comment on table public.outgoing_emails is 'Emails to send, and what became of them. Each person can see their own. Deleted after 90 days.';

-- Nobody reaches these tables directly; the functions below check the caller.
alter table public.notifications enable row level security;
alter table public.notification_settings enable row level security;
alter table public.scheduled_reports enable row level security;
alter table public.outgoing_emails enable row level security;
alter table public.timer_state enable row level security;
revoke all on table public.notifications, public.notification_settings, public.scheduled_reports, public.outgoing_emails, public.timer_state
  from anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Who is told, and telling them
-- -----------------------------------------------------------------------------
-- People who hold one of these roles over this place today.
create function authz.people_with_role(p_roles text[], p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select array_agg(distinct a.user_id)
  from public.assignments a join public.user_profiles u on u.id = a.user_id and not u.is_blocked
  where a.role_id = any (p_roles) and a.customer_id = p_customer_id
    and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())
    and (a.brand_id is null or a.brand_id = p_brand_id) and (a.branch_id is null or a.branch_id = p_branch_id);
$$;

-- What a person must be allowed to see for each kind (rule 1).
create function authz.may_be_told(p_user_id uuid, p_kind text, p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_kind = 'test' or authz.user_has_permission(p_user_id,
    case p_kind
      when 'report' then 'reports.view'
      when 'review_case' then 'reviews.view'
      when 'review_case_late' then 'reviews.view'
      when 'cash_difference' then 'cash_sessions.view'
      when 'tax_refused' then 'org.view'          -- for the whole group
      else 'menu.view'                            -- prices
    end, p_customer_id, p_brand_id, p_branch_id);
$$;

create function authz.notify(
  p_users uuid[], p_kind text, p_customer_id uuid, p_brand_id uuid, p_branch_id uuid, p_data jsonb, p_event_key text
)
returns void
language sql
security definer
set search_path = ''
as $$
  with told as (
    insert into public.notifications (user_id, customer_id, brand_id, branch_id, kind, data, event_key)
    select distinct u, p_customer_id, p_brand_id, p_branch_id, p_kind, p_data, p_event_key from unnest(p_users) u where u is not null
    on conflict (user_id, event_key) do nothing
    returning user_id
  )
  insert into public.outgoing_emails (user_id, customer_id, brand_id, branch_id, kind, data)
  select t.user_id, p_customer_id, p_brand_id, p_branch_id, p_kind, p_data
  from told t left join public.notification_settings s on s.user_id = t.user_id
  where p_kind <> 'cash_difference' and not (p_kind = any (coalesce(s.emails_off, '{}')));
$$;

-- A low rating: the Branch Manager. A branch without one must not stay silent.
create function authz.tell_about_case()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.notify(
    coalesce(authz.people_with_role('{branch_manager}', new.customer_id, new.brand_id, new.branch_id),
             authz.people_with_role('{customer_authorized_person}', new.customer_id, new.brand_id, new.branch_id),
             authz.people_with_role('{customer_owner,customer_admin}', new.customer_id, new.brand_id, new.branch_id)),
    'review_case', new.customer_id, new.brand_id, new.branch_id,
    jsonb_build_object('stars', (select r.stars from public.reviews r where r.id = new.review_id)), 'case:' || new.id);
  return null;
exception when others then
  raise warning 'Nobody was told about case %: %', new.id, sqlerrm;   -- rule 5
  return null;
end;
$$;
create trigger review_cases_tell after insert on public.review_cases
  for each row execute function authz.tell_about_case();

-- A price request: whoever decides (Brand Manager, or Owner and Administrator
-- when there is none or a second approval is needed) and their stand-ins.
-- Once decided: whoever asked.
create function authz.tell_about_price()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users  uuid[];
  v_top    uuid[];
  v_data   jsonb;
begin
  select jsonb_build_object('item_en', coalesce(p.name_en, o.name_en), 'item_ar', coalesce(p.name_ar, o.name_ar), 'currency', b.currency,
                            'current', new.current_price, 'requested', coalesce(new.requested_price, new.brand_price))
  into v_data
  from public.branches b
  left join public.products p on p.id = new.product_id
  left join public.options o on o.id = new.option_id
  where b.id = new.branch_id;
  if new.status in ('approved', 'rejected') then
    perform authz.notify(array[new.requested_by], 'price_decided', new.customer_id, new.brand_id, new.branch_id,
                         v_data || jsonb_build_object('approved', new.status = 'approved', 'note', new.decision_note), 'price_done:' || new.id);
    return null;
  elsif new.status not in ('pending', 'awaiting_final') then
    return null;
  end if;
  v_top := authz.people_with_role('{customer_owner,customer_admin}', new.customer_id, new.brand_id, null);
  v_users := case when new.status = 'awaiting_final' then v_top
                  else coalesce(authz.people_with_role('{brand_manager}', new.customer_id, new.brand_id, null), v_top) end;
  select array_agg(x.id) into v_users from (
    select unnest(v_users) as id
    union
    select d.to_user_id from public.approval_delegations d
    where d.customer_id = new.customer_id and d.from_user_id = any (v_users) and (d.brand_id is null or d.brand_id = new.brand_id)
      and d.starts_at <= now() and d.ends_at > now() and d.ended_early_at is null
  ) x
  -- Nobody can approve their own request, or approve twice.
  where x.id <> new.requested_by and x.id is distinct from new.first_approved_by and x.id is distinct from new.first_on_behalf_of;
  perform authz.notify(v_users, 'price_request', new.customer_id, new.brand_id, new.branch_id,
                       v_data || jsonb_build_object('second', new.status = 'awaiting_final'), 'price:' || new.status || ':' || new.id);
  return null;
exception when others then
  raise warning 'Nobody was told about price request %: %', new.id, sqlerrm;
  return null;
end;
$$;
create trigger price_requests_tell_new after insert on public.price_requests
  for each row execute function authz.tell_about_price();
create trigger price_requests_tell_change after update of status on public.price_requests
  for each row when (old.status is distinct from new.status) execute function authz.tell_about_price();

create function authz.tell_about_cash()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.notify(
    coalesce(authz.people_with_role('{branch_manager}', new.customer_id, new.brand_id, new.branch_id),
             authz.people_with_role('{brand_manager}', new.customer_id, new.brand_id, new.branch_id),
             authz.people_with_role('{customer_owner,customer_admin}', new.customer_id, new.brand_id, new.branch_id)),
    'cash_difference', new.customer_id, new.brand_id, new.branch_id,
    jsonb_build_object('difference', new.counted - new.expected, 'currency', new.currency, 'cashier', authz.person_as_json(new.cashier_id) - 'id'),
    'cash:' || new.id);
  return null;
exception when others then
  raise warning 'Nobody was told about cash session %: %', new.id, sqlerrm;
  return null;
end;
$$;
create trigger cash_sessions_tell after update on public.cash_sessions
  for each row when (old.closed_at is null and new.closed_at is not null and new.counted <> new.expected)
  execute function authz.tell_about_cash();

-- At most once a day per company: wrong keys refuse every invoice.
create function authz.tell_about_tax()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform authz.notify(authz.people_with_role('{customer_owner,customer_admin}', new.customer_id, null, null),
    'tax_refused', new.customer_id, null, null,
    (select jsonb_build_object('company_en', e.name_en, 'company_ar', e.name_ar, 'branch_id', new.branch_id) from public.legal_entities e where e.id = new.legal_entity_id),
    'tax:' || new.legal_entity_id || ':' || current_date);
  return null;
exception when others then
  raise warning 'Nobody was told about tax document %: %', new.id, sqlerrm;
  return null;
end;
$$;
create trigger tax_documents_tell after update of status on public.tax_documents
  for each row when (new.status = 'rejected' and old.status is distinct from 'rejected') execute function authz.tell_about_tax();

-- -----------------------------------------------------------------------------
-- 3. The bell and the settings of a person
-- -----------------------------------------------------------------------------
create function authz.place_names(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('customer_en', c.name_en, 'customer_ar', c.name_ar, 'brand_en', b.name_en, 'brand_ar', b.name_ar, 'branch_en', r.name_en, 'branch_ar', r.name_ar)
  from public.customers c
  left join public.brands b on b.id = p_brand_id
  left join public.branches r on r.id = p_branch_id
  where c.id = p_customer_id;
$$;

-- Newest first, 30 at a time. p_before: 'created_at' of the last one shown.
create function public.my_notifications(p_before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  return (
    with mine as materialized (
      select n.* from public.notifications n
      where n.user_id = me and authz.may_be_told(me, n.kind, n.customer_id, n.brand_id, n.branch_id)
      order by n.created_at desc limit 500
    )
    select jsonb_build_object(
      'unread', (select count(*) from mine where read_at is null),
      'more', (select count(*) > 30 from mine where p_before is null or created_at < p_before),
      'items', (select coalesce(jsonb_agg(jsonb_build_object(
                  'id', x.id, 'kind', x.kind, 'data', x.data, 'created_at', x.created_at, 'is_read', x.read_at is not null,
                  'customer_id', x.customer_id, 'brand_id', x.brand_id, 'branch_id', x.branch_id,
                  'place', authz.place_names(x.customer_id, x.brand_id, x.branch_id)) order by x.created_at desc, x.id), '[]')
                from (select * from mine where p_before is null or created_at < p_before order by created_at desc, id limit 30) x)));
end;
$$;

-- Without ids: all of them.
create function public.mark_notifications_read(p_ids uuid[] default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  update public.notifications set read_at = now()
  where user_id = me and read_at is null and (p_ids is null or id = any (p_ids));
end;
$$;

-- kinds: the emails this person can get in their roles.
create function public.my_email_settings()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  return jsonb_build_object(
    'language', (select u.preferred_language from public.user_profiles u where u.id = me),
    'off', coalesce((select to_jsonb(s.emails_off) from public.notification_settings s where s.user_id = me), '[]'),
    'live', (select t.emails_live from public.timer_state t),
    'kinds', (
      select coalesce(jsonb_agg(distinct k), '[]')
      from public.assignments a
      cross join lateral unnest(case a.role_id
        when 'branch_manager' then '{review_case,price_decided}'::text[]
        when 'brand_manager' then '{review_case_late,price_request}'
        when 'customer_authorized_person' then '{review_case,review_case_late}'
        when 'customer_owner' then '{review_case,review_case_late,price_request,tax_refused}'
        when 'customer_admin' then '{review_case,review_case_late,price_request,tax_refused}'
      end) k
      where a.user_id = me and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())),
    'emails', (
      select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'status', e.status, 'created_at', e.created_at, 'subject', e.subject, 'html', e.html)
                                order by e.created_at desc), '[]')
      from (select * from public.outgoing_emails where user_id = me and subject is not null
              and authz.may_be_told(me, kind, customer_id, brand_id, branch_id)
            order by created_at desc limit 10) e));
end;
$$;

create function public.set_email_settings(p_off text[], p_language text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  update public.user_profiles set preferred_language = p_language where id = me;
  insert into public.notification_settings (user_id, emails_off) values (me, coalesce(p_off, '{}'))
  on conflict (user_id) do update set emails_off = excluded.emails_off, updated_at = now();
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Scheduled reports
-- -----------------------------------------------------------------------------
create function public.my_scheduled_reports(p_customer_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'every', s.every, 'brand_id', s.brand_id, 'branch_id', s.branch_id,
                                                       'place', authz.place_names(s.customer_id, s.brand_id, s.branch_id)) order by s.created_at), '[]')
          from public.scheduled_reports s
          where s.user_id = me and s.customer_id = p_customer_id and authz.may_be_told(me, 'report', s.customer_id, s.brand_id, s.branch_id));
end;
$$;

-- The first one, about the last finished day, week or month, comes within
-- minutes, so that the person sees at once what they will get.
create function public.add_scheduled_report(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid, p_every text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me       uuid := authz.require_login();
  v_brand  uuid := coalesce(p_brand_id, (select b.brand_id from public.branches b where b.id = p_branch_id));
begin
  -- Only with a role in the restaurant, never as Hello-Zen staff.
  if not authz.may_be_told(me, 'report', p_customer_id, v_brand, p_branch_id) then
    raise exception 'You cannot get reports of this place' using errcode = 'insufficient_privilege';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('reports:' || me, 0));
  if (select count(*) from public.scheduled_reports s where s.user_id = me) >= 10 then
    raise exception 'You can have at most 10 scheduled reports' using errcode = 'check_violation';
  end if;
  insert into public.scheduled_reports (user_id, customer_id, brand_id, branch_id, every) values (me, p_customer_id, v_brand, p_branch_id, p_every);
end;
$$;

create function public.remove_scheduled_report(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  delete from public.scheduled_reports where id = p_id and user_id = me;
end;
$$;

-- The newest finished day, week or month, when p_day is the last finished day.
create function authz.finished_period(p_every text, p_week_starts_on int, p_day date, out from_day date, out to_day date)
language sql
immutable
set search_path = ''
as $$
  select case p_every when 'day' then z.t when 'week' then z.t - 6 else date_trunc('month', z.t)::date end, z.t
  from (select case p_every
    when 'day' then p_day
    when 'week' then p_day - ((extract(dow from p_day)::int - (p_week_starts_on + 6) % 7 + 7) % 7)
    else (date_trunc('month', p_day + 1) - interval '1 day')::date
  end as t) z;
$$;

-- Makes the report emails that are due. Mornings from 6 o'clock, one hour
-- after the working day ended in every branch of the report.
create function authz.make_scheduled_reports()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s         record;
  p         record;
  r         jsonb;
  v_claims  text := current_setting('request.jwt.claims', true);
begin
  for s in
    select sr.*, c.week_starts_on, d.day
    from public.scheduled_reports sr
    join public.customers c on c.id = sr.customer_id and c.status <> 'suspended' and c.archived_at is null
    cross join lateral (
      select min(authz.business_date(b.time_zone, now() - interval '1 hour')) - 1 as day from public.branches b
      where b.customer_id = sr.customer_id and (sr.brand_id is null or b.brand_id = sr.brand_id) and (sr.branch_id is null or b.id = sr.branch_id)
        and b.archived_at is null) d
    where d.day is not null and (sr.last_to is null or sr.last_to < (authz.finished_period(sr.every, c.week_starts_on, d.day)).to_day)
    order by sr.tried_at nulls first, sr.created_at
    limit 50 for update of sr skip locked
  loop
    p := authz.finished_period(s.every, s.week_starts_on, s.day);
    begin
      update public.scheduled_reports set tried_at = now() where id = s.id;
      if authz.may_be_told(s.user_id, 'report', s.customer_id, s.brand_id, s.branch_id) then
        -- As this person, so that business_report() applies their own access.
        perform set_config('request.jwt.claims', jsonb_build_object('sub', s.user_id, 'role', 'authenticated', 'aal', 'aal1')::text, true);
        r := public.business_report(s.customer_id, s.brand_id, s.branch_id, p.from_day, p.to_day);
        insert into public.outgoing_emails (user_id, customer_id, brand_id, branch_id, kind, data)
        values (s.user_id, s.customer_id, s.brand_id, s.branch_id, 'report',
          jsonb_build_object('every', s.every, 'from', p.from_day, 'to', p.to_day, 'before_from', r -> 'before_from', 'before_to', r -> 'before_to',
            'orders', r -> 'orders' -> 'count', 'reviews', r -> 'reviews',
            'money', (select coalesce(jsonb_agg(jsonb_build_object('currency', m -> 'currency', 'now', m -> 'now', 'before', m -> 'before',
                               'places', (select coalesce(jsonb_agg(x.v order by x.n), '[]') from jsonb_array_elements(m -> 'places') with ordinality x(v, n) where x.n <= 20),
                               'dishes', (select coalesce(jsonb_agg(x.v order by x.n), '[]') from jsonb_array_elements(m -> 'dishes') with ordinality x(v, n) where x.n <= 5))), '[]')
                      from jsonb_array_elements(r -> 'money') m)));
      end if;
      update public.scheduled_reports set last_to = p.to_day where id = s.id;   -- rule 4
    exception when others then
      raise warning 'Scheduled report % was not made: %', s.id, sqlerrm;   -- tried again next time
      update public.scheduled_reports set tried_at = now() where id = s.id;
    end;
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. The timer
-- -----------------------------------------------------------------------------
create function authz.tell_about_late_cases()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c  record;
begin
  for c in
    select rc.*, r.stars from public.review_cases rc
    join public.reviews r on r.id = rc.review_id
    join public.customers cu on cu.id = rc.customer_id and cu.status <> 'suspended'
    where rc.status = 'open' and rc.late_told_at is null and rc.created_at < now() - interval '24 hours'
    order by rc.created_at limit 200 for update of rc skip locked
  loop
    update public.review_cases set late_told_at = now() where id = c.id;
    perform authz.notify(
      coalesce(authz.people_with_role('{customer_authorized_person}', c.customer_id, c.brand_id, c.branch_id),
               authz.people_with_role('{customer_owner,customer_admin}', c.customer_id, c.brand_id, c.branch_id))
      -- Whoever was handed this work for the brand.
      || (select array_agg(d.to_user_id) from public.review_delegations d
          where d.brand_id = c.brand_id and d.ended_early_at is null and (d.ends_at is null or d.ends_at > now())
            and d.to_user_id = any (authz.people_with_role('{brand_manager}', c.customer_id, c.brand_id, null))),
      'review_case_late', c.customer_id, c.brand_id, c.branch_id, jsonb_build_object('stars', c.stars), 'case_late:' || c.id);
  end loop;
end;
$$;

-- Branches with tax invoices to send, that this server can send.
create function public.branches_with_tax_documents(p_live boolean)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select b.branch_id from (
    select distinct d.branch_id from public.tax_documents d
    where d.status in ('waiting', 'sending') and (d.mode = 'practice' or p_live)) b
  where exists (select 1 from authz.due_tax_documents(b.branch_id))
  limit 50;
$$;

-- Asks the server function to send what waits. pg_net sends the request after
-- this transaction, and nobody waits for the answer.
create function authz.call_server()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s  public.timer_state%rowtype;
begin
  select * into s from public.timer_state;
  if s.server_url is null or to_regnamespace('net') is null then
    return;
  end if;
  if exists (select 1 from public.outgoing_emails e where (e.status = 'waiting' and e.next_try_at <= now()) or (e.status = 'sending' and e.claimed_at < now() - interval '5 minutes'))
     or exists (select 1 from public.branches_with_tax_documents(s.tax_live)) then
    execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 60000)'
    using s.server_url, '{}'::jsonb, jsonb_build_object('Content-Type', 'application/json', 'x-timer-key',
      (select v.decrypted_secret from vault.decrypted_secrets v where v.name = 'hello_zen_timer_key'));
  end if;
end;
$$;

-- Every part on its own: a problem in one does not stop the others.
create function authz.run_timer()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_part  text;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended('hello-zen-timer', 0)) then
    return;   -- the last run is still busy
  end if;
  update public.timer_state set last_run_at = now();
  foreach v_part in array array['tell_about_late_cases', 'make_scheduled_reports', 'delete_old_review_phones', 'delete_old_messages', 'call_server'] loop
    begin
      execute format('select authz.%I()', v_part);
    exception when others then
      raise warning 'Timer: % failed: %', v_part, sqlerrm;
    end;
  end loop;
end;
$$;

create function authz.delete_old_messages()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.notifications where created_at < now() - interval '90 days';
  delete from public.outgoing_emails where created_at < now() - interval '90 days';
  if to_regclass('cron.job_run_details') is not null then
    execute 'delete from cron.job_run_details where end_time < now() - interval ''7 days''';
  end if;
end;
$$;

create function authz.start_timer()
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- A plain Postgres, such as the one for the tests, has neither.
  if exists (select 1 from pg_catalog.pg_available_extensions where name = 'pg_net') and to_regnamespace('net') is null then
    execute 'create extension if not exists pg_net with schema extensions';
  end if;
  if exists (select 1 from pg_catalog.pg_available_extensions where name = 'pg_cron') and to_regnamespace('cron') is null then
    execute 'create extension if not exists pg_cron';
  end if;
  if to_regnamespace('cron') is null then
    return false;
  end if;
  -- The same name again replaces the job.
  execute 'select cron.schedule(''hello-zen-timer'', ''*/5 * * * *'', ''select authz.run_timer()'')';
  return true;
end;
$$;

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'hello_zen_timer_key') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'hello_zen_timer_key', 'The timer proves itself to the server function run-timer');
  end if;
end;
$$;

-- Without the timer everything else still works. The Platform screen says
-- that it is not running, and its button tries again.
do $$
begin
  perform authz.start_timer();
exception when others then
  raise warning 'The timer could not be started: %', sqlerrm;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. The Platform screen
-- -----------------------------------------------------------------------------
create function authz.require_timer_manager()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
begin
  if not authz.has_permission('platform_timer.manage', null, null, null) then
    raise exception 'Only a Platform Super Admin can do this' using errcode = 'insufficient_privilege';
  end if;
  return me;
end;
$$;

-- Numbers only: what an email says stays with the person it is for.
create function public.timer_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_timer_manager();
begin
  return (
    select jsonb_build_object(
      'last_run_at', t.last_run_at, 'connected', t.server_url is not null, 'last_answer_at', t.last_answer_at, 'emails_live', t.emails_live, 'tax_live', t.tax_live,
      'runs', coalesce(t.last_run_at > now() - interval '15 minutes', false),
      'emails', (select coalesce(jsonb_object_agg(x.status, x.n), '{}') from (
                   select e.status, count(*) as n from public.outgoing_emails e where e.created_at > now() - interval '7 days' group by 1) x),
      'last_error', (select e.error from public.outgoing_emails e where e.error is not null and e.created_at > now() - interval '7 days' order by e.created_at desc limit 1),
      'my_test', (select jsonb_build_object('status', e.status, 'subject', e.subject, 'html', e.html) from public.outgoing_emails e
                  where e.user_id = me and e.kind = 'test' order by e.created_at desc limit 1))
    from public.timer_state t);
end;
$$;

-- In the language of the screen it was asked from.
create function public.send_test_email(p_language text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_timer_manager();
begin
  if (select count(*) from public.outgoing_emails where user_id = me and kind = 'test' and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'Too many tries. Wait a little' using errcode = 'check_violation';
  end if;
  insert into public.outgoing_emails (user_id, kind, data) values (me, 'test', jsonb_build_object('language', case when p_language = 'en' then 'en' else 'ar' end));
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Only for the server function run-timer
-- -----------------------------------------------------------------------------
create function public.is_timer_key(p_key text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from vault.decrypted_secrets v where v.name = 'hello_zen_timer_key' and v.decrypted_secret = p_key);
$$;

-- p_by_timer: called by the timer, not by a person pressing the button.
create function public.save_timer_server(p_url text, p_emails_live boolean, p_tax_live boolean, p_by_timer boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.timer_state
  set server_url = p_url, emails_live = p_emails_live, tax_live = p_tax_live, last_answer_at = case when p_by_timer then now() else last_answer_at end;
  if not p_by_timer then
    perform authz.start_timer();
  end if;
end;
$$;

-- An email whose answer never came is free again after 5 minutes.
create function public.claim_emails(p_limit int default 10)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids  uuid[];
begin
  select array_agg(z.id) into v_ids from (
    select e.id from public.outgoing_emails e
    where (e.status = 'waiting' and e.next_try_at <= now()) or (e.status = 'sending' and e.claimed_at < now() - interval '5 minutes')
    order by e.next_try_at limit least(p_limit, 50) for update skip locked) z;
  update public.outgoing_emails e
  set status = case when e.created_at < now() - interval '3 days' then 'failed'
                    when u.email is not null and authz.may_be_told(e.user_id, e.kind, e.customer_id, e.brand_id, e.branch_id) then 'sending'
                    else 'skipped' end,   -- rule 3
      claimed_at = now(), attempts = e.attempts + 1, to_email = u.email
  from public.user_profiles u
  where e.id = any (v_ids) and u.id = e.user_id;
  return jsonb_build_object('taken', coalesce(cardinality(v_ids), 0), 'emails', (
    select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'to', e.to_email, 'kind', e.kind, 'data', e.data, 'language', coalesce(e.data ->> 'language', u.preferred_language),
             'name_en', u.name_en, 'name_ar', u.name_ar, 'place', authz.place_names(e.customer_id, e.brand_id, e.branch_id)) order by e.created_at), '[]')
    from public.outgoing_emails e join public.user_profiles u on u.id = e.user_id
    where e.id = any (v_ids) and e.status = 'sending'));
end;
$$;

-- p_status: sent, practice, failed, or retry = again later.
create function public.save_email(p_id uuid, p_status text, p_subject text, p_html text, p_error text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status is null or p_status not in ('sent', 'practice', 'failed', 'retry') then
    raise exception 'Unknown status' using errcode = 'invalid_parameter_value';
  end if;
  update public.outgoing_emails
  set status = case when p_status <> 'retry' then p_status when attempts >= 10 then 'failed' else 'waiting' end,
      next_try_at = now() + least(power(2, attempts) * 5, 360) * interval '1 minute',
      done_at = case when p_status <> 'retry' then now() end,
      subject = p_subject, html = p_html, error = left(p_error, 500)
  where id = p_id and status = 'sending';
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Who may call what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.people_with_role(text[], uuid, uuid, uuid),
  authz.may_be_told(uuid, text, uuid, uuid, uuid),
  authz.notify(uuid[], text, uuid, uuid, uuid, jsonb, text),
  authz.tell_about_case(), authz.tell_about_price(), authz.tell_about_cash(), authz.tell_about_tax(),
  authz.place_names(uuid, uuid, uuid),
  authz.finished_period(text, int, date),
  authz.make_scheduled_reports(), authz.tell_about_late_cases(), authz.call_server(), authz.run_timer(),
  authz.delete_old_messages(), authz.start_timer(), authz.require_timer_manager()
  from public, anon, authenticated;
revoke all on function
  public.my_notifications(timestamptz), public.mark_notifications_read(uuid[]), public.my_email_settings(), public.set_email_settings(text[], text),
  public.my_scheduled_reports(uuid), public.add_scheduled_report(uuid, uuid, uuid, text), public.remove_scheduled_report(uuid),
  public.timer_status(), public.send_test_email(text),
  public.branches_with_tax_documents(boolean), public.is_timer_key(text), public.save_timer_server(text, boolean, boolean, boolean),
  public.claim_emails(int), public.save_email(uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function
  public.my_notifications(timestamptz), public.mark_notifications_read(uuid[]), public.my_email_settings(), public.set_email_settings(text[], text),
  public.my_scheduled_reports(uuid), public.add_scheduled_report(uuid, uuid, uuid, text), public.remove_scheduled_report(uuid),
  public.timer_status(), public.send_test_email(text)
  to authenticated;
grant execute on function
  public.branches_with_tax_documents(boolean), public.is_timer_key(text), public.save_timer_server(text, boolean, boolean, boolean),
  public.claim_emails(int), public.save_email(uuid, text, text, text, text)
  to service_role;
